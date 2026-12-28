"""What local agent use would cost at API prices, from the token counts Claude Code and Codex already record.

Claude Code writes each reply's usage (uncached input, cache writes by lifetime, cache reads, output, speed) into
its transcripts; Codex writes a token_count event after each model response, with the thread's running total and
the last response's share. Each file is read once and afterwards only from where the previous pass stopped. The
prices are a dated table in data/prices.json, which ~/.config/agent-bar/prices.json can extend or override; a
model missing from both is counted as unpriced tokens rather than guessed. Subscription plans are not billed this
way, so for them the figures say what the same use would cost through the API."""
import hashlib
import json
import re
import sqlite3
import time
from contextlib import closing
from datetime import datetime
from pathlib import Path

from .providers import CODEX_ROLLOUT
from .state import ROOT, atomic_json
from .usage import KEEP, epoch

BUNDLED = Path(__file__).parent / 'data/prices.json'
OVERRIDE = Path.home() / '.config/agent-bar/prices.json'
STATE = 'costs.json'
DATED = re.compile(r'-\d{8}$')


def load_prices(override=None):
    """The bundled table with the user's additions and replacements."""
    table = json.loads(BUNDLED.read_text())
    path = OVERRIDE if override is None else Path(override)
    try: extra = json.loads(path.read_text())
    except FileNotFoundError: extra = {}
    except (OSError, ValueError) as error: raise ValueError(f'{path} is unreadable: {error}') from None
    table['models'] = {**table['models'], **(extra.get('models') or {})}
    if 'web_search' in extra: table['web_search'] = extra['web_search']
    return table


def model_rates(prices, model):
    """A model's rates, accepting dated IDs (claude-sonnet-4-5-20250929); None when unpriced."""
    models = prices['models']
    return models.get(model) or models.get(DATED.sub('', model or ''))


def claude_cost(rates, usage, web_search=0.0):
    """Dollars for one Claude reply's usage block."""
    written = usage.get('cache_creation') or {}
    long_lived = written.get('ephemeral_1h_input_tokens') or 0
    short_lived = written.get('ephemeral_5m_input_tokens')
    if short_lived is None: short_lived = max(0, (usage.get('cache_creation_input_tokens') or 0) - long_lived)
    tokens = {'input': usage.get('input_tokens') or 0, 'cache_write_5m': short_lived, 'cache_write_1h': long_lived,
              'cache_read': usage.get('cache_read_input_tokens') or 0, 'output': usage.get('output_tokens') or 0}
    long_context = rates.get('long_context')
    if long_context and tokens['input'] + short_lived + long_lived + tokens['cache_read'] > long_context['above']:
        rates = {**rates, **long_context}
    factor = 1.0
    if usage.get('speed') == 'fast': factor *= rates.get('fast', 1)
    if usage.get('inference_geo') == 'us': factor *= rates.get('geo_us', 1)
    dollars = sum(tokens[kind] * rates[kind] for kind in tokens) / 1e6 * factor
    searches = (usage.get('server_tool_use') or {}).get('web_search_requests') or 0
    return dollars + searches * web_search, sum(tokens.values())


def codex_cost(rates, usage):
    """Dollars for one Codex response's usage; its input count includes cached and cache-written tokens."""
    cached = usage.get('cached_input_tokens') or 0
    written = usage.get('cache_write_input_tokens') or 0
    fresh = max(0, (usage.get('input_tokens') or 0) - cached - written)
    output = usage.get('output_tokens') or 0
    dollars = (fresh * rates['input'] + cached * rates['cache_read'] + written * rates.get('cache_write', rates['input'])
               + output * rates['output']) / 1e6
    return dollars, fresh + cached + written + output


def load(root=ROOT):
    try: data = json.loads((Path(root) / STATE).read_text())
    except (OSError, ValueError): data = {}
    return {'days': data.get('days') or {}, 'chats': data.get('chats') or {},
            'unpriced': data.get('unpriced') or {}, 'checked': data.get('checked')}


