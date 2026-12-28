"""A saved conversation as Markdown or HTML: the messages between you and the agent, in order, as History indexes
them (no tool calls, tool results, reasoning or client-supplied context)."""
import contextlib
import html
import json
import re
import shutil
import sqlite3
import subprocess
from datetime import datetime
from pathlib import Path

from . import bridge, history_search
from .providers import CODEX_ROLLOUT, codex_rollouts
from .state import ROOT

CWD = re.compile(rb'"cwd":\s*"((?:[^"\\]|\\.)*)"')
FORMATS = {'markdown': '.md', 'html': '.html'}
NAMES = {'claude': 'Claude', 'codex': 'Codex'}


def transcripts(key, home):
    """The transcript files of a saved conversation, oldest first: a Codex thread continued in a later file has
    several."""
    provider, _, ident = key.partition(':')
    if not re.fullmatch(r'[a-zA-Z0-9_-]+', ident):
        raise ValueError('Expected a conversation identifier without patterns or path separators')
    if provider == 'claude':
        found = list((home / '.claude/projects').glob(f'*/{ident}.jsonl'))
        if len(found) > 1: raise ValueError(f'Ambiguous Claude conversation {ident}')
        return found
    if provider == 'codex':
        threads = codex_rollouts(home)
        matches = [sid for sid in threads if sid.startswith(ident)]
        if len(matches) > 1: raise ValueError(f'Ambiguous Codex identifier {ident}, use the full conversation ID')
        if matches: return threads[matches[0]]
        database = home / '.codex/state_5.sqlite'
        if database.exists():
            with contextlib.closing(sqlite3.connect(f'file:{database}?mode=ro', uri=True, timeout=2)) as connection:
                row = connection.execute('SELECT rollout_path FROM threads WHERE id=?', (ident,)).fetchone()
            if row and row[0] and (path := Path(row[0])).is_file():
                match = CODEX_ROLLOUT.fullmatch(path.name)
                if not match or match[1] == ident: return [path]
        return []
    raise ValueError('Only Claude Code and Codex conversations can be exported')


def read(key, home):
    """The conversation's messages as (role, text, time) and the folder it ran in."""
    paths = transcripts(key, home)
    if not paths: raise ValueError(f'No saved transcript for {key}')
    provider, messages, folder = key.split(':', 1)[0], [], None
    for path in paths:
        with path.open('rb') as stream:
            for line in stream:
                try:
                    if folder is None and (match := CWD.search(line)): folder = json.loads(f'"{match[1].decode()}"')
                    message = history_search.dialogue(line, provider)
                    if message: messages.append((*message, history_search.stamp(line)))
                except (ValueError, TypeError, AttributeError): continue
    return messages, folder


def title_of(key, root):
    try: rows = json.loads((Path(root) / 'inventory.json').read_text())['conversations']
    except (OSError, ValueError, KeyError): return None
    return next((row['title'] for row in rows if row['key'] == key), None)


def when(at):
    return datetime.fromtimestamp(at).strftime('%Y-%m-%d %H:%M') if at else ''


def markdown(title, key, folder, messages, starts=None):
    """The conversation as Markdown; `starts`, when given, receives each message's first text line (1-based)."""
    agent = NAMES[key.split(':')[0]]
    where = f' in `{folder}`' if folder else ''
    lines = [f'# {title}', '', f'{agent} conversation `{key}`{where}.',
             f'Exported {when(datetime.now().timestamp())} by Agent Bar: your messages and the agent\'s replies, without tool calls.', '']
    line = len(lines) + 1
    for role, text, at in messages:
        lines += [f'## {"You" if role == "user" else agent}' + (f' · {when(at)}' if at else ''), '', text, '']
        if starts is not None: starts.append(line + 2)
        line += 4 + text.count('\n')
    return '\n'.join(lines)


SYMBOLS = {'claude': '✳', 'codex': '⌘'}


def page(title, key, folder, messages):
    """The conversation as a message thread: your messages on the right, the agent's on the left, each beside a badge."""
    provider = key.split(':')[0]
    agent = NAMES[provider]
    def block(role, text, at):
        mine = role == 'user'
        badge = '<div class="badge" aria-hidden="true">You</div>' if mine else f'<div class="badge" aria-hidden="true">{SYMBOLS[provider]}</div>'
        return (f'<div class="row {role}">{badge}<article><header>{"You" if mine else agent}<time>{when(at)}</time></header>'
                f'<div class="text">{html.escape(text)}</div></article></div>')
    blocks = '\n'.join(block(*message) for message in messages)
    where = f' in <code>{html.escape(folder)}</code>' if folder else ''
    return f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)}</title>
