"""Inspect and sync Dog in the active Karabiner profile without reformatting user settings."""
import copy
from contextlib import ExitStack, suppress
from dataclasses import dataclass, replace
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
from typing import Optional

# Mask comments, never quoted strings. Offsets in the masked and original text stay identical.
JSONC = re.compile(r'"(?:\\.|[^"\\])*"|//[^\r\n]*|/\*[\s\S]*?\*/')
DECODER = json.JSONDecoder()
SPACE = re.compile(r'[ \t\r\n]*')

# Each action is identified by its default key in the bundled template. These
# identifiers never change when the user remaps an action or switches profiles.
GROUPS = {
    'home': ('u', 'i'), 'line': ('o',), 'display': ('f1', 'f2'), 'full': ('f',),
    'resize': ('r',), 'tile': ('g',), 'move': ('n', 'p', '1', '2', '3')
}
ACTIONS = ['escape', 'h', 'j', 'k', 'l'] + [key for keys in GROUPS.values() for key in keys]
SUPPORTED_KEYS = (list('abcdefghijklmnopqrstuvwxyz1234567890') +
                  ['f' + str(n) for n in range(1, 25)] +
                  'escape tab spacebar return_or_enter delete_or_backspace delete_forward '
                  'left_arrow down_arrow up_arrow right_arrow home end page_up page_down '
                  'hyphen equal_sign open_bracket close_bracket backslash semicolon quote '
                  'grave_accent_and_tilde comma period slash'.split() +
                  ['keypad_' + key for key in list('0123456789') +
                   'period slash asterisk hyphen plus enter equal_sign'.split()])
BUNDLE_ID = re.compile(r'[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*')
CHANGED_ERROR = 'Karabiner 配置已被其他程序修改，请刷新后重试'
# Inverse of each shortcut's variable_if. Marks groups paused by the master
# switch, distinct from groups disabled individually, even with stale variables.
PAUSED_GROUP = {'type': 'variable_unless', 'name': 'dog.caps_lock_pressed', 'value': 1}


def validate_settings(settings):
    if not isinstance(settings, dict):
        raise ValueError('缺少 CapsLock 设置')
    if type(settings.get('enabled')) is not bool or type(settings.get('log')) is not bool:
        raise ValueError('CapsLock 开关值无效')
    if settings.get('alone') not in ('none', 'escape', 'caps_lock'):
        raise ValueError('单按 CapsLock 的操作无效')
    groups = settings.get('groups')
    if (not isinstance(groups, dict) or groups.keys() != GROUPS.keys()
            or not all(type(v) is bool for v in groups.values())):
        raise ValueError('快捷键分组开关无效')
    keys = settings.get('keys')
    if not isinstance(keys, dict) or keys.keys() != set(ACTIONS):
        raise ValueError('快捷键操作列表不完整')
    for key in keys.values():
        if key not in SUPPORTED_KEYS:
            raise ValueError('快捷键包含不支持的按键')
    if len(set(keys.values())) != len(keys):
        raise ValueError('快捷键重复，请为每个操作选择不同的按键')
    excluded = settings.get('excluded')
    if (not isinstance(excluded, list) or len(excluded) > 100
            or not all(isinstance(x, str) and len(x) <= 255 and BUNDLE_ID.fullmatch(x) for x in excluded)
            or len(set(excluded)) != len(excluded)):
        raise ValueError('排除的应用标识无效、重复或超过 100 个')


def group_id(rule):
    keys = {m['from']['key_code'] for m in rule['manipulators']}
    if 'caps_lock' in keys:
        return None  # The base rule owns CapsLock down/up, toggle and the four arrows.
    for name, actions in GROUPS.items():
        if keys == set(actions):
            return name
    raise ValueError('无法识别 Dog 快捷键规则分组')


def destination(manipulator):
    """Identify an action by its output within a group, independent of input key and order."""
    if manipulator.get('from', {}).get('key_code') == 'caps_lock':
        return 'trigger'
    for event in manipulator.get('to', []):
        payload = event.get('send_user_command', {}).get('payload')
        if isinstance(payload, dict):
            return payload.get('action')
        if 'key_code' in event:
            return event['key_code']
    return None