class Tally:
    """Adds costs into per-day, per-provider, per-model buckets and per-chat totals."""

    def __init__(self, data, now):
        self.data, self.since = data, now - KEEP

    def add(self, provider, chat, model, at, dollars, tokens):
        key = f'{provider}:{chat}' if chat else None
        if key:
            total = self.data['chats'].setdefault(key, {'cost': 0.0, 'tokens': 0, 'last': 0})
            total['cost'] += dollars
            total['tokens'] += tokens
            total['last'] = max(total['last'], at)
        if at < self.since: return
        day = datetime.fromtimestamp(at).strftime('%Y-%m-%d')
        bucket = self.data['days'].setdefault(day, {}).setdefault(provider, {}).setdefault(model, [0.0, 0])
        bucket[0] += dollars
        bucket[1] += tokens

    def unpriced(self, provider, model, tokens):
        name = f'{provider}:{model}'
        self.data['unpriced'][name] = self.data['unpriced'].get(name, 0) + tokens


def read_new(path, state):
    """Read complete lines after the last saved offset, one at a time."""
    with path.open('rb') as stream:
        stream.seek(state['offset'])
        for line in stream:
            if not line.endswith(b'\n'): return
            state['offset'] += len(line)
            yield line


def claude_lines(lines, prices):
    for line in lines:
        if b'"usage"' not in line or b'"assistant"' not in line: continue
        try: entry = json.loads(line)
        except ValueError: continue
        message = entry.get('message') if isinstance(entry, dict) else None
        if not isinstance(message, dict): continue
        usage, model = message.get('usage'), message.get('model')
        if not isinstance(usage, dict) or not usage or not isinstance(model, str) or not model or model.startswith('<'): continue
        # A reply with several content blocks or a fork can repeat the exact same usage.
        mark = f'claude:{message.get("id")}:{entry.get("requestId")}' if message.get('id') or entry.get('requestId') else None
        at = epoch(entry.get('timestamp')) or 0
        rates = model_rates(prices, model)
        if rates:
            dollars, tokens = claude_cost(rates, usage, prices.get('web_search', 0))
        else:
            dollars = None
            tokens = sum(usage.get(k) or 0 for k in
                         ['input_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens', 'output_tokens'])
        yield mark, 'claude', entry.get('sessionId'), model, at, dollars, tokens


def codex_lines(lines, state, thread, prices):
    for line in lines:
        if b'"turn_context"' in line[:120]:
            try: state['model'] = json.loads(line)['payload'].get('model')
            except (ValueError, KeyError, TypeError, AttributeError): pass
            continue
        if b'"token_count"' not in line: continue
        try: entry = json.loads(line)
        except ValueError: continue
        payload = entry.get('payload') if isinstance(entry, dict) else None
        info = payload.get('info') if isinstance(payload, dict) else None
        if not isinstance(info, dict): continue
        total = (info.get('total_token_usage') or {}).get('total_tokens')
        last = info.get('last_token_usage') or {}
        # A repeated cumulative reading is one response, even across continuation files.
        if total is None or total == state.get('total'): continue
        state['total'] = total
        model = state.get('model') or 'unknown'
        rates = model_rates(prices, model)
        if rates: dollars, tokens = codex_cost(rates, last)
        else: dollars, tokens = None, last.get('total_tokens') or 0
        yield f'codex:{thread}:{total}', 'codex', thread, model, epoch(entry.get('timestamp')) or 0, dollars, tokens


