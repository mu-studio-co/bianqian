import unittest
from types import SimpleNamespace
from unittest import mock

import overlay_bridge


def _frame(x=0, y=0, w=730, h=552):
    return SimpleNamespace(
        origin=SimpleNamespace(x=x, y=y),
        size=SimpleNamespace(width=w, height=h),
    )


class _Window:
    def __init__(self, window_id, frame):
        self.window_id = window_id
        self.current_tab = None
        self._frame = frame

    async def async_get_frame(self):
        return self._frame


def _app(session_id="s1", *, floating=False, extra_session=False,
         session_h=552):
    window = _Window("w1", _frame(w=730, h=581))
    tab = SimpleNamespace(tab_id="t1")
    session = SimpleNamespace(
        session_id=session_id,
        frame=_frame(h=session_h),
        grid_size=SimpleNamespace(width=80, height=26),
    )
    root = session
    if floating:
        root = SimpleNamespace(session_id="root")
        tab.sessions = [root]
        tab.all_sessions = [root, session]
    else:
        tab.sessions = [session]
        tab.all_sessions = [session]
    if extra_session:
        other = SimpleNamespace(session_id="s2")
        tab.sessions.append(other)
        tab.all_sessions.append(other)
    tab.current_session = session
    window.current_tab = tab
    session.window = window
    session.tab = tab
    return SimpleNamespace(current_terminal_window=window)


class RuntimeMetricsTests(unittest.IsolatedAsyncioTestCase):
    async def test_plain_session_produces_coherent_snapshot(self):
        before = _app()
        after = _app()
        with mock.patch.object(
                overlay_bridge.iterm2, "async_get_app",
                new=mock.AsyncMock(side_effect=[before, after])):
            result = await overlay_bridge.runtime_metrics(object(), "s1")
        self.assertEqual(result["session_id"], "s1")
        self.assertEqual(result["window_id"], "w1")
        self.assertEqual(result["grid"], {"cols": 80, "rows": 26})
        self.assertFalse(result["split"])

    async def test_focus_switch_rejects_whole_snapshot(self):
        before = _app("s1")
        after = _app("s2")
        with mock.patch.object(
                overlay_bridge.iterm2, "async_get_app",
                new=mock.AsyncMock(side_effect=[before, after])):
            result = await overlay_bridge.runtime_metrics(object(), "s1")
        self.assertIsNone(result)

    async def test_geometry_change_during_await_is_rejected(self):
        before = _app(session_h=552)
        after = _app(session_h=531)
        with mock.patch.object(
                overlay_bridge.iterm2, "async_get_app",
                new=mock.AsyncMock(side_effect=[before, after])):
            result = await overlay_bridge.runtime_metrics(object(), "s1")
        self.assertIsNone(result)

    async def test_floating_session_is_explicitly_non_plain(self):
        before = _app(floating=True)
        after = _app(floating=True)
        with mock.patch.object(
                overlay_bridge.iterm2, "async_get_app",
                new=mock.AsyncMock(side_effect=[before, after])):
            result = await overlay_bridge.runtime_metrics(object(), "s1")
        self.assertTrue(result["split"])

    async def test_visible_split_is_explicitly_non_plain(self):
        before = _app(extra_session=True)
        after = _app(extra_session=True)
        with mock.patch.object(
                overlay_bridge.iterm2, "async_get_app",
                new=mock.AsyncMock(side_effect=[before, after])):
            result = await overlay_bridge.runtime_metrics(object(), "s1")
        self.assertTrue(result["split"])


if __name__ == "__main__":
    unittest.main()
