"""Local full-text index of the visible dialogue in saved conversations."""
import json
import re
import sqlite3
import time
from contextlib import closing
from datetime import datetime
from pathlib import Path
from uuid import uuid4

from .providers import epoch
from .state import ROOT

INDEX = ROOT / 'history-search.sqlite'
# The index layout; a scan rebuilds an index of any other version from the transcripts.
VERSION = 2
TIMESTAMP = re.compile(rb'"timestamp":\s*"([^"]+)"')
# from: values and the role each one searches.
ROLES = {'user': 'user', 'agent': 'assistant'}
AGES = {'h': 3600, 'd': 86400, 'w': 7 * 86400}
# Context and notifications the clients encode as user messages.
CONTEXT = re.compile(r'^\s*<(environment_context|user_instructions|external_[\w-]+|ide_opened_file|ide_selection|'
                     r'codex_internal_context|turn_aborted|recommended_plugins|subagent_notification|agent-notification|'
                     r'agent-message|task-notification|system-reminder|command-name|command-message|local-command-[\w-]+)(?:\s|>)', re.I)
IDE_HEADERS = ('# Context from my IDE setup:', '# Files mentioned by the user:', '# Selected text:')


def dialogue(line, provider):
    # Compact JSONL is the providers' normal format. Skip large tool calls/results and reasoning records cheaply.
    if provider == 'codex':
        header = line[:220]
        if b'"type":"event_msg","payload":' in header or re.search(
                rb'"type":"response_item","payload":\{"type":"(?!message")[^"]+"', header): return None
    if provider == 'claude' and line.startswith(b'{"type":"api-request-blob"'):
        return None
    entry = json.loads(line)
    if provider == 'codex':
        message = entry.get('payload') or {}
        if entry.get('type') != 'response_item' or message.get('type') != 'message': return None
        if message.get('recipient') not in (None, 'all') or message.get('channel') == 'analysis': return None
    else:
        if entry.get('type') not in ('user', 'assistant') or any(entry.get(k) for k in
                ('isMeta', 'isSidechain', 'isCompactSummary', 'toolUseResult')): return None
        if (entry.get('origin') or {}).get('kind') not in (None, 'human'): return None
        message = entry.get('message') or {}
    role = message.get('role')
    if role not in ('user', 'assistant'): return None
    content = message.get('content') or []
    if isinstance(content, str):
        parts = [content]
    else:
        if role == 'user' and any(p.get('type') == 'tool_result' for p in content): return None
        parts = [p['text'] for p in content if p.get('type') in ('text', 'input_text', 'output_text')
                 and isinstance(p.get('text'), str)]
    if role == 'user':
        direct = []
        for part in parts:
            if part.lstrip().startswith(('# AGENTS.md instructions', '<permissions instructions>')): continue
            if part.startswith(IDE_HEADERS):
                part = part.partition('## My request for Codex:')[2]
            while wrapper := CONTEXT.match(part):
                part = part.partition(f'</{wrapper[1]}>')[2].lstrip()
            if part.startswith('<send_user_message_question_reply>'):
                try:
                    replies = json.loads(part.partition('>')[2].partition('</send_user_message_question_reply>')[0])
                    direct.extend(r['answer'] for r in replies if isinstance(r.get('answer'), str))
                except (ValueError, TypeError, AttributeError): pass
            else: direct.append(part)
        parts = direct
    text = '\n'.join(parts).strip()
    return (role, text) if text else None


def stamp(line):
    """When a transcript line was written, from its timestamp field, or None."""
    match = TIMESTAMP.search(line)
    return epoch(match[1].decode()) if match else None


def initialize(db):
    """Create the index tables, first dropping those of an older layout so that the scan refills them."""
    if db.execute('PRAGMA user_version').fetchone()[0] not in (0, VERSION):
        db.execute('DROP TABLE IF EXISTS messages')
        db.execute('DROP TABLE IF EXISTS sources')
    db.execute('CREATE TABLE IF NOT EXISTS sources (key TEXT PRIMARY KEY, path TEXT, inode INTEGER, offset INTEGER, folder TEXT, title TEXT)')
    if 'earlier' not in {row[1] for row in db.execute('PRAGMA table_info(sources)')}:
        db.execute("ALTER TABLE sources ADD COLUMN earlier TEXT DEFAULT '[]'")
    db.execute('CREATE VIRTUAL TABLE IF NOT EXISTS messages USING fts5(key UNINDEXED, role UNINDEXED, at UNINDEXED, body)')