def bundle_pattern(name):
    return '^' + name.replace('.', r'\.') + '$'


def excluded_apps(manipulator):
    # Only decode exact, anchored identifiers; never interpret arbitrary
    # regular expressions from the user's profile as app identifiers.
    for condition in manipulator.get('conditions', []):
        if condition.get('type') != 'frontmost_application_unless':
            continue
        for pattern in condition.get('bundle_identifiers', []):
            name = pattern[1:-1].replace(r'\.', '.')
            if BUNDLE_ID.fullmatch(name) and pattern == bundle_pattern(name):
                yield name


def read_settings(template, installed):
    # Read from the selected profile itself. The shared rule asset must never
    # carry another profile's key bindings, enabled flags or excluded apps.
    settings = dict(groups={}, keys={}, alone='none', log=True)
    excluded = []
    master_off = False
    for rule in template:
        current = installed.get(rule['description'], {})
        group = group_id(rule)
        if group is None:
            if current:
                settings['enabled'] = current.get('enabled', True)
        else:
            settings['groups'][group] = current.get('enabled', True)
        by_output = {destination(m): m for m in current.get('manipulators', [])}
        for default in rule['manipulators']:
            m = by_output.get(destination(default))
            if not m:
                continue
            # A profile may lose a group in Karabiner. Recover all exact app
            # exclusions from the remaining actions, even without the trigger.
            excluded.extend(excluded_apps(m))
            if group is not None and PAUSED_GROUP in m.get('conditions', []):
                master_off = True
                settings['groups'][group] = True
            action = default['from']['key_code']
            if action == 'caps_lock':
                for event in m.get('to_if_alone', []):
                    if event.get('key_code') in ('escape', 'caps_lock'):
                        settings['alone'] = event['key_code']
                continue
            key = m.get('from', {}).get('key_code')
            if key in SUPPORTED_KEYS:
                settings['keys'][action] = key
            if action == 'escape':
                settings['log'] = any('shell_command' in e for e in m.get('to', []))
    settings.setdefault('enabled', not master_off)
    settings['excluded'] = list(dict.fromkeys(excluded))

    # Fill gaps after reading every binding. If another action took a missing
    # action's default key, follow the swaps back to the now unused key.
    owners = {key: action for action, key in settings['keys'].items()}
    for action in ACTIONS:
        if action not in settings['keys']:
            key = action
            while key in owners:
                key = owners[key]
            settings['keys'][action] = key
    return settings


def tap_events(settings, log_command):
    if settings['alone'] == 'escape':
        return [{'key_code': 'escape'}]
    # to_if_alone emits key-down and key-up together; Caps Lock needs a hold.
    events = [{'key_code': 'caps_lock', 'hold_down_milliseconds': 200}]
    if settings['log']:
        events.append({'shell_command': log_command.replace('CapsLock+Esc', 'CapsLock tap')})
    return events


def render_rules(template, installed, settings):
    rules = copy.deepcopy(template)
    excluded = [bundle_pattern(name) for name in settings['excluded']]
    log_command = next(e['shell_command'] for r in template for m in r['manipulators']
                       for e in m.get('to', []) if 'shell_command' in e)
    for rule in rules:
        group = group_id(rule)
        enabled = settings['enabled'] and (group is None or settings['groups'][group])
        if not enabled or 'enabled' in installed.get(rule['description'], {}):
            rule['enabled'] = enabled
        for m in rule['manipulators']:
            action = m['from']['key_code']
            if group is not None and not settings['enabled'] and settings['groups'][group]:
                m['conditions'].append(PAUSED_GROUP)
            if excluded:
                m.setdefault('conditions', []).append({
                    'type': 'frontmost_application_unless', 'bundle_identifiers': excluded
                })
            if action == 'caps_lock':
                if settings['alone'] != 'none':
                    m['to_if_alone'] = tap_events(settings, log_command)
                continue
            key = settings['keys'][action]
            m['from']['key_code'] = key
            if action == 'escape':
                if not settings['log']:
                    # Keep caps_lock non-final so its synthetic key-up honors the 200 ms hold.
                    m['to'][-1] = {'key_code': 'vk_none'}
                elif key != 'escape':
                    m['to'][-1] = {'shell_command': log_command.replace('CapsLock+Esc', 'CapsLock+' + key)}
    return rules