<style>
:root {{ --bg: #fbfbfa; --fg: #1d2129; --muted: #69707d; --you: #e3ecfa; --you-badge: #3b6fc4; --agent: #ffffff; --line: #dfe3e8;
  --claude: #c2603e; --codex: #13806e; }}
@media (prefers-color-scheme: dark) {{ :root {{ --bg: #16181c; --fg: #e6e8eb; --muted: #9aa3ad; --you: #1f2b3d; --you-badge: #83bafa;
  --agent: #1c1f24; --line: #2c3138; --claude: #e6a187; --codex: #79cfbf; }} }}
body {{ margin: 0; background: var(--bg); color: var(--fg); font: 15px/1.55 system-ui, sans-serif; }}
main {{ max-width: 860px; margin: 0 auto; padding: 32px 16px 64px; }}
h1 {{ font-size: 22px; margin: 0 0 4px; }}
.meta {{ color: var(--muted); font-size: 13px; margin-bottom: 24px; }}
.row {{ display: flex; gap: 10px; align-items: flex-start; margin: 14px 0; }}
.row.user {{ flex-direction: row-reverse; }}
.badge {{ flex: none; width: 34px; height: 34px; border-radius: 50%; display: grid; place-items: center; margin-top: 2px;
  border: 1.5px solid var(--{provider}); color: var(--{provider}); font-size: 17px; }}
.row.user .badge {{ border-color: var(--you-badge); color: var(--you-badge); font-size: 11px; font-weight: 600; }}
article {{ min-width: 0; max-width: 80%; border: 1px solid var(--line); border-radius: 14px; border-top-left-radius: 4px;
  padding: 10px 14px; background: var(--agent); }}
.row.user article {{ background: var(--you); border-color: transparent; border-radius: 14px; border-top-right-radius: 4px; }}
header {{ font-weight: 600; font-size: 13px; display: flex; gap: 12px; margin-bottom: 4px; }}
.row.user header {{ flex-direction: row-reverse; }}
time {{ color: var(--muted); font-weight: 400; }}
.text {{ white-space: pre-wrap; overflow-wrap: anywhere; }}
code {{ font-size: 13px; }}
@media (max-width: 600px) {{ article {{ max-width: 88%; }} .badge {{ width: 28px; height: 28px; }} }}
</style></head>
<body><main><h1>{html.escape(title)}</h1>
<div class="meta">{agent} conversation <code>{html.escape(key)}</code>{where}. Exported {when(datetime.now().timestamp())} by Agent Bar:
your messages and the agent's replies, without tool calls.</div>
{blocks}
</main></body></html>
'''


def downloads(home):
    """The desktop's Downloads folder, or ~/Downloads."""
    try:
        folder = subprocess.run(['xdg-user-dir', 'DOWNLOAD'], capture_output=True, text=True, timeout=5).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        folder = ''
    return Path(folder) if folder and Path(folder) != home else home / 'Downloads'


def export(key, fmt='markdown', output=None, home=None, root=ROOT):
    """Write the conversation to `output` (a .md or .html file, or a folder for a generated name; Downloads by default) without
    replacing an existing file. Returns the path and the number of messages."""
    if fmt not in FORMATS: raise ValueError(f'Unknown format {fmt}; use markdown or html')
    home = Path(home or Path.home())
    messages, folder = read(key, home)
    if not messages: raise ValueError('This conversation has no messages to export')
    title = title_of(key, root) or (messages[0][1].splitlines()[0][:80] if messages[0][0] == 'user' else key)
    target = Path(output).expanduser() if output else downloads(home)
    base, number = None, 2
    # A path ending in .md or .html names the file; any other names a folder, made if missing.
    if target.suffix.lower() not in ('.md', '.markdown', '.html', '.htm') or target.is_dir():
        slug = re.sub(r'[^\w.-]+', '-', title).strip('-')[:60] or key.split(':')[1][:8]
        target.mkdir(parents=True, exist_ok=True)
        base = target / f'{slug}-{datetime.now().strftime("%Y-%m-%d")}'
        target = base.with_name(base.name + FORMATS[fmt])
    render = markdown if fmt == 'markdown' else page
    text = render(title, key, folder, messages)
    while True:
        try:
            with target.open('x') as stream: stream.write(text)
            break
        except FileExistsError:
            if base is None: raise ValueError(f'{target} already exists') from None
            target, number = base.with_name(f'{base.name}-{number}{FORMATS[fmt]}'), number + 1
    return {'ok': True, 'path': str(target), 'messages': len(messages)}


def transcript(key, query='', message=1, hit=None, *, role=None, after=None, before=None, home=None, root=ROOT):
    """Write the conversation as Markdown to Agent Bar's transcripts folder (replacing the copy from last time) and open
    it in VS Code: at occurrence `hit` of the search `query` in its `message`th matching message (newest first, as
    search-history counts them), or at the top. Returns the path, line and column."""
    home, root = Path(home or Path.home()), Path(root)
    messages, folder = read(key, home)
    if not messages: raise ValueError('This conversation has no messages to show')
    title = title_of(key, root) or (messages[0][1].splitlines()[0][:80] if messages[0][0] == 'user' else key)
    starts = []
    text = markdown(title, key, folder, messages, starts)
    line = column = 1
    if query:
        position, body, offset = history_search.located(key, query, message, hit, root / 'history-search.sqlite',
                                                        role=role, after=after, before=before)
        # The index and the transcript hold the same messages in the same order, unless the transcript changed since
        # its last scan.
        index = position - 1 if position <= len(messages) and messages[position - 1][1] == body else next(
            (i for i, (_, text_, _) in enumerate(messages) if text_ == body), None)
        if index is None: raise ValueError('That message is no longer in the transcript; refresh History with ⟳')
        before_hit = body[:offset]
        line = starts[index] + before_hit.count('\n')
        column = offset - before_hit.rfind('\n')
    target = root / 'transcripts' / f'{key.replace(":", "-")}.md'
    target.parent.mkdir(mode=0o700, exist_ok=True)
    target.write_text(text)
    show(target, line, column, folder, root)
    return {'ok': True, 'path': str(target), 'line': line, 'column': column, 'messages': len(messages)}


def show(path, line, column, folder, root=ROOT):
    """Open `path` at a line and column: in the VS Code window on the conversation's folder when one is open, else in
    VS Code's last window; without VS Code, in the desktop's default application."""
    code = shutil.which('code')
    if code:
        command = [code, *([folder] if folder and bridge.folder_windows(folder, root) else []), '--goto', f'{path}:{line}:{column}']
    elif opener := shutil.which('xdg-open'):
        command = [opener, str(path)]
    else:
        raise ValueError(f'Neither VS Code (code) nor xdg-open is on PATH to open {path}')
    subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)
