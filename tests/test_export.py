import contextlib
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

from agent_bar import export


def claude(role, text, at):
    content = text if role == 'user' else [{'type': 'text', 'text': text}]
    return json.dumps({'type': role, 'timestamp': at, 'cwd': '/work/demo', 'message': {'role': role, 'content': content}}) + '\n'


class ExportTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.home = Path(self.dir.name)
        path = self.home / '.claude/projects/p/abc.jsonl'
        path.parent.mkdir(parents=True)
        tool = json.dumps({'type': 'user', 'timestamp': '2026-11-20T10:00:02Z', 'message': {'role': 'user',
                           'content': [{'type': 'tool_result', 'content': 'secret tool output'}]}}) + '\n'
        path.write_text(claude('user', 'Plot the <fits> v1.2', '2026-11-20T10:00:00Z') + tool
                        + claude('assistant', 'Done: see fig.png', '2026-11-20T10:00:05Z'))

    def tearDown(self):
        self.dir.cleanup()

    def test_markdown_and_html_hold_the_dialogue_only_and_never_overwrite(self):
        first = export.export('claude:abc', 'markdown', str(self.home / 'out'), home=self.home, root=self.home)
        text = Path(first['path']).read_text()
        self.assertEqual(first['messages'], 2)
        self.assertIn('## You · 2026-11-20', text)
        self.assertIn('Done: see fig.png', text)
        self.assertNotIn('secret tool output', text)
        self.assertIn('in `/work/demo`', text)
        # A title with a dot keeps all of it in the name.
        self.assertTrue(Path(first['path']).name.startswith('Plot-the-fits-v1.2-'))
        second = export.export('claude:abc', 'markdown', str(self.home / 'out'), home=self.home, root=self.home)
        self.assertNotEqual(first['path'], second['path'])
        page = Path(export.export('claude:abc', 'html', str(self.home / 'out'), home=self.home, root=self.home)['path']).read_text()
        self.assertIn('Plot the &lt;fits&gt; v1.2', page)

    def test_export_refuses_patterns_and_concurrent_overwrites(self):
        from unittest.mock import patch
        for key in ('claude:*', 'claude:../abc', 'codex:', 'codex:??'):
            with self.assertRaisesRegex(ValueError, 'identifier'): export.read(key, self.home)
        target = self.home / 'out.md'
        def concurrent_writer(*args):
            target.write_text('other export')
            return 'our export'
        with patch.object(export, 'markdown', concurrent_writer), self.assertRaisesRegex(ValueError, 'already exists'):
            export.export('claude:abc', output=target, home=self.home, root=self.home)
        self.assertEqual(target.read_text(), 'other export')

    def test_a_transcript_opens_at_the_matching_occurrence(self):
        from unittest.mock import patch
        from agent_bar import history_search
        with contextlib.closing(sqlite3.connect(self.home / 'history-search.sqlite')) as db, db:
            history_search.initialize(db)
            db.execute(f'PRAGMA user_version={history_search.VERSION}')
            db.execute("INSERT INTO sources(key,folder,title) VALUES ('claude:abc','/work/demo','Demo')")
            db.executemany("INSERT INTO messages(key,role,body) VALUES ('claude:abc',?,?)",
                           [('user', 'Plot the <fits> v1.2'), ('assistant', 'Done: see fig.png')])
        with patch.object(export.shutil, 'which', lambda name: '/bin/code' if name == 'code' else None), \
                patch.object(export.subprocess, 'Popen') as popen:
            result = export.transcript('claude:abc', 'fig', home=self.home, root=self.home)
            lines = Path(result['path']).read_text().splitlines()
            self.assertEqual(lines[result['line'] - 1][result['column'] - 1:], 'fig.png')
            self.assertEqual(popen.call_args[0][0], ['/bin/code', '--goto', f"{result['path']}:{result['line']}:{result['column']}"])
            top = export.transcript('claude:abc', home=self.home, root=self.home)
            self.assertEqual((top['line'], top['column'], top['path']), (1, 1, result['path']))
            with self.assertRaisesRegex(ValueError, 'no longer available'):
                export.transcript('claude:abc', 'fig', 2, home=self.home, root=self.home)

    def test_unknown_conversations_and_providers_fail_clearly(self):
        with self.assertRaisesRegex(ValueError, 'No saved transcript'):
            export.export('claude:missing', home=self.home, root=self.home)
        with self.assertRaisesRegex(ValueError, 'Only Claude Code and Codex'):
            export.export('copilot:x', home=self.home, root=self.home)


if __name__ == '__main__':
    unittest.main()