def mask(text):
    return JSONC.sub(lambda m: m[0] if m[0][0] == '"' else ' ' * len(m[0]), text)


def members(text, start):
    """Index immediate members of a validated, comment-masked object or array."""
    pos = SPACE.match(text, start + 1).end()
    index = {}
    while text[pos] not in ']}':
        key = len(index)
        if text[start] == '{':
            key, pos = DECODER.raw_decode(text, pos)
            pos = SPACE.match(text, SPACE.match(text, pos).end() + 1).end()
        _, end = DECODER.raw_decode(text, pos)
        index[key] = (pos, end)
        pos = SPACE.match(text, end).end()
        if text[pos] == ',':
            pos = SPACE.match(text, pos + 1).end()
    return index


def serialize(obj, indent):
    return json.dumps(obj, indent=4, ensure_ascii=False).replace('\n', '\n' + indent)


def dog_rule(rule):
    # Neither descriptions from a shared asset nor the retirement list prove
    # ownership. Every Dog action, including the trigger, sets this variable.
    actions = rule.get('manipulators')
    return bool(actions) and all(
        any(event.get('set_variable', {}).get('name') == 'dog.toggle_armed'
            for event in action.get('to', [])) for action in actions)


def update_profile(original, clean, active, profile, rules, retired):
    start = members(clean, SPACE.match(clean).end())['profiles'][0]
    start = members(clean, start)[active][0]
    existing = profile
    for key in ('complex_modifications', 'rules'):
        fields = members(clean, start)
        if key not in fields:
            # Insert immediately after the opening brace, leaving all existing text intact.
            indent = re.match(r'[ \t]*', original[original.rfind('\n', 0, start) + 1:])[0] + '    '
            value = {'rules': rules} if key == 'complex_modifications' else rules
            added = '\n' + indent + json.dumps(key) + ': ' + serialize(value, indent)
            return original[:start + 1] + added + (',' if fields else '\n' + indent[:-4]) + original[start + 1:]
        start, end = fields[key]
        existing = existing[key]

    by_name = {r['description']: r for r in rules}
    remaining = dict(by_name)
    spans = members(clean, start)
    chunks = []
    changed = False
    left = start + 1
    base_indent = re.match(r'[ \t]*', original[original.rfind('\n', 0, start) + 1:])[0]
    for i, old in enumerate(existing):
        a, b = spans[i]
        right = SPACE.match(clean, b).end()  # comma or closing bracket
        name = old.get('description')
        fragment = original[a:b]
        if name in remaining:
            replacement = remaining.pop(name)
            if old != replacement:
                fragment = serialize(replacement, base_indent + '    ')
                changed = True
        elif name in by_name or (name in retired and dog_rule(old)):
            changed = True  # duplicate or obsolete project rule
            left = right + 1
            continue
        chunks.append(original[left:a] + fragment + original[b:right])
        left = right + 1

    if not changed and not remaining:
        return original
    if not existing:
        chunks_prefix = original[start + 1:end - 1]  # comments inside an empty array
    else:
        chunks_prefix = ''
    for rule in remaining.values():
        chunks.append('\n' + base_indent + '    ' + serialize(rule, base_indent + '    '))
    return original[:start + 1] + chunks_prefix + ','.join(chunks) + '\n' + base_indent + original[end - 1:]


def validate_endpoint(endpoint):
    # Reserve 11 bytes for the status client's /q-XXXXXXXX in the same directory.
    if not os.path.isabs(endpoint) or len(endpoint.encode('utf-8')) > 103:
        raise ValueError('Karabiner 套接字路径必须为绝对路径，且不能超过 103 个 UTF-8 字节')
    if len(os.path.dirname(endpoint).encode('utf-8')) > 92:
        raise ValueError('套接字父目录不能超过 92 个 UTF-8 字节，请为状态查询预留空间')


