"""Low-level Win32 hook monitor for CATIA menu interactions.

The monitor installs out-of-context WinEvent hooks plus non-blocking low-level
mouse/keyboard hooks on a dedicated Win32 message-pump thread.  Heavy work
(process inspection, menu item resolution and catalog lookup) is only performed
after a menu click/Enter is posted back to the pump thread, never inside a
low-level hook callback.
"""

from __future__ import annotations

import ctypes
from ctypes import wintypes
import threading
import time
from typing import Any, Callable

from .catalog_fallback import CatalogFallbackResolver
from .menu_chain import CatiaMenuChainInspector
from .win32_mem import (
    get_cursor_pos,
    get_process_basename,
    get_root_hwnd,
    get_window_class,
    get_window_pid,
    get_window_rect,
)

# WinEvent constants
EVENT_SYSTEM_MENUSTART = 0x0004
EVENT_SYSTEM_MENUEND = 0x0005
EVENT_SYSTEM_MENUPOPUPSTART = 0x0006
EVENT_SYSTEM_MENUPOPUPEND = 0x0007
EVENT_OBJECT_FOCUS = 0x8005
EVENT_OBJECT_SELECTION = 0x8006

WINEVENT_OUTOFCONTEXT = 0x0000

# Hook / message constants
WH_KEYBOARD_LL = 13
WH_MOUSE_LL = 14
WM_KEYDOWN = 0x0100
WM_LBUTTONDOWN = 0x0201
WM_RBUTTONDOWN = 0x0204
WM_RBUTTONUP = 0x0205
WM_QUIT = 0x0012
VK_RETURN = 0x0D
WM_APP = 0x8000
WM_APP_CLICK = WM_APP + 1
WM_APP_ENTER = WM_APP + 2
GA_ROOT = 2
MENU_WINDOW_CLASS = "#32768"
HOVER_DEDUPE_MS = 120


def _as_int(value: Any) -> int:
    try:
        return int(value or 0)
    except (TypeError, ValueError):
        return 0


def _now_ms() -> int:
    return int(time.monotonic() * 1000.0)


def classify_menu_source(
    last_rbutton_ms: int, now_ms: int, window_ms: int = 650
) -> str:
    """Classify a newly opened menu as a context menu or menubar menu."""
    if (
        last_rbutton_ms > 0
        and 0 <= (now_ms - last_rbutton_ms) <= window_ms
    ):
        return "context_menu"
    return "menubar"


_CALLBACK_FACTORY = getattr(ctypes, "WINFUNCTYPE", ctypes.CFUNCTYPE)

WINEVENTPROC = _CALLBACK_FACTORY(
    None,
    ctypes.c_void_p,
    ctypes.c_uint32,
    ctypes.c_void_p,
    ctypes.c_int32,
    ctypes.c_int32,
    ctypes.c_uint32,
    ctypes.c_uint32,
)

LOWLEVELHOOKPROC = _CALLBACK_FACTORY(
    ctypes.c_ssize_t,
    ctypes.c_int,
    ctypes.c_size_t,
    ctypes.c_ssize_t,
)


class _POINT(ctypes.Structure):
    _fields_ = [("x", ctypes.c_int32), ("y", ctypes.c_int32)]


class _MSLLHOOKSTRUCT(ctypes.Structure):
    _fields_ = [
        ("pt", _POINT),
        ("mouseData", ctypes.c_uint32),
        ("flags", ctypes.c_uint32),
        ("time", ctypes.c_uint32),
        ("dwExtraInfo", ctypes.c_size_t),
    ]


class _KBDLLHOOKSTRUCT(ctypes.Structure):
    _fields_ = [
        ("vkCode", ctypes.c_uint32),
        ("scanCode", ctypes.c_uint32),
        ("flags", ctypes.c_uint32),
        ("time", ctypes.c_uint32),
        ("dwExtraInfo", ctypes.c_size_t),
    ]


