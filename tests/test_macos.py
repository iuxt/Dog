#!/usr/bin/env python3
"""macOS 回归测试：仅操作临时文件和测试进程，不改变真实窗口或 Karabiner 配置。"""
import json
import os
from pathlib import Path
import socket
import signal
import subprocess
import tempfile
from textwrap import dedent
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


def mock_install_tools(shims):
    # Emulate signing and app restarts without touching the real keychain or running apps.
    script = dedent(r'''
        #!/usr/bin/python3 -I
        import os, shutil, sys
        from pathlib import Path

        tool = Path(sys.argv[0]).name
        args = sys.argv[1:]
        home = Path(os.environ["HOME"])
        if tool == "security":
            assert args == ["find-identity", "-v", "-p", "codesigning"]
            print((home / "identities").read_text())
            sys.exit(0)
        fingerprint = os.environ["TEST_FINGERPRINT"]
        marker = "# " + fingerprint + "\n"
        target = Path(args[-1])
        executable = target / "Contents/MacOS/Dog"
        is_plugin = target.suffix == ".appex"
        identifier = "iuxt.dog.finder" if is_plugin else "iuxt.dog"
        if is_plugin:
            executable = target / "Contents/MacOS/DogFinder"
        running = home / "app-running"
        if tool == "codesign":
            assert target.suffix in (".app", ".appex") and (target / "Contents/Info.plist").is_file()
            assert executable.is_file()
            if is_plugin:
                if "--verify" not in args:
                    assert Path(args[args.index("--entitlements") + 1]).name == "Finder.entitlements"
            else:
                assert (target / "Contents/Resources/AppIcon.icns").is_file()
                assert (target / "Contents/PlugIns/DogFinder.appex/Contents/MacOS/DogFinder").read_text().endswith(marker)
        if tool == "swiftc":
            action = "compile"
            shutil.copy(home / "status-stub", args[args.index("-o") + 1])
        elif tool == "swift":
            action = "stop"
            assert args[0] == "-e" and "NSRunningApplication" in args[1] and "terminate()" in args[1]
            assert 'withBundleIdentifier: "iuxt.dog"' in args[1]
            assert args[2:] == [str(home / "Applications/Dog.app"), str(home / "system/Applications/Dog.app")]
            running.unlink(missing_ok=True)
        elif tool == "open":
            action = "open"
            assert args == ["-g", str(home / "system/Applications/Dog.app")]
            assert executable.is_file()
            running.touch(exist_ok=False)
        elif "--verify" in args:
            action = "verify"
            assert "--strict" in args
            requirement = f'identifier "{identifier}" and anchor apple generic'
            assert f'-R={requirement} and certificate leaf = H"{fingerprint}"' in args
            if not executable.read_text().endswith(marker):
                sys.exit(1)
        else:
            action = "sign"
            assert "--force" in args and "--timestamp=none" in args
            for key, value in [("--options", "runtime"), ("--identifier", identifier),
                               ("--sign", fingerprint)]:
                assert args[args.index(key) + 1] == value
            with executable.open("a") as output:
                output.write(marker)
        with (home / "build-calls").open("a") as log:
            print(action, file=log)
        if os.environ.get("TEST_FAIL") in (action, action + target.suffix):
            sys.exit(1)
    ''').lstrip()
    for name in ("security", "swiftc", "swift", "open", "codesign"):
        path = shims / name
        path.write_text(script)
        path.chmod(0o755)


class MacOSTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scratch = tempfile.TemporaryDirectory(prefix="dog-tests-")
        cls.directory = Path(cls.scratch.name)
        cls.program = cls.directory / "dog"
        subprocess.run(["swiftc", "-O", "-whole-module-optimization", "-warnings-as-errors",
                        *sorted((ROOT / "src").glob("*.swift")), "-o", cls.program], check=True)

        def compile_helpers(module, test_source, *dependencies):
            main = cls.directory / "main.swift"
            main.write_text("import AppKit\n" + (ROOT / "tests" / test_source).read_text())
            executable = cls.directory / Path(test_source).stem
            subprocess.run(["swiftc", "-warnings-as-errors", ROOT / "src/BackgroundProcess.swift",
                            ROOT / "src" / module, *dependencies, main, "-o", executable], check=True)
            return executable

        cls.harness = compile_helpers("move-window-display.swift", "helpers.swift", ROOT / "src/FinderFormWindow.swift",
                                      ROOT / "src/SettingsCapsLockWindow.swift")
        cls.brightness_harness = compile_helpers("display-brightness.swift", "brightness-helpers.swift",
                                                 ROOT / "src/SettingsCapsLockBrightness.swift")
        cls.receiver = cls.directory / "receiver"
        subprocess.run(["swiftc", "-warnings-as-errors", ROOT / "src/CommandSocket.swift",
                        ROOT / "tests/socket/main.swift", "-o", cls.receiver], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.scratch.cleanup()

    def run_command(self, args, **kwargs):
        return subprocess.run(args, text=True, capture_output=True, timeout=30, **kwargs)

    def wait_for(self, path):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if path.exists() and path.stat().st_size:
                return path.read_text()
            time.sleep(0.02)
        self.fail(f"Timed out waiting for {path}")

    def test_socket_dispatch_and_crash_recovery(self):
        rules = json.loads((ROOT / 'Karabiner-Elements.json').read_text())['rules']
        payloads = [e['send_user_command']['payload'] for r in rules for m in r['manipulators']
                    for e in m.get('to', []) if 'send_user_command' in e]
        with tempfile.TemporaryDirectory(dir='/tmp') as directory:
            path = str(Path(directory) / '命令 socket.sock')
            env = dict(os.environ, DOG_SOCKET=path)
            for _ in range(2):  # Second run must reclaim the first instance's stale socket.
                with subprocess.Popen([self.receiver], stdout=subprocess.PIPE, text=True, env=env) as worker:
                    try:
                        self.assertEqual(worker.stdout.readline().strip(), 'ready')
                        self.assertNotEqual(self.run_command([self.program, 'serve'], env=env).returncode, 0)
                        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as client:
                            client.settimeout(1)
                            for bad in (b'', b'garbage', b'{}', b'{"command":"window","action":"9"}',
                                        b'{"command":"brightness","action":"up","extra":"x"}',
                                        b'{"command":"window","action":"resize"}' + b' ' * 1600,
                                        b'{"command":"shell","action":"next"}'):
                                client.sendto(bad, path)
                            # Repeated payloads must still dispatch on every cache hit.
                            for payload in payloads * 2:
                                client.sendto(json.dumps(payload).encode(), path)
                        result = self.run_command([self.program, 'status'], env=env)
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(json.loads(result.stdout),
                                         [p['command'] + '/' + p['action'] for p in payloads * 2])
                    finally:
                        worker.kill()
                        worker.wait(timeout=3)
            self.assertNotEqual(self.run_command([self.program, 'status'], env=env).returncode, 0)

    def test_socket_reserves_space_for_status_client(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as directory:
            prefix = directory + "/测"
            parent = prefix + "x" * (92 - len(prefix.encode()))
            valid = parent + "/1234567890"
            check = ["/usr/bin/python3", ROOT / "sync_rules.py", "--check-endpoint"]
            self.assertEqual(self.run_command(check + [valid]).returncode, 0)
            env = dict(os.environ, DOG_SOCKET=valid)
            with subprocess.Popen([self.receiver], stdout=subprocess.PIPE, text=True, env=env) as worker:
                try:
                    self.assertEqual(worker.stdout.readline().strip(), "ready")
                    self.assertEqual(self.run_command([self.program, "status"], env=env).returncode, 0)
                finally:
                    worker.kill()
                    worker.wait(timeout=3)
            invalid = parent + "x/s"
            self.assertIn("92", self.run_command(check + [invalid]).stderr)
            for action in ("serve", "status"):
                result = self.run_command([self.program, action], env=dict(env, DOG_SOCKET=invalid))
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("92", result.stderr)
            self.assertFalse(Path(invalid).parent.exists())

    def test_socket_path_protection(self):
        with tempfile.TemporaryDirectory(dir='/tmp') as directory:
            root = Path(directory)
            marker = root / 'commands.sock'
            marker.write_text('owned')
            for name in (marker, root / ('长' * 40), 'relative.sock'):
                env = dict(os.environ, DOG_SOCKET=str(name))
                result = self.run_command([self.program, 'serve'], env=env)
                self.assertNotEqual(result.returncode, 0)
            self.assertEqual(marker.read_text(), 'owned')

    def test_unified_cli(self):
        result = self.run_command([self.program])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("dog", result.stdout)
        self.assertEqual(result.stdout, self.run_command([self.program, "--help"]).stdout)
        for option in ('window', 'brightness'):
            self.assertEqual(self.run_command([self.program, option, '--help']).returncode, 0)
            self.assertEqual(self.run_command([self.program, option, 'unknown']).returncode, 2)
        self.assertEqual(self.run_command([self.program, 'serve', 'extra']).returncode, 2)

    def test_window_ax_writes_use_main_thread_for_own_process(self):
        result = self.run_command([self.harness, "window-ax-thread"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_window_handoff_rejects_focus_change(self):
        result = self.run_command([self.harness, "window-handoff"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_fullscreen_rollback_uses_windowed_size(self):
        result = self.run_command([self.harness, "fullscreen-rollback"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_geometry(self):
        result = self.run_command([self.harness, "geometry"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_tiling_layout_and_restore_snapshot(self):
        result = self.run_command([self.harness, "tiling"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_tiling_selection_order_limit_and_repeated_selection(self):
        result = self.run_command([self.harness, "tiling-selection"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_tiling_preserves_other_spaces_and_restores_after_work_area_changes(self):
        with tempfile.TemporaryDirectory(dir=self.directory) as directory:
            result = self.run_command([self.harness, "tiling-restore", Path(directory) / "tiles.json"])
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_tiling_uses_pointer_display_without_visible_focus(self):
        result = self.run_command([self.harness, "tiling-display"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_tiling_reflows_when_a_window_rejects_its_slot(self):
        result = self.run_command([self.harness, "tiling-fallback"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_tiling_fits_four_windows_with_different_minimum_sizes(self):
        result = self.run_command([self.harness, "tiling-adaptive"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_tiling_detects_windows_that_cover_tiles(self):
        result = self.run_command([self.harness, "tiling-obstruction"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_arguments_and_shell_syntax(self):
        for args, expected in [(["--help"], 0), (["--background", "--help"], 0),
                               (["invalid"], 2), (["--background", "invalid"], 2), (["next", "extra"], 2),
                               (["--display", "0", "tile"], 2), (["--display", "1", "next"], 2),
                               (["--display", "0", "tile-select"], 2), (["tile-select", "extra"], 2)]:
            result = self.run_command([self.program, "window", *args])
            self.assertEqual(result.returncode, expected, result.stderr)
        for script in ("update.sh", "build.sh"):
            self.assertEqual(self.run_command(["bash", "-n", ROOT / script]).returncode, 0)

    def test_importable_rules_use_send_user_command(self):
        rules = json.loads((ROOT / "Karabiner-Elements.json").read_text())
        self.assertEqual(rules["title"], "Dog")
        actions = {"f1": "down", "f2": "up", "f": "fullscreen", "r": "resize", "g": "tile-select",
                   "n": "next", "p": "prev", "1": "1", "2": "2", "3": "3"}
        keys, shell_commands = [], []
        for rule in rules["rules"]:
            for m in rule["manipulators"]:
                key = m["from"]["key_code"]
                for event in m.get("to", []):
                    if "shell_command" in event:
                        shell_commands.append((key, event["shell_command"]))
                    if "send_user_command" not in event:
                        continue
                    keys.append(key)
                    command = "brightness" if key in ("f1", "f2") else "window"
                    self.assertEqual(event["send_user_command"],
                                     {"payload": {"command": command, "action": actions[key]}})
                    self.assertIn({"name": "dog.caps_lock_pressed", "type": "variable_if", "value": 1},
                                  m["conditions"])
                    self.assertEqual(m["to"][0]["set_variable"], {"name": "dog.toggle_armed", "value": 0})
        self.assertCountEqual(keys, actions.keys())
        self.assertEqual(len(shell_commands), 1)
        self.assertEqual(shell_commands[0][0], "escape")
        self.assertIn("Library/Logs/Dog/caps-lock-toggle.log", shell_commands[0][1])

    def test_finder_menu(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as directory:
            target = Path(directory).resolve() / "finder-tests"
            subprocess.run(["swiftc", "-warnings-as-errors", ROOT / "src/FinderMenu.swift",
                            ROOT / "src/FinderFiles.swift", ROOT / "src/FinderIPC.swift",
                            ROOT / "tests/finder/main.swift", "-o", target], check=True)
            subprocess.run(["codesign", "--force", "--sign", "-", target], check=True)
            subprocess.run([target, target.parent], timeout=15, check=True)
            subprocess.run(["swiftc", "-warnings-as-errors", "-application-extension",
                            "-DFINDER_EXTENSION", "-module-name", "DogFinder",
                            "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
                            ROOT / "src/FinderMenu.swift", ROOT / "src/FinderIcons.swift",
                            ROOT / "src/FinderIPC.swift", ROOT / "src/FinderExtension/FinderSync.swift",
                            "-o", target.parent / "DogFinder"], check=True)

    def test_finder_sandbox(self):
        import plistlib

        # An extension may read its own bundle but not the enclosing app under the home directory.
        support = Path.home() / "Library/Application Support"
        with tempfile.TemporaryDirectory(dir=support, prefix="DogTest-") as directory:
            root = Path(directory)
            app = root / "Host.app"
            plugin = app / "Contents/PlugIns/Client.appex"
            sandbox = root / "Client.entitlements"
            template = (ROOT / "src/FinderExtension/Finder.entitlements").read_text()
            sandbox.write_text(template.replace("Support/Dog/", f"Support/{root.name}/"))
            for bundle, name in [(plugin, "Client"), (app, "Host")]:
                binary = bundle / "Contents/MacOS" / name
                binary.parent.mkdir(parents=True)
                identifier = "iuxt.dog.test" + name.lower()
                info = {"CFBundleIdentifier": identifier, "CFBundleExecutable": name}
                flags = [ROOT / "src/FinderFiles.swift"]
                options = []
                if bundle == plugin:
                    info["DogHostRequirement"] = 'identifier "iuxt.dog.testhost"'
                    flags = ["-DFINDER_EXTENSION", "-application-extension"]
                    options = ["--entitlements", sandbox]
                (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
                subprocess.run(["swiftc", "-warnings-as-errors", *flags, ROOT / "src/FinderIPC.swift",
                                ROOT / "src/FinderMenu.swift", ROOT / "tests/finder_sandbox/main.swift",
                                "-o", binary], check=True)
                subprocess.run(["codesign", "--force", "-s", "-", "--identifier", identifier,
                                *options, bundle], check=True)
            subprocess.run([app / "Contents/MacOS/Host", root], check=True, timeout=15)

    def test_update_only_syncs_karabiner(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as directory:
            directory = Path(directory).resolve()
            config_path = directory / "karabiner.json"
            assets = directory / "assets"
            support = directory / "Library/Application Support/Dog"
            # Only basic shell tools are available. There is no Dog, compiler or keychain.
            tools = directory / "tools"
            tools.mkdir()
            for name in ("uname", "dirname", "mkdir"):
                (tools / name).symlink_to("/usr/bin/" + name if name != "mkdir" else "/bin/mkdir")
            env = dict(HOME=str(directory), PATH=str(tools), DOG_KARABINER_CONFIG=str(config_path),
                       DOG_KARABINER_ASSETS_DIR=str(assets))

            def update(**overrides):
                return self.run_command([ROOT / "update.sh"], env=dict(env, **overrides), cwd=directory)

            self.assertIn("找不到 Karabiner", update().stderr)
            self.assertFalse(assets.exists())
            source = json.loads((ROOT / "Karabiner-Elements.json").read_text())
            custom = {"description": "Unrelated", "manipulators": []}
            config = {"profiles": [
                {"selected": True, "complex_modifications": {"rules": [custom]}},
                {"selected": False, "complex_modifications": {"rules": [custom]}}
            ]}
            config_path.write_text(json.dumps(config))
            config_path.chmod(0o600)

            def check_rules(endpoint):
                installed = json.loads((assets / "dog.json").read_text())
                for rule in source["rules"]:
                    for m in rule["manipulators"]:
                        for event in m.get("to", []):
                            if "send_user_command" in event:
                                event["send_user_command"]["endpoint"] = str(endpoint)
                self.assertEqual(installed, source)
                updated = json.loads(config_path.read_text())
                self.assertEqual(updated["profiles"][0]["complex_modifications"]["rules"], [custom] + installed["rules"])
                self.assertEqual(updated["profiles"][1], config["profiles"][1])

            for iteration in range(2):
                result = update()
                self.assertEqual(result.returncode, 0, result.stderr)
                check_rules(support / "run/commands.sock")
                self.assertEqual(json.loads(Path(str(config_path) + ".dog.backup").read_text()), config)
                self.assertEqual(config_path.stat().st_mode & 0o777, 0o600)
                if iteration:
                    self.assertIn("配置已经是最新版本", result.stdout)
            self.assertFalse(support.exists())
            self.assertFalse((directory / "Applications").exists())
            self.assertFalse((directory / ".local").exists())

            # A standalone sync uses the socket saved by build.sh, unless explicitly overridden.
            support.mkdir(parents=True)
            saved = support / "socket-path"
            saved.write_text(str(directory / "saved.sock"))
            self.assertEqual(update().returncode, 0)
            check_rules(directory / "saved.sock")
            self.assertEqual(update(DOG_SOCKET=str(directory / "other.sock")).returncode, 0)
            check_rules(directory / "other.sock")
            self.assertEqual(saved.read_text(), str(directory / "saved.sock"))

    def test_build_signs_and_restarts_app_without_karabiner(self):
        import plistlib
        import shutil

        # Keep the Unix socket path short even when macOS gives us a long TMPDIR.
        with tempfile.TemporaryDirectory(dir="/tmp") as directory:
            directory = Path(directory).resolve()
            repo = directory / "repo"
            shutil.copytree(ROOT / "src", repo / "src")
            shutil.copytree(ROOT / "Resources", repo / "Resources")
            shutil.copytree(ROOT / "scripts", repo / "scripts")
            # Keep the installer test independent of downloads and real framework signing.
            (repo / "scripts/file_tools.py").write_text("def embed(*args): pass\n")
            (repo / "scripts/sparkle.py").write_text("def embed(contents, identity): pass\n")
            for name in ("VERSION", "build.sh", "sync_rules.py", "Karabiner-Elements.json", "Info.plist",
                         "THIRD_PARTY_NOTICES.md"):
                shutil.copy2(ROOT / name, repo)
            app = directory / "system/Applications/Dog.app"
            executable = app / "Contents/MacOS/Dog"
            endpoint = directory / "run/commands.sock"
            endpoint.parent.mkdir(mode=0o700)
            # 同时覆盖相对路径、空格、引号、XML 特殊字符和 shell 展开字符。
            bin_dir = directory / "bin & <test> ' \" $(touch INJECTED) `touch INJECTED`"
            bin_dir.mkdir()
            binary = bin_dir / "dog"
            binary.write_text(
                '#!/bin/sh\n'
                'test "$*" = status && test -f "$HOME/app-running" || exit 1\n'
                'printf "%s\\n" "$DOG_SOCKET" >> "$HOME/status-calls"\n'
                """echo '{"pid":123,"accessibility":true,"login":"enabled"}'\n""")
            binary.chmod(0o755)
            stub = directory / "status-stub"
            shutil.copy(binary, stub)
            config_path = directory / "karabiner.json"
            shim_dir = directory / "shims"
            shim_dir.mkdir()
            mock_install_tools(shim_dir)
            cache = directory / "Library/Caches/Dog"
            cache.mkdir(parents=True)
            (cache / "brightness-toast-42.json").touch()
            fingerprint = "A1" * 20
            name = "Apple Development: Test User (ABCDEFGHIJ)"
            first = f'  1) {fingerprint} "{name}"\n'
            other_fingerprint = "B2" * 20
            other = f'  2) {other_fingerprint} "Apple Development: Other User (1234567890)"\n'
            identities = directory / "identities"
            pin = directory / "Library/Application Support/Dog/signing-identity"
            builds = directory / "build-calls"
            env = dict(os.environ, HOME=str(directory), DOG_APP_DIR=str(app.parent), DOG_BIN_DIR=bin_dir.name,
                       DOG_KARABINER_CONFIG=str(config_path),
                       DOG_KARABINER_ASSETS_DIR=str(directory / "assets"),
                       DOG_SOCKET=str(endpoint), TEST_FINGERPRINT=fingerprint,
                       PATH=str(shim_dir) + os.pathsep + os.environ["PATH"])
            env.pop("MACOS_SIGN_IDENTITY", None)
            env.pop("MACOS_SIGN_KEYCHAIN", None)
            env.pop("TEST_FAIL", None)

            def build(**overrides):
                builds.write_text("")
                return self.run_command([repo / "build.sh"], env=dict(env, **overrides), cwd=directory)

            oversized = "/" + "x" * 92 + "/s"
            self.assertIn("92", build(DOG_SOCKET=oversized).stderr)
            self.assertEqual(builds.read_text(), "")
            # Failed identity selection, signing or shutdown must leave the existing executable intact.
            plugin = ["compile", "sign", "verify"]
            rebuild = plugin + ["compile", "sign", "verify"]
            restart = ["stop", "open"]
            for failure, selector, expected in [
                ("missing", None, []),
                ("ambiguous", None, []),
                ("sign", name, ["compile", "sign"]),
                ("verify", fingerprint, plugin),
                ("stop", fingerprint, rebuild + ["stop"]),
            ]:
                with self.subTest(failure=failure):
                    identities.write_text("" if failure == "missing" else first + other)
                    result = build(TEST_FAIL=failure, MACOS_SIGN_IDENTITY=selector) if selector else build()
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(builds.read_text().splitlines(), expected, result.stderr)
                    self.assertEqual(binary.read_bytes(), stub.read_bytes())
                    self.assertFalse(binary.is_symlink())
                    self.assertFalse(app.exists())
                    self.assertFalse(pin.exists())
                    self.assertFalse((directory / "app-running").exists())

            for iteration in range(3):
                # Once pinned, the same certificate must work even when another becomes available.
                identities.write_text(first if iteration == 0 else first + other)
                if iteration == 2:
                    del env["DOG_BIN_DIR"]
                    bin_dir = directory / ".local/bin"
                    binary = bin_dir / "dog"
                    # Simulate a machine with Command Line Tools only.
                    (shim_dir / "xcrun").symlink_to("/usr/bin/false")
                result = build()
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(pin.read_text().strip(), fingerprint)
                self.assertEqual(builds.read_text().splitlines(), rebuild + restart)
                self.assertFalse((directory / "assets").exists())
                self.assertEqual(pin.with_name("socket-path").read_text(), str(endpoint))
                self.assertTrue(binary.is_symlink())
                self.assertEqual(binary.resolve(), executable)
                self.assertEqual(list(executable.parent.iterdir()), [executable])
                self.assertTrue(executable.read_text().endswith(f"# {fingerprint}\n"))
                info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
                self.assertEqual(info["CFBundleIdentifier"], "iuxt.dog")
                plugin = app / "Contents/PlugIns/DogFinder.appex/Contents"
                extension = plistlib.loads((plugin / "Info.plist").read_bytes())
                self.assertEqual(extension["CFBundleIdentifier"], "iuxt.dog.finder")
                self.assertEqual(extension["DogHostRequirement"],
                                 f'identifier "iuxt.dog" and anchor apple generic and certificate leaf = H"{fingerprint}"')
                self.assertEqual(extension["CFBundleVersion"], info["CFBundleVersion"])
                self.assertEqual(extension["NSExtension"]["NSExtensionPointIdentifier"], "com.apple.FinderSync")
                self.assertEqual(info["CFBundleExecutable"], executable.name)
                self.assertEqual(info["CFBundleName"], "Dog")
                self.assertEqual(info["CFBundleDisplayName"], "Dog")
                self.assertEqual(info["CFBundleIconFile"], "AppIcon")
                resources = app / "Contents/Resources"
                artwork = repo / "Resources"
                self.assertEqual((resources / "Lake.svg").read_bytes(), (artwork / "Lake.svg").read_bytes())
                icons = list(artwork.glob("FinderIcons/*.svg"))
                self.assertTrue(icons)
                for destination in (resources, plugin / "Resources"):
                    for asset in [artwork / "DogMenuTemplate.svg", *icons]:
                        self.assertEqual((destination / asset.relative_to(artwork)).read_bytes(), asset.read_bytes())
                icon = (resources / "AppIcon.icns").read_bytes()
                self.assertEqual(icon[:4], b"icns")
                if iteration == 2:
                    (shim_dir / "xcrun").unlink()
                    self.assertNotIn("CFBundleIconName", info)
                if "CFBundleIconName" in info:
                    self.assertEqual(info["CFBundleIconName"], "AppIcon")
                    self.assertTrue((resources / "Assets.car").is_file())
                else:
                    self.assertEqual(icon, (repo / "Resources/AppIcon.icns").read_bytes())
                self.assertEqual(info["DogSocket"], str(endpoint))
                self.assertEqual(list(bin_dir.iterdir()), [binary])
                self.assertTrue(os.access(binary, os.X_OK))
                if iteration == 0:
                    self.assertFalse(config_path.exists())
                    config_path.write_text('{"profiles":[{}]}')
                self.assertEqual(config_path.read_text(), '{"profiles":[{}]}')
            self.assertTrue((cache / "brightness-toast-42.json").is_file())
            self.assertEqual((directory / "status-calls").read_text().splitlines(), [str(endpoint)] * 3)
            self.assertTrue((directory / "app-running").exists())
            self.assertFalse((directory / "INJECTED").exists())

            # A failed signature check on the main app must leave the old instance running.
            installed = executable.stat().st_ino
            self.assertNotEqual(build(TEST_FAIL="verify.app").returncode, 0)
            self.assertEqual(builds.read_text().splitlines(), rebuild)
            self.assertTrue((directory / "app-running").exists())
            self.assertEqual(executable.stat().st_ino, installed)

            identities.write_text(other)
            self.assertNotEqual(build().returncode, 0)
            self.assertEqual(builds.read_text(), "")
            self.assertEqual(pin.read_text().strip(), fingerprint)

            # A different machine with no local pin selects its own unique identity.
            pin.unlink()
            result = build(TEST_FINGERPRINT=other_fingerprint)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(pin.read_text().strip(), other_fingerprint)
            self.assertEqual(builds.read_text().splitlines(), rebuild + restart)
            self.assertTrue(binary.read_text().endswith(f"# {other_fingerprint}\n"))

            # Reverting to the default socket must remove the override from the signed app.
            del env["DOG_SOCKET"]
            result = build(TEST_FINGERPRINT=other_fingerprint)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(builds.read_text().splitlines(), rebuild + restart)
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            self.assertNotIn("DogSocket", info)
            self.assertFalse(pin.with_name("socket-path").exists())
            default_socket = directory / "Library/Application Support/Dog/run/commands.sock"
            self.assertEqual((directory / "status-calls").read_text().splitlines()[-1], str(default_socket))

            # Metadata changes must be included in the signed bundle.
            info["CFBundleDisplayName"] = "Dog Test"
            (repo / "Info.plist").write_bytes(plistlib.dumps(info))
            result = build(TEST_FINGERPRINT=other_fingerprint)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(builds.read_text().splitlines(), rebuild + restart)
            self.assertEqual(plistlib.loads((app / "Contents/Info.plist").read_bytes()), info)

    def test_sync_preserves_relative_config_symlinks(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as directory:
            d = Path(directory)
            assets = d / "assets"
            assets.mkdir()
            config = d / "karabiner.json"
            actual = d / "dotfiles" / "config.json"
            actual.parent.mkdir()
            original = b'{"profiles":[{}]}'
            actual.write_bytes(original)
            actual.chmod(0o600)
            config.symlink_to("dotfiles/config.json")
            for _ in range(2):
                result = self.run_command(["/usr/bin/python3", ROOT / "sync_rules.py", ROOT / "Karabiner-Elements.json",
                                           assets, config, d / "commands.sock"])
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(os.readlink(config), "dotfiles/config.json")
                self.assertIn("complex_modifications", json.loads(actual.read_text())["profiles"][0])
                self.assertEqual(actual.stat().st_mode & 0o777, 0o600)
                self.assertEqual(Path(str(config) + ".dog.backup").read_bytes(), original)

    def test_retired_rules_across_profiles(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as directory:
            d = Path(directory)
            assets = d / "assets"
            assets.mkdir()
            config = d / "karabiner.json"
            source = ROOT / "Karabiner-Elements.json"
            old = dict(json.loads(source.read_text())["rules"][1], description="former Dog rule")
            custom = {"description": "other", "manipulators": []}
            (assets / "dog.json").write_text(json.dumps(dict(json.loads(source.read_text()), rules=[old])))
            profiles = [{"complex_modifications": {"rules": [old, custom]}} for _ in range(2)]
            for active in (0, 0, 1):
                for index, profile in enumerate(profiles):
                    profile["selected"] = index == active
                config.write_text(json.dumps({"profiles": profiles}))
                result = self.run_command(["/usr/bin/python3", ROOT / "sync_rules.py", source,
                                           assets, config, d / "commands.sock"])
                self.assertEqual(result.returncode, 0, result.stderr)
                updated = json.loads(config.read_text())["profiles"]
                self.assertEqual(updated[1-active], profiles[1-active])
                rules = updated[active]["complex_modifications"]["rules"]
                self.assertNotIn(old, rules)
                self.assertIn(custom, rules)
                profiles = updated
            self.assertFalse(Path(str(config) + ".dog.retired").exists())

    def test_commented_profiles_keep_custom_rules_priority_assets_and_backup(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as directory:
            d = Path(directory)
            source = ROOT / "Karabiner-Elements.json"
            rules = json.loads(source.read_text())["rules"]
            config = d / "karabiner.json"
            assets = d / "assets"
            assets.mkdir()
            foreign = b'{"title":"Custom shortcuts","rules":[]}\n'
            (assets / "dog.json").write_bytes(foreign)
            custom = '{"description":"URL https://example.org/*keep*/","manipulators":[]}'
            old = json.dumps(dict(rules[4], manipulators=[], enabled=False))
            active = ('{"name":"Active","complex_modifications":{"rules":['
                      + json.dumps(rules[0]) + ', /* priority */ ' + custom + ', ' + old + ']}}')
            inactive = '{"name":"Other", /* not selected */ "complex_modifications":{}}'
            for profiles in ([active], [active, inactive]):
                original = '// file comment\n{"profiles":[' + ','.join(profiles) + ']}'
                config.write_text(original)
                for iteration in range(2):
                    result = self.run_command(["/usr/bin/python3", ROOT / "sync_rules.py", source,
                                               assets, config, d / "commands.sock"])
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual((assets / "dog.json").read_bytes(), foreign)
                    self.assertEqual(Path(str(config) + ".dog.backup").read_text(), original)
                    output = config.read_text()
                    self.assertIn("// file comment", output)
                    self.assertIn("/* priority */ " + custom, output)
                    if len(profiles) == 2:
                        self.assertIn(inactive, output)
                    self.assertLess(output.index(custom), output.index(rules[4]["description"]))
                    parsed = json.loads(output.replace("// file comment", "").replace("/* priority */", "")
                                        .replace("/* not selected */", ""))
                    actual = parsed["profiles"][0]["complex_modifications"]["rules"]
                    self.assertFalse(actual[2]["enabled"])
                    self.assertEqual(len(actual), len(rules) + 1)
                    if iteration:
                        self.assertIn("配置已经是最新版本", result.stdout)
                        self.assertEqual(output, first)
                    first = output
            self.assertEqual(sorted(p.name for p in assets.iterdir()), ["dog-2.json", "dog.json"])

    def test_brightness_protocol_and_arguments(self):
        result = self.run_command([self.brightness_harness, "protocol"])
        self.assertEqual(result.returncode, 0, result.stderr)
        for args, expected in [(["--help"], 0), (["--background", "--help"], 0),
                               ([], 2), (["invalid"], 2), (["--watch"], 2), (["get", "invalid"], 2),
                               (["get", "-1"], 2), (["list", "3"], 2), (["up", "3", "extra"], 2)]:
            result = self.run_command([self.program, "brightness", *args])
            self.assertEqual(result.returncode, expected, result.stderr)

    def test_toast_activity_during_pending_brightness(self):
        result = self.run_command([self.brightness_harness, "toast-activity", self.directory / "toast-cache"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_viewer_exits_when_toast_is_no_longer_visible(self):
        result = subprocess.run([self.brightness_harness, "expired-toast", self.directory / "expired-toast"],
                                text=True, capture_output=True, timeout=5)
        if result.returncode == 77:
            self.skipTest("No display in this session")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_brightness_preview_and_debounce(self):
        result = self.run_command([self.brightness_harness, "debounce", self.directory / "debounce-cache"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_abandoned_brightness_request_is_not_replayed(self):
        result = self.run_command([self.brightness_harness, "abandoned", self.directory / "abandoned-cache"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_brightness_coalesces_across_processes(self):
        cache = self.directory / "concurrent-brightness"
        cache.mkdir()
        producers = [subprocess.Popen([self.brightness_harness, "enqueue", cache]) for _ in range(8)]
        try:
            for producer in producers:
                self.assertEqual(producer.wait(timeout=5), 0)
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                toast_path = cache / "brightness-toast-42.json"
                if toast_path.exists() and not json.loads(toast_path.read_text())["pending"]:
                    break
                time.sleep(0.02)
            self.assertEqual((cache / "writes").read_text().splitlines(), ["90"])
            toast = json.loads((cache / "brightness-toast-42.json").read_text())
            self.assertEqual(toast["percentage"], 90)
            self.assertFalse(toast["pending"])
        finally:
            for producer in producers:
                if producer.poll() is None:
                    producer.kill()
                    producer.wait(timeout=5)

    def test_brightness_serializes_updates(self):
        counter = self.directory / "counter"
        counter.write_text("0")
        workers = [subprocess.Popen([self.brightness_harness, "increment", counter]) for _ in range(8)]
        try:
            for worker in workers:
                self.assertEqual(worker.wait(timeout=10), 0)
            self.assertEqual(counter.read_text(), "8")
        finally:
            for worker in workers:
                if worker.poll() is None:
                    worker.kill()
                    worker.wait(timeout=5)
        result = self.run_command([self.brightness_harness, "timeout", self.directory / "busy.lock"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_lock_excludes_overlap_and_recovers_after_crash(self):
        lock = self.directory / "operation.lock"
        first = subprocess.Popen([self.harness, "lock", lock, "hold"], stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(first.stdout.readline().strip(), "acquired")
            second = self.run_command([self.harness, "lock", lock])
            self.assertEqual(second.stdout.strip(), "busy")
        finally:
            first.kill()
            first.wait(timeout=5)
            first.stdout.close()
        self.assertEqual(self.run_command([self.harness, "lock", lock]).stdout.strip(), "acquired")

    def test_background_survives_launcher_group_termination(self):
        with tempfile.TemporaryDirectory(dir=self.directory) as directory:
            directory = Path(directory)
            worker = directory / "worker.sh"
            ready = directory / "ready"
            done = directory / "done"
            worker.write_text('cd "$(dirname "$0")"\necho "$$" > ready\nsleep 0.5\necho completed > done\necho logged\n')
            log = directory / "window.log"
            launcher = subprocess.Popen([self.harness, "spawn", worker, log], start_new_session=True)
            try:
                worker_pid = int(self.wait_for(ready).strip())
                self.assertEqual(os.getpgid(worker_pid), worker_pid)
                self.assertNotEqual(os.getpgid(worker_pid), launcher.pid)
                os.killpg(launcher.pid, signal.SIGTERM)
                launcher.wait(timeout=5)
                self.assertEqual(self.wait_for(done).strip(), "completed")
                self.assertEqual(self.wait_for(log).strip(), "logged")
            finally:
                if launcher.poll() is None:
                    os.killpg(launcher.pid, signal.SIGKILL)
                    launcher.wait(timeout=5)


if __name__ == "__main__":
    from test_capslock_rules import CapsLockRuleTests
    unittest.main(verbosity=2)