def find_asset(assets, title):
    for path in sorted(assets.glob('*.json')):
        if not path.is_file() or path.is_symlink():
            continue
        data = path.read_bytes()
        try:
            old = json.loads(mask(data.decode('utf-8')))
        except (ValueError, UnicodeError):
            continue
        if isinstance(old, dict) and old.get('title') == title:
            return path, data
    path = assets / 'dog.json'
    index = 1
    while os.path.lexists(path):
        index += 1
        path = assets / ('dog-' + str(index) + '.json')
    return path, None


def optional_file(path):
    if path.is_symlink():
        raise ValueError('无法安全更新符号链接：' + str(path))
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


@dataclass(frozen=True)
class Snapshot:
    target: Path
    data: bytes
    asset: Path
    asset_data: Optional[bytes]
    history: Path
    history_data: Optional[bytes]

    @classmethod
    def read(cls, config, assets, title):
        target = config.resolve(strict=True)
        history = Path(str(target) + '.dog.retired')
        asset, asset_data = find_asset(assets.resolve(), title)
        return cls(target, target.read_bytes(), asset, asset_data, history, optional_file(history))

    def revision(self, rendered):
        # Include asset selection, absence vs empty files, and the actual
        # template (including the command endpoint) used to preview the edit.
        digest = hashlib.sha256()
        for value in (os.fsencode(self.target), self.data, os.fsencode(self.asset), self.asset_data,
                      os.fsencode(self.history), self.history_data, rendered):
            digest.update(b'-' if value is None else b'+' + hashlib.sha256(value).digest())
        return digest.hexdigest()


def stage(stack, path, data, mode):
    if data is None:
        return None

    def cleanup():
        # A temporary file left behind must not turn a committed edit into a
        # failed apply. Most files have already been renamed at this point.
        with suppress(OSError):
            tmp.unlink()

    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        stack.callback(cleanup)
        f.write(data)
        os.fchmod(f.fileno(), mode)
    return tmp


def install(path, tmp, exclusive):
    if tmp is None:
        path.unlink()
    elif exclusive:
        os.link(tmp, path)  # Never clobber a new file created by another writer.
    else:
        os.replace(tmp, path)