_USER32: Any = None
_USER32_LOCK = threading.Lock()
_KERNEL32: Any = None
_KERNEL32_LOCK = threading.Lock()


def _get_kernel32() -> Any:
    global _KERNEL32
    if _KERNEL32 is not None:
        return _KERNEL32
    with _KERNEL32_LOCK:
        if _KERNEL32 is not None:
            return _KERNEL32
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.GetCurrentThreadId.argtypes = []
        kernel32.GetCurrentThreadId.restype = ctypes.c_uint32
        _KERNEL32 = kernel32
    return _KERNEL32


def _get_user32() -> Any:
    global _USER32
    if _USER32 is not None:
        return _USER32
    with _USER32_LOCK:
        if _USER32 is not None:
            return _USER32
        user32 = ctypes.WinDLL("user32", use_last_error=True)

        user32.SetWinEventHook.argtypes = [
            ctypes.c_uint32,
            ctypes.c_uint32,
            ctypes.c_void_p,
            WINEVENTPROC,
            ctypes.c_uint32,
            ctypes.c_uint32,
            ctypes.c_uint32,
        ]
        user32.SetWinEventHook.restype = ctypes.c_void_p

        user32.UnhookWinEvent.argtypes = [ctypes.c_void_p]
        user32.UnhookWinEvent.restype = ctypes.c_int

        user32.SetWindowsHookExW.argtypes = [
            ctypes.c_int,
            LOWLEVELHOOKPROC,
            ctypes.c_void_p,
            ctypes.c_uint32,
        ]
        user32.SetWindowsHookExW.restype = ctypes.c_void_p

        user32.UnhookWindowsHookEx.argtypes = [ctypes.c_void_p]
        user32.UnhookWindowsHookEx.restype = ctypes.c_int

        user32.CallNextHookEx.argtypes = [
            ctypes.c_void_p,
            ctypes.c_int,
            ctypes.c_size_t,
            ctypes.c_ssize_t,
        ]
        user32.CallNextHookEx.restype = ctypes.c_ssize_t

        user32.GetMessageW.argtypes = [
            ctypes.POINTER(wintypes.MSG),
            ctypes.c_void_p,
            ctypes.c_uint32,
            ctypes.c_uint32,
        ]
        user32.GetMessageW.restype = ctypes.c_int

        user32.PeekMessageW.argtypes = [
            ctypes.POINTER(wintypes.MSG),
            ctypes.c_void_p,
            ctypes.c_uint32,
            ctypes.c_uint32,
            ctypes.c_uint32,
        ]
        user32.PeekMessageW.restype = ctypes.c_int

        user32.TranslateMessage.argtypes = [ctypes.POINTER(wintypes.MSG)]
        user32.TranslateMessage.restype = ctypes.c_int

        user32.DispatchMessageW.argtypes = [ctypes.POINTER(wintypes.MSG)]
        user32.DispatchMessageW.restype = ctypes.c_ssize_t

        user32.PostThreadMessageW.argtypes = [
            ctypes.c_uint32,
            ctypes.c_uint32,
            ctypes.c_size_t,
            ctypes.c_ssize_t,
        ]
        user32.PostThreadMessageW.restype = ctypes.c_int

        user32.GetWindowThreadProcessId.argtypes = [
            ctypes.c_void_p,
            ctypes.POINTER(ctypes.c_uint32),
        ]
        user32.GetWindowThreadProcessId.restype = ctypes.c_uint32

        user32.GetForegroundWindow.argtypes = []
        user32.GetForegroundWindow.restype = ctypes.c_void_p

        user32.WindowFromPoint.argtypes = [_POINT]
        user32.WindowFromPoint.restype = ctypes.c_void_p

        user32.GetClassNameW.argtypes = [
            ctypes.c_void_p,
            ctypes.c_void_p,
            ctypes.c_int,
        ]
        user32.GetClassNameW.restype = ctypes.c_int

        user32.GetAncestor.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
        user32.GetAncestor.restype = ctypes.c_void_p

        _USER32 = user32
    return _USER32


