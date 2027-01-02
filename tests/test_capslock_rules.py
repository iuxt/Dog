#!/usr/bin/env python3
"""Round-trip the same JSON protocol used by Dog.app, entirely in temporary profiles."""
import copy
import fcntl
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'Karabiner-Elements.json'


class CapsLockRuleTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(dir='/tmp')
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.config = self.folder / 'karabiner.json'
        self.assets = self.folder / 'assets'
        self.socket = self.folder / 'commands.sock'
        self.other = {'name': '其他', 'complex_modifications': {'rules': []}}
        self.custom = {'description': 'Unrelated', 'manipulators': []}
        self.initial = {'profiles': [self.other, {'name': '工作', 'selected': True,
                        'complex_modifications': {'rules': [self.custom]}}]}
        self.config.write_text(json.dumps(self.initial))

    def invoke(self, operation=None, request=None, error=None):
        command = ['/usr/bin/python3', '-I', ROOT / 'sync_rules.py']
        if operation:
            command.append(operation)
        command.extend([SOURCE, self.assets, self.config, self.socket])
        result = subprocess.run(command, text=True, capture_output=True, timeout=10,
                                input=json.dumps(request) if request else None)
        if error:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(error, result.stderr)
            return
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout) if operation else result.stdout

    def rules(self):
        other, active = json.loads(self.config.read_bytes())['profiles']
        self.assertEqual(other, self.other)
        rules = active['complex_modifications']['rules']
        self.assertEqual(rules[0], self.custom)
        return rules[1:]

    def files(self):
        return {p.relative_to(self.folder): p.read_bytes() for p in self.folder.rglob('*') if p.is_file()}

    def test_asset_and_retirement_changes_invalidate_draft_without_removing_custom_rules(self):
        self.invoke()
        asset = self.assets / 'dog.json'
        history = Path(str(self.config) + '.dog.retired')
        for changed in ('asset', 'history', 'selection'):
            with self.subTest(changed=changed):
                draft = self.invoke('--inspect')
                self.assertEqual(draft['status'], 'current')
                draft['settings']['groups']['display'] = False
                if changed == 'asset':
                    data = json.loads(asset.read_bytes())
                    # Even a genuine Dog action in the asset cannot retire a
                    # different profile rule with the same description.
                    data['rules'].append(dict(data['rules'][1], description=self.custom['description']))
                    asset.write_text(json.dumps(data))
                elif changed == 'history':
                    history.write_text(json.dumps([self.custom['description']]))
                else:
                    # A different asset with identical bytes now wins discovery.
                    asset.rename(self.assets / 'a.json')
                before = self.files()
                self.invoke('--apply', draft, error='修改')
                self.assertEqual(self.files(), before)
                current = self.invoke('--inspect')
                self.assertNotEqual(draft['revision'], current['revision'])
                result = self.invoke('--apply', current)
                self.assertEqual(self.invoke('--inspect'), result)
                self.assertEqual(len(self.rules()), 8)
                self.assertFalse(history.exists())

    def test_unwritable_asset_keeps_config_backup_and_draft_valid(self):
        self.invoke()
        asset = self.assets / 'dog.json'
        asset.write_bytes(asset.read_bytes() + b'\n')
        draft = self.invoke('--inspect')
        self.assertEqual(draft['status'], 'outdated')
        draft['settings']['alone'] = 'escape'
        before = self.files()
        self.assets.chmod(0o555)
        try:
            if os.access(self.assets, os.W_OK):
                self.skipTest('Process can bypass directory write permissions')
            self.invoke('--apply', draft, error='Permission denied')
            self.assertEqual(self.files(), before)
        finally:
            self.assets.chmod(0o755)
        self.assertEqual(self.invoke('--apply', draft), self.invoke('--inspect'))

    def test_failed_config_rename_rolls_back_assets_history_and_backup(self):
        self.invoke()
        asset = self.assets / 'dog.json'
        asset.write_bytes(asset.read_bytes() + b'\n')
        history = Path(str(self.config) + '.dog.retired')
        history.write_text('["obsolete"]')
        draft = self.invoke('--inspect')
        draft['settings']['alone'] = 'escape'
        before = self.files()
        sync = runpy.run_path(str(ROOT / 'sync_rules.py'))['sync']
        rename = os.replace

        def fail_config(src, dst):
            if dst == self.config.resolve():
                self.assertFalse(history.exists())
                self.assertNotEqual(asset.read_bytes(), before[asset.relative_to(self.folder)])
                raise PermissionError('failed final rename')
            rename(src, dst)

        with mock.patch.object(os, 'replace', side_effect=fail_config):
            with self.assertRaisesRegex(PermissionError, 'failed final rename'):
                sync(SOURCE, self.assets, self.config, self.socket, '--apply', draft)
        self.assertEqual(self.files(), before)
        self.assertEqual(self.invoke('--apply', draft), self.invoke('--inspect'))
        self.assertFalse(history.exists())

    def test_inspect_install_and_resync(self):
        state = self.invoke('--inspect')
        self.assertEqual(state['profile'], '工作')
        self.assertEqual(state['status'], 'missing')
        self.assertFalse(self.assets.exists())
        self.assertEqual(json.loads(self.config.read_bytes()), self.initial)
        keys = state['settings']['keys']
        self.assertEqual(len(keys), 18)
        self.assertTrue(all(action == key and key in state['supportedKeys'] for action, key in keys.items()))
        state = self.invoke('--apply', state)
        self.assertEqual(state['status'], 'current')
        self.assertEqual(self.invoke('--inspect'), state)
        self.assertEqual(self.rules(), json.loads((self.assets / 'dog.json').read_bytes())['rules'])
        self.assertEqual(json.loads(Path(str(self.config) + '.dog.backup').read_bytes()), self.initial)
        self.assertIn('配置已经是最新版本', self.invoke())
        self.socket = self.folder / 'other.sock'
        self.assertEqual(self.invoke('--inspect')['status'], 'outdated')
        self.invoke()
        self.assertEqual(self.invoke('--inspect')['status'], 'current')

    def test_every_binding_and_group_round_trips(self):
        state = self.invoke('--inspect')
        settings = state['settings']
        keys = list(settings['keys'])
        settings['keys'] = dict(zip(keys, keys[1:] + keys[:1]))
        settings['groups'] = dict.fromkeys(settings['groups'], False)
        settings.update(enabled=False, alone='caps_lock', log=False, excluded=['com.example.A-1', 'org.test.App'])
        result = self.invoke('--apply', state)
        self.assertEqual(result['settings'], settings)
        self.assertEqual(self.invoke('--inspect'), result)
        self.assertIn('配置已经是最新版本', self.invoke())
        # The shared import asset carries only the defaults, not this profile's preferences.
        default = json.loads((self.assets / 'dog.json').read_bytes())['rules']
        self.assertNotIn('frontmost_application_unless', json.dumps(default))
        actual = self.rules()
        self.assertEqual(len(actual), 8)
        for rule, original in zip(actual, default):
            self.assertFalse(rule['enabled'])
            self.assertEqual(len(rule['manipulators']), len(original['manipulators']))
            for m, ref in zip(rule['manipulators'], original['manipulators']):
                self.assertEqual(m['conditions'][-1], {
                    'type': 'frontmost_application_unless',
                    'bundle_identifiers': [r'^com\.example\.A-1$', r'^org\.test\.App$']
                })
                action = ref['from']['key_code']
                if action == 'caps_lock':
                    self.assertEqual(m['to_if_alone'], [{'key_code': 'caps_lock', 'hold_down_milliseconds': 200}])
                    self.assertEqual(m['to_after_key_up'], ref['to_after_key_up'])
                    self.assertEqual(m['to'], ref['to'])
                    continue
                self.assertEqual(m['from']['key_code'], settings['keys'][action])
                self.assertEqual(m['conditions'][:-1], ref['conditions'])
                self.assertEqual(m['to'][0], {'set_variable': {'name': 'dog.toggle_armed', 'value': 0}})
                if action == 'escape':
                    self.assertEqual(m['to'], ref['to'][:-1] + [{'key_code': 'vk_none'}])
                else:
                    self.assertEqual(m['to'], ref['to'])
        self.assertNotIn('shell_command', json.dumps(actual))
        settings['enabled'] = True
        settings['groups']['display'] = True
        result['settings'] = settings
        self.invoke('--apply', result)
        self.assertEqual([r['enabled'] for r in self.rules()], [True, False, False, True, False, False, False, False])
        self.assertEqual(self.invoke('--inspect')['settings'], settings)

    def test_master_switch_disables_every_rule_and_restores_group_choices(self):
        state = self.invoke('--inspect')
        settings = state['settings']
        settings['groups'].update(move=False, full=False)
        settings.update(enabled=False, alone='escape', excluded=['com.apple.Terminal'])
        self.invoke('--apply', state)
        self.assertIn('配置已经是最新版本', self.invoke())
        state = self.invoke('--inspect')
        self.assertEqual(state['settings'], settings)
        rules = self.rules()
        self.assertTrue(all(r['enabled'] is False for r in rules))
        self.assertNotIn('"caps_lock pressed"', json.dumps(rules))
        pressed = {'name': 'dog.caps_lock_pressed', 'type': 'variable_if', 'value': 1}
        paused = dict(pressed, type='variable_unless')
        for rule in rules[1:]:
            for m in rule['manipulators']:
                self.assertIn(pressed, m['conditions'])
                self.assertEqual(paused in m['conditions'], m['from']['key_code'] not in ('f', 'n', 'p', '1', '2', '3'))
        state['settings']['enabled'] = True
        self.invoke('--apply', state)
        rules = self.rules()
        self.assertEqual([r['enabled'] for r in rules], [True, True, True, True, False, True, True, False])
        self.assertTrue(all(paused not in m.get('conditions', []) for r in rules for m in r['manipulators']))
        trigger = rules[0]['manipulators'][-1]
        for result, value in [('to', 1), ('to_after_key_up', 0)]:
            self.assertIn({'set_variable': {'name': 'dog.caps_lock_pressed', 'value': value}}, trigger[result])
        self.assertEqual(self.invoke('--inspect')['settings'], state['settings'])

    def test_missing_group_recovers_swapped_key_without_stealing_other_bindings(self):
        state = self.invoke('--inspect')
        state['settings']['keys'].update(f='g', r='f', g='r')
        self.invoke('--apply', state)
        profile = json.loads(self.config.read_bytes())
        rules = profile['profiles'][1]['complex_modifications']['rules']
        # Delete the full screen group in Karabiner. Both F and R are still taken.
        del rules[5]
        self.config.write_text(json.dumps(profile))
        restored = self.invoke('--inspect')
        self.assertEqual(restored['status'], 'outdated')
        self.assertEqual(restored['settings'], state['settings'])
        self.invoke()
        self.assertEqual(self.invoke('--inspect')['settings'], state['settings'])
        restored = self.invoke('--inspect')
        restored['settings']['groups']['line'] = False
        self.invoke('--apply', restored)
        self.assertEqual(self.invoke('--inspect')['settings'], restored['settings'])

    def test_missing_trigger_recovers_all_remaining_exclusions(self):
        state = self.invoke('--inspect')
        state['settings'].update(enabled=False, excluded=['com.apple.Terminal'])
        self.invoke('--apply', state)
        profile = json.loads(self.config.read_bytes())
        rules = profile['profiles'][1]['complex_modifications']['rules']
        del rules[1]
        self.config.write_text(json.dumps(profile))
        self.assertEqual(self.invoke('--inspect')['settings'], state['settings'])
        # Even when one remaining group differs, keep the union rather than
        # dropping a previously excluded app during the next command-line sync.
        rules[-1]['manipulators'][0]['conditions'][-1]['bundle_identifiers'] = [r'^com\.apple\.Finder$']
        self.config.write_text(json.dumps(profile))
        self.invoke()
        state['settings']['excluded'].append('com.apple.Finder')
        self.assertEqual(self.invoke('--inspect')['settings'], state['settings'])
        for rule in self.rules():
            for m in rule['manipulators']:
                self.assertEqual(m['conditions'][-1]['bundle_identifiers'],
                                 [r'^com\.apple\.Terminal$', r'^com\.apple\.Finder$'])

    def test_tap_and_log(self):
        state = self.invoke('--inspect')
        for alone in ('caps_lock', 'escape', 'none'):
            state['settings'].update(alone=alone, log=True)
            state['settings']['keys']['escape'] = 'f19'
            state = self.invoke('--apply', state)
            self.assertEqual(state, self.invoke('--inspect'))
            base = self.rules()[0]['manipulators']
            self.assertIn('CapsLock+f19', base[0]['to'][-1]['shell_command'])
            trigger = base[-1]
            if alone == 'caps_lock':
                self.assertIn('CapsLock tap', trigger['to_if_alone'][-1]['shell_command'])
            elif alone == 'escape':
                self.assertEqual(trigger['to_if_alone'], [{'key_code': 'escape'}])
            else:
                self.assertNotIn('to_if_alone', trigger)

    def test_profile_switch_and_stale_draft(self):
        state = self.invoke('--inspect')
        state['settings']['keys']['r'] = 'f24'
        state['settings']['groups']['full'] = False
        state = self.invoke('--apply', state)
        changed = json.loads(self.config.read_bytes())
        changed['profiles'][1]['selected'] = False
        changed['profiles'][0]['selected'] = True
        original = json.dumps(changed)
        self.config.write_text(original)
        self.invoke('--apply', state, error='修改')
        self.assertEqual(self.config.read_text(), original)
        other = self.invoke('--inspect')
        self.assertEqual(other['profile'], '其他')
        self.assertEqual(other['status'], 'missing')
        self.assertTrue(other['settings']['groups']['full'])
        self.assertEqual(other['settings']['keys']['r'], 'r')
        self.invoke('--apply', other)
        self.assertEqual(json.loads(self.config.read_bytes())['profiles'][1], changed['profiles'][1])

    def test_bad_input_never_writes(self):
        state = self.invoke('--inspect')
        for option, value, message in (
            ('keys', dict(state['settings']['keys'], k='j'), '重复'),
            ('keys', dict(state['settings']['keys'], escape='caps_lock'), '不支持'),
            ('keys', {}, '不完整'),
            ('groups', dict(state['settings']['groups'], home=0), '分组'),
            ('alone', 'return_or_enter', '无效'),
            ('excluded', ['com.*'], '无效'),
            ('excluded', ['Foo', 'Foo'], '重复'),
            ('log', '0', '无效'),
        ):
            with self.subTest(option=option, value=value):
                invalid = copy.deepcopy(state)
                invalid['settings'][option] = value
                self.invoke('--apply', invalid, error=message)
        self.assertEqual(json.loads(self.config.read_bytes()), self.initial)
        self.assertEqual(list(self.folder.iterdir()), [self.config])

    def test_competing_writer_and_symlink_change(self):
        state = self.invoke('--inspect')
        with self.config.open('rb') as another:
            fcntl.flock(another, fcntl.LOCK_EX)
            self.invoke('--apply', state, error='正在写入')
        self.assertFalse(self.assets.exists())
        target = self.folder / 'other.json'
        self.config.rename(target)
        self.config.symlink_to(target)
        self.invoke('--apply', state, error='修改')
        self.assertEqual(json.loads(target.read_bytes()), self.initial)
        self.assertFalse(Path(str(self.config) + '.dog.backup').exists())


if __name__ == '__main__':
    unittest.main()
