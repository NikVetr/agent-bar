import contextlib
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from agent_bar import history_search, inventory


class HistorySearchTests(unittest.TestCase):
    def test_only_direct_dialogue_is_searchable(self):
        def extract(provider, entry):
            return history_search.dialogue(json.dumps(entry).encode(), provider)
        def codex(role, parts, **fields):
            return extract('codex', {'type': 'response_item', 'payload': {
                'type': 'message', 'role': role, 'content': parts, **fields}})
        def text(value):
            return {'type': 'input_text', 'text': value}
        self.assertEqual(codex('user', [text('<environment_context>hidden'), text('search this')]), ('user', 'search this'))
        self.assertEqual(codex('user', [text('<div>valid code example')]), ('user', '<div>valid code example'))
        self.assertIsNone(codex('developer', [text('hidden instructions')]))
        self.assertIsNone(codex('assistant', [text('hidden reasoning')], channel='analysis'))
        self.assertIsNone(codex('assistant', [text('hidden command')], recipient='functions.exec'))
        self.assertIsNone(codex('user', [text('# AGENTS.md instructions for /test')]))
        self.assertEqual(codex('user', [text('# Context from my IDE setup:\nsecret IDE text\n## My request for Codex:\nfind me')]),
                         ('user', 'find me'))
        self.assertEqual(codex('user', [text('<ide_selection>editor text</ide_selection>\nactual request')]),
                         ('user', 'actual request'))
        for top in ('user', 'assistant'):
            blocks = [{'type': 'text', 'text': 'visible'}, {'type': 'thinking', 'thinking': 'hidden'}]
            entry = {'type': top, 'message': {'role': top, 'content': blocks}}
            self.assertEqual(extract('claude', entry), (top, 'visible'))
            for extra in [{'isSidechain': True}, {'isMeta': True}, {'isCompactSummary': True}, {'type': 'api-request-blob'}]:
                self.assertIsNone(extract('claude', {**entry, **extra}))
        self.assertIsNone(extract('claude', {'type': 'user', 'message': {'role': 'user', 'content': [
            {'type': 'tool_result', 'content': 'result'}, {'type': 'text', 'text': 'injected'}]}}))

    def test_incremental_index_scope_excerpt_and_deletions(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            index, output = home/'index.sqlite', home/'inventory.json'
            sid = '11111111-2222-3333-4444-555555555555'
            path = home/'.claude/projects/p'/f'{sid}.jsonl'
            path.parent.mkdir(parents=True)
            other = path.with_name('22222222-2222-3333-4444-555555555555.jsonl')
            def msg(role, body, repo='my repo'):
                return json.dumps({'type': role, 'message': {'role': role, 'content': body}, 'cwd': f'/repos/{repo}',
                                   'timestamp': '2026-11-01T12:01:00Z'}, separators=(',', ':')) + '\n'
            path.write_text(msg('user', 'A keyword about maple trees') + msg('assistant', 'Maple foliage'))
            other.write_text(msg('user', 'maple elsewhere', 'other'))
            def hits(q, scope=None): return history_search.search(q, scope, index)['results']
            with patch.object(inventory, 'OUTPUT', output), patch.object(history_search, 'INDEX', index), patch('pathlib.Path.home', return_value=home):
                inventory.refresh()
                self.assertEqual(len(hits('maple')), 2)
                match, = hits('mapl', 'MY REPO')
                self.assertEqual((match['role'], match['excerpt']), ('assistant', 'Maple foliage'))
                self.assertEqual(hits('absent maple'), [])
                self.assertEqual(hits('" OR *'), [])
                self.assertEqual(hits('maple', '/repos/my repo'), [match])
                self.assertEqual(len(hits('maple', '/repos')), 2)
                self.assertEqual(hits('maple', '/rep'), [])
                appended = msg('user', 'walnut trees')
                with path.open('a') as out: out.write(appended[:-2])
                inventory.refresh()
                self.assertEqual(hits('walnut'), [])
                with path.open('a') as out: out.write(appended[-2:])
                inventory.refresh()
                self.assertEqual(hits('walnut')[0]['role'], 'user')
                inventory.refresh()
                with contextlib.closing(sqlite3.connect(index)) as db, db: self.assertEqual(db.execute('select count(*) from messages').fetchone()[0], 4)
                path.write_text(msg('user', 'new content'))
                other.unlink()
                inventory.refresh()
                self.assertEqual(hits('maple'), [])
                self.assertEqual(len(hits('content')), 1)

    def test_continued_rollouts_have_one_live_thread_and_one_ordered_search_result(self):
        from agent_bar import export, providers
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            sid = '11111111-2222-3333-4444-555555555555'
            other = '11111111-0000-3333-4444-555555555555'
            key = f'codex:{sid}'
            first = home / '.codex/sessions' / f'rollout-2026-11-01T10-00-00-{sid}.jsonl'
            first.parent.mkdir(parents=True)
            second = first.with_name(f'{first.stem}_{other}.jsonl')
            def part(word, at, event):
                message = dict(type='response_item', payload=dict(type='message', role='user', content=[dict(type='input_text', text=word)]))
                return json.dumps(message) + '\n' + json.dumps(dict(type='event_msg', timestamp=at, payload=dict(type=event))) + '\n'
            first.write_text(part('apricot', 101, 'task_started'))
            second.write_text(part('blueberry', 102, 'task_complete'))
            first.with_name(first.name.replace(sid, other)).write_text(part('unrelated', 103, 'task_complete'))
            reader = providers.Providers(home)
            self.assertEqual(reader.events(dict(key=key, provider='codex', path=first)), [('start', 101, None)])
            self.assertEqual(reader.events(dict(key=key, provider='codex', path=second)), [('complete', 102, None)])
            self.assertEqual([text for _, text, _ in export.read(key, home)[0]], ['apricot', 'blueberry'])
            with self.assertRaisesRegex(ValueError, 'Ambiguous'): export.read(key[:14], home)
            with contextlib.closing(sqlite3.connect(home / '.codex/state_5.sqlite')) as db, db:
                db.execute('CREATE TABLE threads (id, title, name, cwd, created_at, updated_at, rollout_path, archived, source)')
                db.execute("INSERT INTO threads VALUES (?, 'Fruit', NULL, ?, 1, 2, ?, 0, 'vscode')", (sid, tmp, str(second)))
            index = home / 'index.sqlite'
            with patch.object(inventory, 'OUTPUT', home / 'out.json'), patch.object(history_search, 'INDEX', index), patch.object(Path, 'home', return_value=home):
                for _ in range(2): inventory.refresh()
                self.assertEqual(history_search.located(key, 'blueberry', 1, None, index)[0], 2)
                first.write_bytes(b'[]\n\xff\n' + part('peach', 101, 'task_started').encode())
                self.assertEqual(inventory.refresh()['invalid_lines'], 2)
                self.assertFalse(history_search.search('apricot', path=index)['results'])
                self.assertEqual(history_search.search('peach', path=index)['results'][0]['key'], key)
                self.assertEqual(history_search.located(key, 'blueberry', 1, None, index)[0], 2)

    def test_existing_codex_inventory_is_backfilled_and_archived_threads_leave_search(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            index, output, rollout = home/'index.sqlite', home/'inventory.json', home/'rollout.jsonl'
            def message(role, text):
                return json.dumps({'type': 'response_item', 'payload': {'type': 'message', 'role': role,
                    'content': [{'type': 'output_text' if role == 'assistant' else 'input_text', 'text': text}]}},
                    separators=(',', ':')) + '\n'
            rollout.write_text(message('user', 'A question') + message('assistant', 'An apricot answer'))
            database = home/'.codex/state_5.sqlite'
            database.parent.mkdir()
            with contextlib.closing(sqlite3.connect(database)) as db, db:
                db.execute('CREATE TABLE threads (id, title, name, cwd, created_at, updated_at, rollout_path, archived, source)')
                db.execute("INSERT INTO threads VALUES ('a','Fruit',null,?,1,2,?,0,'vscode')", (str(home), str(rollout)))
            output.write_text(json.dumps(inventory.build(home)))
            with patch.object(inventory, 'OUTPUT', output), patch.object(history_search, 'INDEX', index), patch('pathlib.Path.home', return_value=home):
                inventory.refresh()
                self.assertEqual(history_search.search('apricot', path=index)['results'][0]['key'], 'codex:a')
                with contextlib.closing(sqlite3.connect(database)) as db, db: db.execute('UPDATE threads SET archived=1')
                inventory.refresh()
                self.assertEqual(history_search.search('apricot', path=index)['results'], [])

    def test_excerpt_keeps_highlighted_fts_words_visible_after_long_context(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'history.sqlite'
            with contextlib.closing(sqlite3.connect(path)) as db, db:
                history_search.initialize(db)
                db.execute(f'PRAGMA user_version={history_search.VERSION}')
                db.execute("INSERT INTO sources(key,folder,title) VALUES ('a','/repo','Title')")
                body = 'x' * 500 + ' <Démultiplexing> & demux 🐈 ' + 'y' * 250
                db.execute("INSERT INTO messages(key,role,body) VALUES ('a','assistant',?)", (body,))
            hit, = history_search.search('demu', path=path)['results']
            self.assertEqual(hit['parts'][1::2], ['Démultiplexing', 'demux'])
            self.assertEqual(''.join(hit['parts']), hit['excerpt'])
            self.assertIn('<Démultiplexing> & demux 🐈', hit['excerpt'])
            self.assertLessEqual(len(hit['parts'][0]), 38)
            self.assertLessEqual(len(hit['excerpt']), 161)

    def test_context_follows_preview_and_pages_through_occurrences_and_messages(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'history.sqlite'
            with contextlib.closing(sqlite3.connect(path)) as db, db:
                history_search.initialize(db)
                db.execute(f'PRAGMA user_version={history_search.VERSION}')
                db.execute("INSERT INTO sources(key,folder,title) VALUES ('a','/repo','Title')")
                db.executemany('INSERT INTO messages(key,role,body) VALUES (?,?,?)', [
                    ('a', 'user', 'Maple and oak?'), ('a', 'assistant', 'A short reply.'),
                    ('b', 'assistant', 'Another conversation.'),
                    ('a', 'user', 'maple ' + 'filler ' * 110 + 'Dwarf maple & oak.'),
                    ('b', 'user', 'Unrelated follow-up.'), ('a', 'assistant', 'Will check.')])
            def context(message=1, hit=None):
                return history_search.search('mapl oak', 'repo', path, conversation='a', message=message, hit=hit)['context']
            selected = context()
            self.assertEqual((selected['message'], selected['messages'], selected['hit'], selected['hits']), (1, 2, 2, 3))
            self.assertEqual(selected['parts'][1], 'maple')
            self.assertIsNone(selected['before'])
            self.assertEqual(selected['after']['text'], 'Will check.')
            first = context(hit=1)
            self.assertEqual(first['before']['text'], 'A short reply.')
            self.assertNotEqual(first['parts'], selected['parts'])
            self.assertIsNone(first['after'])
            self.assertEqual(context(hit=-1)['parts'][1], 'oak')
            older = context(2, 1)
            self.assertEqual(older['parts'][1], 'Maple')
            self.assertIsNone(older['before'])
            self.assertEqual(older['after']['text'], 'A short reply.')
            for message, hit in [(0, 1), (3, 1), (1, 4), (1, 0)]:
                with self.assertRaises(ValueError):
                    context(message, hit)
            with self.assertRaisesRegex(ValueError, 'outside the current search'):
                history_search.search('mapl', '/other', path, conversation='a')

    def test_filters_narrow_messages_by_author_and_time_and_conversations_by_provider(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'history.sqlite'
            day = history_search.moment('2026-11-20')
            with contextlib.closing(sqlite3.connect(path)) as db, db:
                history_search.initialize(db)
                db.execute(f'PRAGMA user_version={history_search.VERSION}')
                db.executemany("INSERT INTO sources(key,folder,title) VALUES (?,'/repo','Title')", [('claude:a',), ('codex:b',)])
                db.executemany('INSERT INTO messages(key,role,at,body) VALUES (?,?,?,?)', [
                    ('claude:a', 'user', day - 3600, 'old maple question'), ('claude:a', 'assistant', day + 3600, 'new maple reply'),
                    ('codex:b', 'user', day + 7200, 'maple from codex')])
            def found(**filters):
                return sorted((r['key'], r['excerpt']) for r in history_search.search('maple', path=path, **filters)['results'])
            self.assertEqual(found(), [('claude:a', 'new maple reply'), ('codex:b', 'maple from codex')])
            self.assertEqual(found(role='user'), [('claude:a', 'old maple question'), ('codex:b', 'maple from codex')])
            self.assertEqual(found(before='2026-11-20'), [('claude:a', 'old maple question')])
            self.assertEqual(found(after='2026-11-20', role='user'), [('codex:b', 'maple from codex')])
            self.assertEqual(found(provider='Codex'), [('codex:b', 'maple from codex')])
            context = history_search.search('maple', path=path, conversation='claude:a', role='agent')['context']
            self.assertEqual((context['messages'], context['role']), (1, 'assistant'))
            self.assertEqual(history_search.located('claude:a', 'maple', path=path, role='user'), (1, 'old maple question', 4))
            self.assertAlmostEqual(history_search.moment('2d', now=day), day - 2 * 86400)
            for bad in [{'role': 'robot'}, {'after': 'yesterday'}, {'before': '2026-13-01'}]:
                with self.assertRaises(ValueError): found(**bad)

    def test_an_index_of_an_older_layout_is_rebuilt_with_message_times(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            index, output = home/'index.sqlite', home/'inventory.json'
            path = home/'.claude/projects/p/11111111-2222-3333-4444-555555555555.jsonl'
            path.parent.mkdir(parents=True)
            path.write_text(json.dumps({'type': 'user', 'message': {'role': 'user', 'content': 'pear tart'}, 'cwd': '/repos/r',
                                        'timestamp': '2026-11-01T12:00:00Z'}, separators=(',', ':')) + '\n')
            with contextlib.closing(sqlite3.connect(index)) as db, db:
                db.execute('CREATE VIRTUAL TABLE messages USING fts5(key UNINDEXED, role UNINDEXED, body)')
                db.execute('PRAGMA user_version=1')
            with patch.object(inventory, 'OUTPUT', output), patch.object(history_search, 'INDEX', index), patch('pathlib.Path.home', return_value=home):
                inventory.refresh()
            hit, = history_search.search('pear', path=index)['results']
            self.assertEqual(hit['at'], history_search.epoch('2026-11-01T12:00:00Z'))