class CatiaMenuMonitor:
    """Monitor CATIA menu interactions through Win32 hooks."""

    def __init__(
        self,
        inspector: CatiaMenuChainInspector,
        catalog: CatalogFallbackResolver | None = None,
        *,
        on_event: Callable[[str, Any], None] | None = None,
        capture_hover: bool = True,
        rbutton_window_ms: int = 650,
        snapshot_retention_ms: int = 1500,
    ) -> None:
        self.inspector = inspector
        self.catalog = catalog
        self.on_event = on_event
        self.capture_hover = bool(capture_hover)
        self.rbutton_window_ms = int(rbutton_window_ms)
        self.snapshot_retention_ms = int(snapshot_retention_ms)
        self.last_error = ""

        self._state_lock = threading.RLock()
        self._pid_lock = threading.Lock()
        self._pid_cache: dict[int, bool] = {}

        self._pump_thread: threading.Thread | None = None
        self._pump_tid = 0
        self._running = False
        self._stop_requested = threading.Event()
        self._ready_event = threading.Event()

        self._hook_installed = False
        self._win_event_hooks: list[int] = []
        self._mouse_hook: int = 0
        self._keyboard_hook: int = 0

        # Keep the ctypes callback objects alive on the instance so the GC
        # never frees them while Win32 still holds the function pointers.
        self._win_event_callback = WINEVENTPROC(self._win_event_proc)
        self._mouse_hook_callback = LOWLEVELHOOKPROC(self._mouse_hook_proc)
        self._keyboard_hook_callback = LOWLEVELHOOKPROC(self._keyboard_hook_proc)

        self._last_rbutton_ms = 0
        self._last_rbutton_pos: tuple[int, int] | None = None
        self._click_pos: tuple[int, int] | None = None
        self._menu_active = False
        self._menu_source_locked = ""
        self._root_hwnd = 0
        self._last_snapshot: tuple[int, Any] | None = None
        self._last_menu_rect: tuple[int, tuple[int, int, int, int]] | None = None
        self._last_hover_key: tuple[int, int] = (0, 0)
        self._last_hover_ts = 0

        self._stats: dict[str, int] = {
            "events": 0,
            "hover_events": 0,
            "click_events": 0,
            "enter_events": 0,
            "inspections": 0,
            "errors": 0,
            "deduped_hovers": 0,
            "posted_clicks": 0,
            "posted_enters": 0,
        }

    # ------------------------------------------------------------------
    # Lifecycle
    # ------------------------------------------------------------------
    def start_async(self) -> None:
        with self._state_lock:
            if self._pump_thread is not None and self._pump_thread.is_alive():
                return
            self._stop_requested.clear()
            self._ready_event.clear()
            self._reset_session_state()
            thread = threading.Thread(
                target=self._run_pump,
                kwargs={"duration_sec": 0.0},
                name="CatiaMenuMonitorPump",
                daemon=True,
            )
            self._pump_thread = thread
        thread.start()
        self._ready_event.wait(timeout=3.0)

    def run_blocking(self, duration_sec: float = 0) -> None:
        self._stop_requested.clear()
        self._ready_event.clear()
        self._reset_session_state()
        self._run_pump(duration_sec=float(duration_sec or 0.0))

    def stop(self) -> None:
        self._stop_requested.set()
        with self._state_lock:
            tid = self._pump_tid
            thread = self._pump_thread
        if tid:
            try:
                user32 = _get_user32()
                user32.PostThreadMessageW(tid, WM_QUIT, 0, 0)
            except Exception as exc:
                self._record_error(f"stop post WM_QUIT: {exc}")
        if (
            thread is not None
            and thread is not threading.current_thread()
            and thread.is_alive()
        ):
            thread.join(timeout=5.0)
            if thread.is_alive():
                self._record_error("pump thread did not exit within timeout")

    def dispose(self) -> None:
        self.stop()

    def get_stats(self) -> dict:
        with self._state_lock:
            stats = dict(self._stats)
            stats.update(
                {
                    "running": self._running,
                    "started": bool(
                        self._running
                        or (
                            self._pump_thread is not None
                            and self._pump_thread.is_alive()
                        )
                    ),
                    "hook_installed": self._hook_installed,
                    "pump_tid": self._pump_tid,
                    "menu_active": self._menu_active,
                    "menu_source": self._menu_source_locked,
                    "root_hwnd": self._root_hwnd,
                    "has_snapshot": self._last_snapshot is not None,
                    "last_error": self.last_error,
                }
            )
            return stats

    def _reset_session_state(self) -> None:
        with self._state_lock:
            self._last_rbutton_ms = 0
            self._last_rbutton_pos = None
            self._click_pos = None
            self._menu_active = False
            self._menu_source_locked = ""
            self._root_hwnd = 0
            self._last_snapshot = None
            self._last_menu_rect = None
            self._last_hover_key = (0, 0)
            self._last_hover_ts = 0
            self._win_event_hooks = []
            self._mouse_hook = 0
            self._keyboard_hook = 0
            self._hook_installed = False
            self._pump_tid = 0

    def _run_pump(self, duration_sec: float = 0.0) -> None:
        timer: threading.Timer | None = None
        try:
            user32 = _get_user32()
            msg = wintypes.MSG()
            # Create the thread message queue before stop() can post to it.
            user32.PeekMessageW(ctypes.byref(msg), None, 0, 0, 0)
            kernel32 = _get_kernel32()
            tid = (
                _as_int(kernel32.GetCurrentThreadId())
                if kernel32 is not None
                else 0
            )
            with self._state_lock:
                self._running = True
                self._pump_tid = tid

            self._install_hooks()

            if duration_sec and duration_sec > 0:
                timer = threading.Timer(duration_sec, self.stop)
                timer.daemon = True
                timer.start()

            self._ready_event.set()

            if not self._stop_requested.is_set():
                while True:
                    ret = user32.GetMessageW(ctypes.byref(msg), None, 0, 0)
                    if ret == 0 or ret == -1:
                        break
                    message = _as_int(msg.message)
                    if message == WM_QUIT:
                        break
                    if message == WM_APP_CLICK:
                        self._handle_click_event(enter=False)
                        continue
                    if message == WM_APP_ENTER:
                        self._handle_click_event(enter=True)
                        continue
                    user32.TranslateMessage(ctypes.byref(msg))
                    user32.DispatchMessageW(ctypes.byref(msg))
        except Exception as exc:
            self._record_error(f"pump: {exc}")
        finally:
            if timer is not None:
                timer.cancel()
            try:
                self._uninstall_hooks()
            except Exception as exc:
                self._record_error(f"unhook: {exc}")
            with self._state_lock:
                self._running = False
                self._pump_tid = 0
                self._menu_active = False
                self._menu_source_locked = ""
                self._click_pos = None
                self._hook_installed = False
                if self._pump_thread is threading.current_thread():
                    self._pump_thread = None
            self._ready_event.set()

    def _install_hooks(self) -> None:
        user32 = _get_user32()
        win_hooks: list[int] = []
        for event_min, event_max in ((0x0004, 0x0007), (0x8005, 0x8006)):
            handle = user32.SetWinEventHook(
                event_min,
                event_max,
                None,
                self._win_event_callback,
                0,
                0,
                WINEVENT_OUTOFCONTEXT,
            )
            if handle:
                win_hooks.append(_as_int(handle))
            else:
                self._record_error(
                    f"SetWinEventHook failed for range 0x{event_min:04x}-0x{event_max:04x}"
                )

        mouse_handle = user32.SetWindowsHookExW(
            WH_MOUSE_LL, self._mouse_hook_callback, None, 0
        )
        keyboard_handle = user32.SetWindowsHookExW(
            WH_KEYBOARD_LL, self._keyboard_hook_callback, None, 0
        )
        if not mouse_handle:
            self._record_error("SetWindowsHookExW(WH_MOUSE_LL) failed")
        if not keyboard_handle:
            self._record_error("SetWindowsHookExW(WH_KEYBOARD_LL) failed")

        with self._state_lock:
            self._win_event_hooks = win_hooks
            self._mouse_hook = _as_int(mouse_handle)
            self._keyboard_hook = _as_int(keyboard_handle)
            self._hook_installed = bool(
                win_hooks or self._mouse_hook or self._keyboard_hook
            )

    def _uninstall_hooks(self) -> None:
        with self._state_lock:
            win_hooks = list(self._win_event_hooks)
            mouse_hook = self._mouse_hook
            keyboard_hook = self._keyboard_hook
            self._win_event_hooks = []
            self._mouse_hook = 0
            self._keyboard_hook = 0
        try:
            user32 = _get_user32()
        except Exception:
            return
        for handle in win_hooks:
            if handle:
                try:
                    user32.UnhookWinEvent(handle)
                except Exception:
                    pass
        if mouse_hook:
            try:
                user32.UnhookWindowsHookEx(mouse_hook)
            except Exception:
                pass
        if keyboard_hook:
            try:
                user32.UnhookWindowsHookEx(keyboard_hook)
            except Exception:
                pass

    # ------------------------------------------------------------------
    # Helpers
    # ------------------------------------------------------------------
    def _record_error(self, message: str) -> None:
        with self._state_lock:
            self._stats["errors"] = self._stats.get("errors", 0) + 1
            self.last_error = str(message)

    def _is_cnext_pid(self, pid: int) -> bool:
        pid_int = _as_int(pid)
        if pid_int <= 0:
            return False
        with self._pid_lock:
            cached = self._pid_cache.get(pid_int)
        if cached is not None:
            return cached
        try:
            basename = get_process_basename(pid_int) or ""
            is_cnext = str(basename).strip().lower() == "cnext.exe"
        except Exception:
            is_cnext = False
        with self._pid_lock:
            if len(self._pid_cache) > 1024:
                self._pid_cache.clear()
            self._pid_cache[pid_int] = is_cnext
        return is_cnext

    def _pid_for_hwnd(self, hwnd: int) -> int:
        hwnd_int = _as_int(hwnd)
        if hwnd_int <= 0:
            return 0
        try:
            return _as_int(get_window_pid(hwnd_int))
        except Exception:
            pass
        try:
            user32 = _get_user32()
            pid = ctypes.c_uint32(0)
            user32.GetWindowThreadProcessId(
                hwnd_int, ctypes.byref(pid)
            )
            return _as_int(pid.value)
        except Exception:
            return 0

    def _window_class(self, hwnd: int) -> str:
        hwnd_int = _as_int(hwnd)
        if hwnd_int <= 0:
            return ""
        try:
            return str(get_window_class(hwnd_int) or "").strip()
        except Exception:
            pass
        try:
            user32 = _get_user32()
            buf = ctypes.create_unicode_buffer(256)
            written = user32.GetClassNameW(
                hwnd_int,
                ctypes.cast(buf, ctypes.c_void_p),
                len(buf),
            )
            if written:
                return str(buf.value).strip()
        except Exception:
            pass
        return ""

    def _window_from_point(self, x: int, y: int) -> int:
        try:
            user32 = _get_user32()
            hwnd = user32.WindowFromPoint(_POINT(int(x), int(y)))
            return _as_int(hwnd)
        except Exception:
            return 0

    def _cursor_pos(self) -> tuple[int, int] | None:
        try:
            pos = get_cursor_pos()
            if hasattr(pos, "x") and hasattr(pos, "y"):
                return int(pos.x), int(pos.y)
            return int(pos[0]), int(pos[1])
        except Exception:
            return None

    def _root_from_hwnd(self, hwnd: int) -> int:
        hwnd_int = _as_int(hwnd)
        if hwnd_int <= 0:
            return 0
        try:
            root = _as_int(get_root_hwnd(hwnd_int))
            if root > 0 and self._is_cnext_pid(self._pid_for_hwnd(root)):
                return root
        except Exception:
            pass
        try:
            user32 = _get_user32()
            root = _as_int(user32.GetAncestor(hwnd_int, GA_ROOT))
            if root > 0 and self._is_cnext_pid(self._pid_for_hwnd(root)):
                return root
            if root > 0:
                return root
        except Exception:
            pass
        return hwnd_int

    def _capture_root_hwnd(
        self,
        event_hwnd: int = 0,
        rbutton_pos: tuple[int, int] | None = None,
    ) -> int:
        candidates: list[int] = []
        if rbutton_pos is not None:
            hwnd_at = self._window_from_point(rbutton_pos[0], rbutton_pos[1])
            if hwnd_at and self._is_cnext_pid(self._pid_for_hwnd(hwnd_at)):
                candidates.append(hwnd_at)
        try:
            user32 = _get_user32()
            foreground = _as_int(user32.GetForegroundWindow())
            if foreground and self._is_cnext_pid(
                self._pid_for_hwnd(foreground)
            ):
                candidates.append(foreground)
        except Exception:
            pass
        if event_hwnd and self._is_cnext_pid(self._pid_for_hwnd(event_hwnd)):
            candidates.append(_as_int(event_hwnd))

        for candidate in candidates:
            if self._window_class(candidate) == MENU_WINDOW_CLASS:
                continue
            root = self._root_from_hwnd(candidate)
            if root:
                return root
        return 0

    def _menu_source_for(self, now_ms: int) -> str:
        with self._state_lock:
            locked = self._menu_source_locked
            last_r = self._last_rbutton_ms
        if locked:
            return locked
        return classify_menu_source(last_r, now_ms, self.rbutton_window_ms)

    # ------------------------------------------------------------------
    # Hook callbacks
    # ------------------------------------------------------------------
    def _mouse_hook_proc(self, n_code: int, w_param: int, l_param: int) -> int:
        try:
            if int(n_code) >= 0:
                message = int(w_param)
                if message in (WM_RBUTTONDOWN, WM_RBUTTONUP):
                    info = _MSLLHOOKSTRUCT.from_address(int(l_param))
                    pos = (int(info.pt.x), int(info.pt.y))
                    now_ms = _now_ms()
                    with self._state_lock:
                        self._last_rbutton_ms = now_ms
                        self._last_rbutton_pos = pos
                elif message == WM_LBUTTONDOWN:
                    with self._state_lock:
                        active = self._menu_active
                        tid = self._pump_tid
                    if active and tid:
                        info = _MSLLHOOKSTRUCT.from_address(int(l_param))
                        pos = (int(info.pt.x), int(info.pt.y))
                        with self._state_lock:
                            self._click_pos = pos
                            self._stats["posted_clicks"] = (
                                self._stats.get("posted_clicks", 0) + 1
                            )
                        _get_user32().PostThreadMessageW(
                            tid, WM_APP_CLICK, 0, 0
                        )
        except Exception as exc:
            self._record_error(f"mouse hook: {exc}")
        return self._call_next_hook(n_code, w_param, l_param)

    def _keyboard_hook_proc(self, n_code: int, w_param: int, l_param: int) -> int:
        try:
            if int(n_code) >= 0 and int(w_param) == WM_KEYDOWN:
                info = _KBDLLHOOKSTRUCT.from_address(int(l_param))
                if int(info.vkCode) == VK_RETURN:
                    with self._state_lock:
                        active = self._menu_active
                        tid = self._pump_tid
                    if active and tid:
                        with self._state_lock:
                            self._stats["posted_enters"] = (
                                self._stats.get("posted_enters", 0) + 1
                            )
                        _get_user32().PostThreadMessageW(
                            tid, WM_APP_ENTER, 0, 0
                        )
        except Exception as exc:
            self._record_error(f"keyboard hook: {exc}")
        return self._call_next_hook(n_code, w_param, l_param)

    def _call_next_hook(self, n_code: int, w_param: int, l_param: int) -> int:
        try:
            user32 = _get_user32()
            return int(
                user32.CallNextHookEx(None, int(n_code), int(w_param), int(l_param))
            )
        except Exception:
            return 0

    def _win_event_proc(
        self,
        hook: Any,
        event: int,
        hwnd: Any,
        id_object: int,
        id_child: int,
        id_event_thread: int,
        event_time: int,
    ) -> None:
        try:
            event_id = _as_int(event)
            hwnd_int = _as_int(hwnd)
            child_int = _as_int(id_child)
            pid = self._pid_for_hwnd(hwnd_int)
            if not self._is_cnext_pid(pid):
                return

            now_ms = _now_ms()
            if event_id in (EVENT_SYSTEM_MENUSTART, EVENT_SYSTEM_MENUPOPUPSTART):
                with self._state_lock:
                    self._menu_active = True
                    if not self._menu_source_locked:
                        self._menu_source_locked = classify_menu_source(
                            self._last_rbutton_ms,
                            now_ms,
                            self.rbutton_window_ms,
                        )
                    rbutton_pos = self._last_rbutton_pos
                root = self._capture_root_hwnd(hwnd_int, rbutton_pos)
                if root:
                    with self._state_lock:
                        self._root_hwnd = root
            elif event_id in (EVENT_OBJECT_FOCUS, EVENT_OBJECT_SELECTION):
                if child_int <= 0:
                    return
                if self._window_class(hwnd_int) != MENU_WINDOW_CLASS:
                    return
                with self._state_lock:
                    self._menu_active = True
                self._handle_hover_event(hwnd_int, child_int, pid, now_ms)
            elif event_id == EVENT_SYSTEM_MENUEND:
                with self._state_lock:
                    self._menu_active = False
                    self._menu_source_locked = ""
        except Exception as exc:
            self._record_error(f"win event: {exc}")

    # ------------------------------------------------------------------
    # Event processing
    # ------------------------------------------------------------------
    def _inspect_menu(
        self,
        pid: int,
        menu_hwnd: int,
        *,
        id_child: int,
        screen_x: int | None,
        screen_y: int | None,
        source: str,
        root_hwnd: int,
    ) -> Any:
        try:
            if screen_x is None or screen_y is None:
                result = self.inspector.inspect_live_menu_item(
                    int(pid),
                    int(menu_hwnd),
                    id_child=int(id_child),
                    root_hwnd=int(root_hwnd),
                    source=source,
                )
            else:
                result = self.inspector.inspect_live_menu_item(
                    int(pid),
                    int(menu_hwnd),
                    id_child=int(id_child),
                    screen_x=int(screen_x),
                    screen_y=int(screen_y),
                    root_hwnd=int(root_hwnd),
                    source=source,
                )
        except Exception as exc:
            self._record_error(f"inspect: {exc}")
            return None
        with self._state_lock:
            self._stats["inspections"] = self._stats.get("inspections", 0) + 1
        if result is not None and self.catalog is not None:
            try:
                enriched = self.catalog.enrich_or_resolve(result)
                if enriched is not None:
                    result = enriched
            except Exception as exc:
                self._record_error(f"catalog: {exc}")
        return result

    def _handle_hover_event(
        self, hwnd: int, id_child: int, pid: int, now_ms: int
    ) -> None:
        rect = None
        try:
            rect = get_window_rect(int(hwnd))
        except Exception:
            rect = None
        with self._state_lock:
            if rect is not None:
                self._last_menu_rect = (now_ms, rect)
            same_key = (hwnd, id_child) == self._last_hover_key
            if same_key and (now_ms - self._last_hover_ts) < HOVER_DEDUPE_MS:
                self._stats["deduped_hovers"] = (
                    self._stats.get("deduped_hovers", 0) + 1
                )
                return
            self._last_hover_key = (hwnd, id_child)
            self._last_hover_ts = now_ms
            root = self._root_hwnd
            source = self._menu_source_locked or classify_menu_source(
                self._last_rbutton_ms, now_ms, self.rbutton_window_ms
            )
        if not root:
            root = self._capture_root_hwnd(hwnd, None)
            if root:
                with self._state_lock:
                    self._root_hwnd = root

        result = self._inspect_menu(
            pid,
            hwnd,
            id_child=id_child,
            screen_x=None,
            screen_y=None,
            source=source,
            root_hwnd=root,
        )
        if result is None:
            return
        snapshot_ts = _now_ms()
        with self._state_lock:
            self._last_snapshot = (snapshot_ts, result)
        if self.capture_hover:
            self._dispatch_event("hover", result)

    def _handle_click_event(self, enter: bool) -> None:
        now_ms = _now_ms()
        with self._state_lock:
            if enter:
                self._stats["enter_events"] = (
                    self._stats.get("enter_events", 0) + 1
                )
            recorded_click = self._click_pos
            self._click_pos = None
            last_r = self._last_rbutton_ms
            source_locked = self._menu_source_locked
            root = self._root_hwnd
            snapshot = self._last_snapshot
            last_menu_rect = self._last_menu_rect

        retention = self.snapshot_retention_ms

        def snapshot_fresh(ts: Any) -> bool:
            try:
                age = now_ms - int(ts)
            except (TypeError, ValueError):
                return False
            return 0 <= age <= retention

        if enter:
            result = None
            if snapshot is not None:
                snapshot_ts, snapshot_result = snapshot
                if snapshot_fresh(snapshot_ts):
                    result = snapshot_result
            if result is not None:
                self._dispatch_event("click", result)
            return

        if recorded_click is not None:
            pos = recorded_click
        else:
            pos = self._cursor_pos()
        if pos is None:
            return

        x, y = int(pos[0]), int(pos[1])
        result = None
        menu_hwnd = self._window_from_point(x, y)
        is_menu = bool(
            menu_hwnd and self._window_class(menu_hwnd) == MENU_WINDOW_CLASS
        )
        menu_pid = self._pid_for_hwnd(menu_hwnd) if is_menu else 0
        if is_menu and self._is_cnext_pid(menu_pid):
            source = source_locked or classify_menu_source(
                last_r, now_ms, self.rbutton_window_ms
            )
            if not root:
                root = self._capture_root_hwnd(menu_hwnd, None)
                if root:
                    with self._state_lock:
                        self._root_hwnd = root
            inspected = self._inspect_menu(
                menu_pid,
                menu_hwnd,
                id_child=0,
                screen_x=x,
                screen_y=y,
                source=source,
                root_hwnd=root,
            )
            result = inspected
            if inspected is not None and getattr(inspected, "ok", False):
                snapshot_ts = _now_ms()
                with self._state_lock:
                    self._last_snapshot = (snapshot_ts, inspected)
            elif snapshot is not None:
                snapshot_ts, snapshot_result = snapshot
                if snapshot_fresh(snapshot_ts) and getattr(
                    snapshot_result, "ok", False
                ):
                    result = snapshot_result
        else:
            if snapshot is not None and last_menu_rect is not None:
                snapshot_ts, snapshot_result = snapshot
                rect_ts, rect = last_menu_rect
                try:
                    left, top, right, bottom = rect
                    inside = left <= x <= right and top <= y <= bottom
                except (TypeError, ValueError):
                    inside = False
                if (
                    snapshot_fresh(snapshot_ts)
                    and snapshot_fresh(rect_ts)
                    and inside
                ):
                    result = snapshot_result

        if result is not None:
            self._dispatch_event("click", result)

    def _dispatch_event(self, name: str, result: Any) -> None:
        with self._state_lock:
            self._stats["events"] = self._stats.get("events", 0) + 1
            key = f"{name}_events"
            self._stats[key] = self._stats.get(key, 0) + 1
        callback = self.on_event
        if callback is None:
            return
        try:
            callback(name, result)
        except Exception as exc:
            self._record_error(f"on_event: {exc}")