def commit(config, assets, title, before, after):
    def verify(expected):
        if Snapshot.read(config, assets, title) != expected:
            raise ValueError(CHANGED_ERROR)

    # Lock before touching any file. Karabiner itself need not honor the lock,
    # so also check all inputs just before the final configuration rename.
    with before.target.open('rb') as original, ExitStack() as stack:
        try:
            fcntl.flock(original, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError('Karabiner 配置正在写入，请稍后重试')
        verify(before)
        if before == after:
            return
        before.asset.parent.mkdir(parents=True, exist_ok=True)
        changes = [(before.history, before.history_data, after.history_data, 0o600),
                   (before.asset, before.asset_data, after.asset_data, 0o644)]
        if before.data != after.data:
            mode = stat.S_IMODE(os.fstat(original.fileno()).st_mode)
            backup = Path(str(config) + '.dog.backup')
            changes.append((backup, optional_file(backup), before.data, mode))
            main = stage(stack, before.target, after.data, mode)

        # Stage both the new contents and rollback copies before publishing
        # anything. No auxiliary write may fail after the keyboard changes.
        staged = []
        for path, old, new, mode in changes:
            if old == new:
                continue
            undo = stage(stack, path, old, stat.S_IMODE(path.stat().st_mode)) if old is not None else None
            staged.append((path, old, new, stage(stack, path, new, mode), undo))
        verify(before)
        done = []
        try:
            for path, old, new, tmp, undo in staged:
                if optional_file(path) != old:
                    raise ValueError(CHANGED_ERROR)
                install(path, tmp, exclusive=old is None)
                done.append((path, new, undo))
            verify(replace(after, data=before.data))
            if before.data != after.data:
                os.replace(main, before.target)
        except (OSError, ValueError) as error:
            failed = []
            for path, new, undo in reversed(done):
                try:
                    if optional_file(path) != new:
                        raise ValueError(CHANGED_ERROR)
                    install(path, undo, exclusive=new is None)
                except (OSError, ValueError):
                    failed.append(str(path))
            if failed:
                raise ValueError('未写入键盘配置。以下文件无法还原，请重新载入：' + '、'.join(failed)) from error
            raise


def sync(source_path, assets, config, endpoint, operation='sync', request=None):
    source = json.loads(source_path.read_bytes())
    endpoint = str(endpoint)
    validate_endpoint(endpoint)
    for rule in source['rules']:
        for manipulator in rule['manipulators']:
            for event in manipulator.get('to', []):
                if 'send_user_command' in event:
                    event['send_user_command']['endpoint'] = endpoint

    rendered = (json.dumps(source, indent=4, ensure_ascii=False) + '\n').encode()
    before = Snapshot.read(config, assets, source['title'])
    if operation == '--apply' and (not isinstance(request, dict) or
                                    request.get('revision') != before.revision(rendered)):
        raise ValueError(CHANGED_ERROR)
    original = before.data.decode('utf-8')
    clean = mask(original)
    profiles = json.loads(clean).get('profiles')
    if not isinstance(profiles, list) or not profiles:
        raise ValueError('Karabiner 配置中没有 profile')
    active = next((i for i, p in enumerate(profiles) if p.get('selected') is True), 0)
    profile = profiles[active]
    name = profile.get('name') or '配置 ' + str(active + 1)
    existing = profile.get('complex_modifications', {}).get('rules', [])
    if not isinstance(existing, list):
        raise ValueError('complex_modifications.rules 不是数组')
    # Preserve the first occurrence when removing duplicate Dog groups.
    installed = {r.get('description'): r for r in reversed(existing)}
    if operation == '--apply':
        if request.get('profile') != name:
            raise ValueError(CHANGED_ERROR)
        settings = request.get('settings')
    else:
        settings = read_settings(source['rules'], installed)
    if operation != '--inspect':
        validate_settings(settings)
    rules = render_rules(source['rules'], installed, settings)

    # The shared asset changes on the first sync, but other profiles may still
    # use retired rules. Keep their names only until the last profile is synced.
    previous = json.loads(mask(before.asset_data.decode('utf-8'))).get('rules', []) if before.asset_data else []
    pending = set(json.loads(before.history_data)) if before.history_data is not None else set()
    retired = pending | {r['description'] for r in previous if r.get('description') and dog_rule(r)}
    retired.difference_update(r['description'] for r in source['rules'])
    updated = update_profile(original, clean, active, profile, rules, retired)
    if operation == '--inspect':
        if not any(r['description'] in installed for r in rules):
            status = 'missing'
        elif updated != original or before.asset_data != rendered:
            status = 'outdated'
        else:
            status = 'current'
        return dict(profile=name, revision=before.revision(rendered), status=status,
                    settings=settings, supportedKeys=SUPPORTED_KEYS)
    if retired:
        remaining = {rule.get('description') for profile in json.loads(mask(updated))['profiles']
                     for rule in profile.get('complex_modifications', {}).get('rules', [])
                     if rule.get('description') in retired and dog_rule(rule)}
        retired.intersection_update(remaining)
    history_data = before.history_data
    if retired != pending:
        history_data = json.dumps(sorted(retired), ensure_ascii=False).encode() if retired else None
    after = replace(before, data=updated.encode(), asset_data=rendered, history_data=history_data)
    commit(config, assets, source['title'], before, after)
    if operation == '--apply':
        return dict(profile=name, revision=after.revision(rendered), status='current',
                    settings=settings, supportedKeys=SUPPORTED_KEYS)
    print('Karabiner 配置已更新。' if updated != original else 'Karabiner 配置已经是最新版本。')
    print('Karabiner 规则资源：' + str(after.asset))


if __name__ == '__main__':
    try:
        if sys.argv[1:2] == ['--check-endpoint']:
            validate_endpoint(sys.argv[2])
        elif sys.argv[1:2] in (['--inspect'], ['--apply']):
            request = json.load(sys.stdin.buffer) if sys.argv[1] == '--apply' else None
            result = sync(*map(Path, sys.argv[2:]), operation=sys.argv[1], request=request)
            print(json.dumps(result, ensure_ascii=False))
        else:
            sync(*map(Path, sys.argv[1:]))
    except (ValueError, OSError) as error:
        sys.exit(str(error))
    except (TypeError, AttributeError, KeyError, IndexError, StopIteration):
        sys.exit('Karabiner 配置或 Dog 规则格式错误')