class Costs:
    """Keep each source's usage and offset together. Only derived totals go to the CLI and panel."""

    def __init__(self):
        self.current = None

    def refresh(self, home=None, root=ROOT, now=None, override=None):
        home, root, now = Path(home or Path.home()), Path(root), now or time.time()
        prices = load_prices(override)
        fingerprint = hashlib.sha256(json.dumps(prices, sort_keys=True).encode()).hexdigest()[:16]
        cutoff = datetime.fromtimestamp(now - KEEP).date()
        database = root / 'cost-events.sqlite'
        cache = database, cutoff, fingerprint
        with closing(sqlite3.connect(database)) as db, db:
            db.execute('CREATE TABLE IF NOT EXISTS files (id INTEGER PRIMARY KEY, path TEXT UNIQUE, state TEXT)')
            db.execute('''CREATE TABLE IF NOT EXISTS events (
                file INTEGER, mark TEXT, provider TEXT, chat TEXT, model TEXT, at REAL, dollars REAL,
                tokens INTEGER, UNIQUE(file, mark))''')
            db.execute('CREATE INDEX IF NOT EXISTS identity ON events(mark)')
            files = {path: (number, json.loads(state)) for number, path, state in db.execute('SELECT id,path,state FROM files')}
            sources: list[tuple[Path, str | None]] = [(p, None) for p in (home / '.claude/projects').glob('**/*.jsonl')]
            sources.extend((p, match[1]) for p in (home / '.codex/sessions').glob('*/*/*/rollout-*.jsonl')
                           if (match := CODEX_ROLLOUT.fullmatch(p.name)))
            for path, thread in sorted(sources):
                try: stat = path.stat()
                except FileNotFoundError: continue
                if stat.st_mtime < now - KEEP: continue
                number, state = files.pop(str(path), (None, {}))
                if number is None:
                    number = db.execute('INSERT INTO files(path) VALUES (?)', (str(path),)).lastrowid
                if (state.get('prices') != fingerprint or state.get('inode') != stat.st_ino
                        or stat.st_size < state['size'] or
                        (stat.st_size == state['size'] and stat.st_mtime_ns != state['mtime'])):
                    db.execute('DELETE FROM events WHERE file=?', (number,))
                    state = dict(prices=fingerprint, inode=stat.st_ino, offset=0)
                elif stat.st_size == state['size']: continue
                state.update(size=stat.st_size, mtime=stat.st_mtime_ns)
                lines = read_new(path, state)
                records = codex_lines(lines, state, thread, prices) if thread else claude_lines(lines, prices)
                db.executemany('INSERT OR IGNORE INTO events VALUES (?,?,?,?,?,?,?,?)',
                               ((number, *record) for record in records))
                db.execute('UPDATE files SET state=? WHERE id=?', (json.dumps(state), number))
            for number, _ in files.values():
                db.execute('DELETE FROM events WHERE file=?', (number,))
                db.execute('DELETE FROM files WHERE id=?', (number,))

            if not db.total_changes and self.current == cache and (root / STATE).exists():
                return summary(load(root), now)
            self.current = None
            data = {'days': {}, 'chats': {}, 'unpriced': {}, 'checked': prices['checked']}
            tally = Tally(data, now)
            # If a file disappears, another copy of the same reply still contributes exactly once.
            for provider, chat, model, at, dollars, tokens in db.execute(
                    'SELECT provider,chat,model,at,dollars,tokens FROM events'
                    ' WHERE mark IS NULL OR rowid IN (SELECT min(rowid) FROM events WHERE mark IS NOT NULL GROUP BY mark)'):
                if dollars is None: tally.unpriced(provider, model, tokens)
                else: tally.add(provider, chat, model, at, dollars, tokens)
            data['chats'] = {key: value for key, value in data['chats'].items() if value['last'] >= now - KEEP}
        atomic_json(root / STATE, data)
        self.current = cache
        return summary(data, now)


def summary(data, now=None):
    """Cost per local day and provider for the days on record, the last 7 days by model, unpriced tokens, and each
    recent chat's total."""
    now = now or time.time()
    today = datetime.fromtimestamp(now).strftime('%Y-%m-%d')
    week = datetime.fromtimestamp(now - 6 * 86400).strftime('%Y-%m-%d')
    days, models = [], {}
    for day in sorted(data['days']):
        providers = data['days'][day]
        days.append({'day': day, **{provider: round(sum(v[0] for v in by_model.values()), 4)
                                    for provider, by_model in providers.items()}})
        if day >= week:
            for provider, by_model in providers.items():
                for model, (dollars, tokens) in by_model.items():
                    entry = models.setdefault(model, {'provider': provider, 'cost': 0.0, 'tokens': 0})
                    entry['cost'] += dollars
                    entry['tokens'] += tokens
    total = lambda rows: round(sum(v for row in rows for k, v in row.items() if k != 'day'), 2)
    return {'checked': data['checked'], 'today': total([d for d in days if d['day'] == today]),
            'week': total([d for d in days if d['day'] >= week]), 'days': days,
            'models': sorted(({'model': model, **entry, 'cost': round(entry['cost'], 2)} for model, entry in models.items()),
                             key=lambda entry: -entry['cost']),
            'unpriced': data['unpriced'],
            'chats': {key: round(value['cost'], 4) for key, value in data['chats'].items()}}


def report(root=ROOT, now=None):
    """The summary of what the service last counted, for `agent-bar cost`."""
    data = load(root)
    if not data['checked']: raise ValueError('No costs counted yet; the service counts them once a minute')
    return {'ok': True, 'cost': summary(data, now)}