def moment(value, now=None):
    """The time an after: or before: value names: the start of a YYYY-MM-DD day (local time), or an age (7d, 12h, 2w)
    before now."""
    if re.fullmatch(r'\d{4}-\d{2}-\d{2}', value or ''):
        try: return datetime.strptime(value, '%Y-%m-%d').timestamp()
        except ValueError: pass
    elif age := re.fullmatch(r'(\d+)([hdw])', value or ''):
        return (now or time.time()) - int(age[1]) * AGES[age[2]]
    raise ValueError(f'after: and before: take a date like 2026-11-20 or an age like 7d, not {value!r}')


def message_filters(role=None, after=None, before=None):
    """SQL conditions on matching messages, and their parameters: who wrote them, and from when."""
    if role is not None and role not in ROLES: raise ValueError(f'from: takes user or agent, not {role!r}')
    conditions = [(' AND role=?', ROLES[role]) if role else None, (' AND at>=?', moment(after)) if after else None,
                  (' AND at<?', moment(before)) if before else None]
    conditions = [c for c in conditions if c]
    return ''.join(c[0] for c in conditions), tuple(c[1] for c in conditions)


def excerpt_parts(snippet, marker):
    """Alternate plain text and FTS-matched words, keeping the first hit in view."""
    parts = ' '.join(snippet.split()).split(marker)
    if len(parts[0]) > 38:
        parts[0] = '…' + parts[0][-37:]
    remaining = 160
    visible = []
    for index, part in enumerate(parts):
        visible.append(part[:remaining])
        remaining -= len(part)
        if remaining < 0 or (remaining == 0 and any(parts[index + 1:])):
            if index % 2: visible.append('…')
            else: visible[-1] += '…'
            break
    return visible


def matching(db, key, match, message, filters):
    """The rowid of a conversation's `message`th matching message, newest first, and how many match."""
    ids = [row[0] for row in db.execute(f'SELECT rowid FROM messages WHERE messages MATCH ? AND key=?{filters[0]} '
                                        'ORDER BY rowid DESC', (match, key, *filters[1]))]
    if not 1 <= message <= len(ids):
        raise ValueError('Matching message no longer available. Run the search again.')
    return ids[message - 1], len(ids)


def match_context(db, key, match, message, hit, filters=('', ())):
    """Fetch one occurrence in one matching message, newest message first."""
    rowid, count = matching(db, key, match, message, filters)
    marker, omitted = uuid4().hex, uuid4().hex
    role, marked, snippet = db.execute("""SELECT role, highlight(messages, 3, ?, ?), snippet(messages, 3, ?, ?, ?, 18)
                                          FROM messages WHERE rowid=? AND messages MATCH ?""",
                                       (marker, marker, marker, marker, omitted, rowid, match)).fetchone()
    parts = marked.split(marker)
    hits = len(parts) // 2
    if hit is None:
        # Start on the first bold word in the compact FTS excerpt, which can be midway through a message.
        start = marked.index(snippet.removeprefix(omitted).removesuffix(omitted))
        hit = 1 + marked.count(marker, 0, start) // 2
    elif hit == -1:
        hit = hits
    if not 1 <= hit <= hits:
        raise ValueError('Occurrence outside this message.')
    at = 2 * hit - 1
    left, word, right = ''.join(parts[:at]), parts[at], ''.join(parts[at + 1:])
    def neighbor(previous):
        # Look in the same conversation even when transcripts were indexed in interleaved batches.
        direction, order, start = ('<', 'DESC', -161) if previous else ('>', 'ASC', 1)
        row = db.execute(f'SELECT role, substr(body, ?, 161) FROM messages WHERE key=? AND rowid {direction} ? '
                         f'ORDER BY rowid {order} LIMIT 1', (start, key, rowid)).fetchone()
        if not row: return None
        text = row[1]
        if len(text) == 161: text = '…' + text[1:] if previous else text[:-1] + '…'
        return {'role': row[0], 'text': text.strip()}
    return {'role': role, 'message': message, 'messages': count, 'hit': hit, 'hits': hits,
            'parts': [left if len(left) <= 280 else '…' + left[-280:],
                      word if len(word) <= 360 else word[:360] + '…',
                      right if len(right) <= 280 else right[:280] + '…'],
            'before': neighbor(True) if len(left) <= 280 else None,
            'after': neighbor(False) if len(right) <= 280 else None}


