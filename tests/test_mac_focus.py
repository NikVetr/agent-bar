import asyncio
import json
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

from agent_bar.service import Tracker


class MacFocusTests(unittest.TestCase):
    def test_distinct_local_workspaces_use_their_paths_even_with_the_same_name(self):
        with tempfile.TemporaryDirectory() as root:
            tracker = Tracker(root)
            uri = 'vscode://agent-bar.agent-bar-bridge/focus?windowId%3D7'
            now = time.time()
            tracker.windows = {name: {'workspace': 'Repo', 'macWorkspace': str(tracker.root / name / 'Repo'),
                                      'focusUri': uri, 'updated': now} for name in ('first', 'second')}
            for value in tracker.windows.values():
                Path(value['macWorkspace']).mkdir(parents=True)
            tracker.rows = [{'key': 'chat', 'window': 'first', 'target': {'kind': 'tab'}}]
            path = tracker.root / 'windows/first.json'
            path.write_text(json.dumps({'focused': True, 'updated': now - 2}))
            def confirm(_):
                path.write_text(json.dumps({'focused': True, 'updated': time.time()}))
            with patch('sys.platform', 'darwin'), patch('asyncio.create_subprocess_exec', new_callable=AsyncMock) as opener, \
                    patch('asyncio.sleep', new_callable=AsyncMock, side_effect=confirm) as wait, \
                    patch.object(tracker, 'navigate', new_callable=AsyncMock) as navigate:
                opener.return_value.wait.return_value = 0
                asyncio.run(tracker.focus_mac('chat', 'first'))
                wait.assert_awaited_once()
                opener.assert_awaited_with('/usr/bin/open', '-b', 'com.microsoft.VSCode', str(tracker.root / 'first/Repo'))
                navigate.assert_awaited_once_with('chat', 'first', require_focus=True)

    def test_only_the_confirmed_window_and_displayed_reviews_are_acknowledged(self):
        with tempfile.TemporaryDirectory() as root:
            tracker = Tracker(root)
            key, window = 'codex:example', 'window-a'
            row = {'provider': 'codex', 'id': 'example', 'key': key, 'window': window,
                   'target': {'kind': 'tab'}, 'project': 'repo', 'roots': [], 'title': 'Same title'}
            tracker.rows = [row, dict(row, window='window-b', key='codex:other', id='other')]
            uri = 'vscode://agent-bar.agent-bar-bridge/focus?windowId%3D7'
            tracker.windows[window] = {'id': window, 'focusUri': uri, 'macWorkspace': root, 'updated': time.time()}
            tracker.windows['window-b'] = {'macWorkspace': root}
            request_id = '4b9239c5-6c86-42ba-8bd2-35b2f3b84343'
            (tracker.root / 'windows' / f'{window}.json').write_text(json.dumps({
                'focused': True, 'focusRequest': request_id, 'updated': time.time()}))
            now = time.time()
            tracker.ledger.data['since'] = now - 10
            tracker.ledger.event(key, 'complete', now - 4)
            tracker.ledger.event(key, 'question', now - 1)
            tracker.ledger.event('codex:other', 'complete', now - 4)
            request = {'op': 'focus', 'window': window, 'key': key, 'cutoff': now - 2}
            with patch('sys.platform', 'darwin'), patch('uuid.uuid4', return_value=request_id), \
                    patch('asyncio.create_subprocess_exec', new_callable=AsyncMock) as opener, \
                    patch.object(tracker, 'bridge', new_callable=AsyncMock) as bridge:
                opener.return_value.wait.return_value = 0
                bridge.return_value = {'ok': True, 'focused': False}
                with self.assertRaisesRegex(ValueError, 'lost focus'): asyncio.run(tracker.dispatch(request))
                self.assertIn('Reply finished', tracker.ledger.unread(key))
                bridge.return_value['focused'] = True
                asyncio.run(tracker.dispatch(request))
                opener.assert_awaited_with('/usr/bin/open', uri + '&request=' + request_id)
                bridge.assert_awaited_with(window, {'type': 'navigate', 'target': row['target'], 'input': False,
                                                     'requireFocus': True})
                self.assertEqual(tracker.ledger.unread(key), ['Input needed'])
                self.assertEqual(tracker.ledger.unread('codex:other'), ['Reply finished'])
                tracker.windows[window]['focusUri'] = 'https://example.org'
                with self.assertRaisesRegex(ValueError, 'live Mac'): asyncio.run(tracker.dispatch(request))
                self.assertEqual(opener.await_count, 2)
