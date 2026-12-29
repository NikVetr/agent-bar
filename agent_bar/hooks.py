"""Add agent-bar's hooks to Claude Code's and Codex's settings, or take them out, keeping every other hook."""
import json
import shlex
import shutil
import sys
import time
from pathlib import Path

from .state import atomic_json

MODULE = '-m agent_bar.hook'
# Events the metadata-only observer watches, with their tool matchers.
EVENTS = {
    'claude': {'UserPromptSubmit': None, 'Stop': None, 'StopFailure': None, 'PermissionRequest': '*', 'Elicitation': '*',
               'ElicitationResult': '*', 'PostToolUse': '*', 'PreToolUse': 'AskUserQuestion', 'SessionEnd': None},
    'codex': {'UserPromptSubmit': None, 'Stop': None, 'PermissionRequest': '*', 'PostToolUse': '*',
              'PreToolUse': '.*request_user_input.*', 'Interrupt': None},
}


def settings(provider, home=None):
    return Path(home or Path.home()) / ('.claude/settings.json' if provider == 'claude' else '.codex/hooks.json')


def wanted(provider):
    """(event, matcher, hook) for each hook agent-bar needs, run by this installation's Python."""
    base = f'{shlex.quote(sys.executable)} {MODULE}'
    observer = base + (' codex' if provider == 'codex' else '')
    hooks = [(event, matcher, {'type': 'command', 'command': observer, 'timeout': 3})
             for event, matcher in EVENTS[provider].items()]
    if provider == 'claude':
        # Runs in the background after each turn, and after one an API error ended (such as a usage limit, so that a
        # message at the reset can wake it), and wakes the chat for a new message when waking is on, for up to a week;
        # exec leaves no shell waiting beside it.
        for event in ['Stop', 'StopFailure']:
            hooks.append((event, None, {'type': 'command', 'command': f'exec {base} wait', 'asyncRewake': True, 'timeout': 604800}))
    return hooks


def command_words(handler):
    command = handler.get('command')
    if not isinstance(command, str): return []
    if isinstance(handler.get('args'), list): return [command, *handler['args']]
    try: words = shlex.split(command)
    except ValueError: return []
    return words[1:] if words[:1] == ['exec'] else words


def hook_kind(words):
    """Match only the Python module and argument lists Agent Bar installs."""
    if len(words) < 3 or words[1:3] != ['-m', 'agent_bar.hook']: return None
    if words[0] != sys.executable and Path(words[0]).name.casefold().rstrip('0123456789.') != 'python': return None
    if words[3:] == ['wait']: return 'waiter'
    if words[3:] in ([], ['codex']): return 'observer'
    return None


def write(path, data, before):
    if json.dumps(data, sort_keys=True) == before: return False
    if path.exists():
        backup = path.with_name(f'{path.name}.before-agent-bar-{int(time.time())}')
        shutil.copy2(path, backup)
        print(f'Backup: {backup}')
    # A settings file linked from elsewhere, such as a dotfiles folder, is edited where it lives, indented as the
    # tools write it.
    atomic_json(path.resolve(), data, indent=2)
    return True


def strip(hooks, keep=lambda event, matcher, hook: False):
    """Drop agent-bar's hooks except those `keep` accepts, and any entries or events left empty."""
    for event in list(hooks):
        for entry in hooks[event]:
            entry['hooks'] = [hook for hook in entry.get('hooks', [])
                              if hook.get('type') != 'command' or not hook_kind(command_words(hook))
                              or keep(event, entry.get('matcher'), hook)]
        hooks[event] = [entry for entry in hooks[event] if entry['hooks']]
        if not hooks[event]: del hooks[event]


def install(provider):
    path = settings(provider)
    data = json.loads(path.read_text()) if path.exists() else {}
    before = json.dumps(data, sort_keys=True)
    hooks = data.setdefault('hooks', {})
    missing = wanted(provider)
    def keep(event, matcher, hook):
        item = event, matcher, hook
        if item not in missing: return False
        missing.remove(item)
        return True
    strip(hooks, keep)
    for event, matcher, hook in missing:
        entries = hooks.setdefault(event, [])
        entries.append({**({'matcher': matcher} if matcher else {}), 'hooks': [hook]})
    if write(path, data, before): print(f'Installed {provider} hooks in {path}')


def remove(provider):
    path = settings(provider)
    if not path.exists(): return
    data = json.loads(path.read_text())
    before = json.dumps(data, sort_keys=True)
    strip(data.get('hooks', {}))
    if write(path, data, before): print(f'Removed {provider} hooks from {path}')


def registrations(data):
    """Yield the event, matcher and handler from a hook settings document."""
    groups = data.get('hooks', {}) if isinstance(data, dict) else None
    if not isinstance(groups, dict): raise ValueError('expected a hook event map')
    for event, entries in groups.items():
        if not isinstance(entries, list): raise ValueError(f'{event}: expected a list of matchers')
        for entry in entries:
            if not isinstance(entry, dict) or not isinstance(entry.get('hooks'), list):
                raise ValueError(f'{event}: invalid matcher group')
            for handler in entry['hooks']:
                if not isinstance(handler, dict): raise ValueError(f'{event}: invalid hook handler')
                yield event, entry.get('matcher'), handler


def installed(provider, home=None):
    """Which of agent-bar's hooks the provider's settings hold, by kind."""
    try:
        data = json.loads(settings(provider, home).read_text())
        actual = list(registrations(data))
    except (OSError, ValueError): return {}
    required = wanted(provider)
    kinds = ['observer', 'waiter'] if provider == 'claude' else ['observer']
    result = {}
    for kind in kinds:
        expected = [item for item in required if hook_kind(command_words(item[2])) == kind]
        result[kind] = bool(expected) and all(item in actual for item in expected)
    return result