def search(query, repo=None, path=INDEX, *, conversation=None, message=1, hit=None, role=None, provider=None,
           after=None, before=None):
    """Match all literal keyword prefixes in one message and return one excerpt per conversation. role (user or agent),
    after and before (see moment) narrow the messages; repo and provider narrow the conversations."""
    words = re.findall(r'[^\W_]+', query, re.UNICODE)
    if not conversation and (message != 1 or hit is not None):
        raise ValueError('Select a conversation with --conversation to navigate hits.')
    filters = message_filters(role, after, before)
    if conversation and not words: raise ValueError('Enter a search term to see matching context.')
    if not words: return {'ok': True, 'results': []}
    match = ' AND '.join(f'"{word}"*' for word in words)
    with open_index(path) as db:
        sources = scoped_sources(db, repo, provider)
        if conversation:
            if conversation not in sources: raise ValueError('Conversation outside the current search.')
            return {'ok': True, 'context': match_context(db, conversation, match, message, hit, filters)}
        if not sources: return {'ok': True, 'results': []}
        # Pick the newest matching message per thread. Unary + keeps SQLite from expanding a common FTS
        # prefix again for each rowid; it runs MATCH once and tests membership before extracting excerpts.
        scoped = bool(repo or provider)
        scope = 'AND key IN (SELECT value FROM json_each(?))' if scoped else ''
        marker = uuid4().hex
        rows = db.execute(f"""SELECT key, role, at, snippet(messages, 3, ?, ?, '…', 18) FROM messages
                           WHERE messages MATCH ? AND +rowid IN
                             (SELECT max(rowid) FROM messages WHERE messages MATCH ?{filters[0]} {scope} GROUP BY key)""",
                          (marker, marker, match, match, *filters[1], *([json.dumps(list(sources))] if scoped else [])))
        results = []
        for key, author, at, snippet in rows:
            if key in sources:
                parts = excerpt_parts(snippet, marker)
                results.append({'key': key, 'title': sources[key][1], 'folder': sources[key][0], 'role': author, 'at': at,
                                'excerpt': ''.join(parts), 'parts': parts})
    return {'ok': True, 'results': results}


def open_index(path=INDEX):
    """The message index, read only, in one read transaction; fails while it is missing or of another version."""
    if not path.exists(): raise ValueError('Message index not built yet. Refresh History with ⟳.')
    db = sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)
    db.execute('BEGIN')
    if db.execute('PRAGMA user_version').fetchone()[0] != VERSION:
        db.close()
        raise ValueError('Message index is being built. Try again after the History scan.')
    return closing(db)


def scoped_sources(db, repo=None, provider=None):
    """Indexed conversations, as key: (folder, title), in a folder under or named `repo` and from `provider`."""
    scope_path = Path(repo.casefold()) if repo else None
    sources = {}
    for key, folder, title in db.execute('SELECT key,folder,title FROM sources WHERE folder IS NOT NULL'):
        path_parts = Path(folder.casefold())
        if ((scope_path is None or path_parts.is_relative_to(scope_path) or str(scope_path) in path_parts.parts)
                and (not provider or key.split(':', 1)[0] == provider.casefold())):
            sources[key] = (folder, title)
    return sources


def located(key, query, message=1, hit=None, path=INDEX, *, role=None, after=None, before=None):
    """Where a matching message sits in its conversation: its position among the conversation's indexed messages
    (1-based), its text, and the character offset of occurrence `hit` (default: the first) in that text."""
    words = re.findall(r'[^\W_]+', query, re.UNICODE)
    if not words: raise ValueError('Enter a search term to find its message.')
    match = ' AND '.join(f'"{word}"*' for word in words)
    filters = message_filters(role, after, before)
    with open_index(path) as db:
        rowid, _ = matching(db, key, match, message, filters)
        marker = uuid4().hex
        body, marked = db.execute('SELECT body, highlight(messages, 3, ?, ?) FROM messages WHERE rowid=? AND messages MATCH ?',
                                  (marker, marker, rowid, match)).fetchone()
        position = db.execute('SELECT count(*) FROM messages WHERE key=? AND rowid<=?', (key, rowid)).fetchone()[0]
    parts = marked.split(marker)
    hits = len(parts) // 2
    hit = hits if hit == -1 else hit or 1
    if not 1 <= hit <= hits: raise ValueError('Occurrence outside this message.')
    return position, body, len(''.join(parts[:2 * hit - 1]))
