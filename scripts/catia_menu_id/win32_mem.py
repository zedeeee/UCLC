"""Read-only Win32 process memory + menu/UI helpers (ctypes, stdlib only).

All process access is strictly read-only (PROCESS_VM_READ only).  Helpers are
defensive: any Win32 failure degrades to a neutral return value instead of
raising.
"""

from __future__ import annotations

import ctypes
import os
import re
import struct
import time
from abc import ABC, abstractmethod
from ctypes import wintypes

from . import ModuleSpan

__all__ = [
    "MemoryReader",
    "BufferMemoryReader",
    "Win32MemoryReader",
    "MENUITEMINFOW",
    "MODULEENTRY32W",
    "PROCESSENTRY32W",
    "format_menu_item_type",
    "normalize_menu_label",
    "get_popup_hmenu",
    "menu_item_from_point",
    "get_window_rect",
    "read_menu_item_info",
    "read_menu_string",
    "read_statusbar_text",
    "read_msaa_at_point",
    "get_cursor_pos",
    "get_window_pid",
    "get_window_class",
    "get_root_hwnd",
    "get_process_basename",
    "list_cnext_pids",
]

PROCESS_VM_READ = 0x0010
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
TH32CS_SNAPPROCESS = 0x00000002
TH32CS_SNAPMODULE = 0x00000008
TH32CS_SNAPMODULE32 = 0x00000010
ERROR_BAD_LENGTH = 24
ERROR_ACCESS_DENIED = 5
SMTO_ABORTIFHUNG = 0x0002
MN_GETHMENU = 0x01E1
MF_BYPOSITION = 0x0400
WM_GETTEXT = 0x000D
GA_ROOT = 2
MIIM_ID = 0x0002
MIIM_SUBMENU = 0x0004
MIIM_DATA = 0x0020
MIIM_STRING = 0x0040
MIIM_FTYPE = 0x0100
MIIM_NEEDED = MIIM_ID | MIIM_SUBMENU | MIIM_DATA | MIIM_STRING | MIIM_FTYPE
MFT_OWNERDRAW = 0x100
MFT_SEPARATOR = 0x800
MFT_RADIOCHECK = 0x200
MFT_MENUBARBREAK = 0x20
MFT_MENUBREAK = 0x40
MFT_RIGHTJUSTIFY = 0x4000

_INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value

# ---------------------------------------------------------------------------
# ctypes structures
# ---------------------------------------------------------------------------


class MODULEENTRY32W(ctypes.Structure):
    _fields_ = [
        ("dwSize", wintypes.DWORD),
        ("th32ModuleID", wintypes.DWORD),
        ("th32ProcessID", wintypes.DWORD),
        ("GlblcntUsage", wintypes.DWORD),
        ("ProccntUsage", wintypes.DWORD),
        ("modBaseAddr", ctypes.c_void_p),
        ("modBaseSize", wintypes.DWORD),
        ("hModule", wintypes.HMODULE),
        ("szModule", wintypes.WCHAR * 256),
        ("szExePath", wintypes.WCHAR * 260),
    ]


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [
        ("dwSize", wintypes.DWORD),
        ("cntUsage", wintypes.DWORD),
        ("th32ProcessID", wintypes.DWORD),
        ("th32DefaultHeapID", ctypes.c_size_t),
        ("th32ModuleID", wintypes.DWORD),
        ("cntThreads", wintypes.DWORD),
        ("th32ParentProcessID", wintypes.DWORD),
        ("pcPriClassBase", wintypes.LONG),
        ("dwFlags", wintypes.DWORD),
        ("szExeFile", wintypes.WCHAR * 260),
    ]


class MENUITEMINFOW(ctypes.Structure):
    _fields_ = [
        ("cbSize", wintypes.UINT),
        ("fMask", wintypes.UINT),
        ("fType", wintypes.UINT),
        ("fState", wintypes.UINT),
        ("wID", wintypes.UINT),
        ("hSubMenu", wintypes.HMENU),
        ("hbmpChecked", wintypes.HBITMAP),
        ("hbmpUnchecked", wintypes.HBITMAP),
        ("dwItemData", ctypes.c_size_t),
        ("dwTypeData", ctypes.c_void_p),
        ("cch", wintypes.UINT),
        ("hbmpItem", wintypes.HBITMAP),
    ]


class _VARIANT(ctypes.Structure):
    _fields_ = [
        ("vt", wintypes.WORD),
        ("wReserved1", wintypes.WORD),
        ("wReserved2", wintypes.WORD),
        ("wReserved3", wintypes.WORD),
        ("data", ctypes.c_byte * 16),
    ]


WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)


# ---------------------------------------------------------------------------
# Lazy DLL handles / prototypes
# ---------------------------------------------------------------------------

_KERNEL32 = None
_USER32 = None
_OLE32 = None
_OLEAUT32 = None
_OLEACC = None


def _is_bad_handle(handle) -> bool:
    if handle is None:
        return True
    try:
        value = int(handle)
    except (TypeError, ValueError):
        return True
    if value in (0, -1):
        return True
    if (value & 0xFFFFFFFFFFFFFFFF) == _INVALID_HANDLE_VALUE:
        return True
    return False


def _get_kernel32():
    global _KERNEL32
    if _KERNEL32 is not None:
        return _KERNEL32
    try:
        k = ctypes.WinDLL("kernel32", use_last_error=True)
    except Exception:
        return None
    k.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    k.OpenProcess.restype = wintypes.HANDLE
    k.CloseHandle.argtypes = [wintypes.HANDLE]
    k.CloseHandle.restype = wintypes.BOOL
    k.ReadProcessMemory.argtypes = [
        wintypes.HANDLE,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    k.ReadProcessMemory.restype = wintypes.BOOL
    k.CreateToolhelp32Snapshot.argtypes = [wintypes.DWORD, wintypes.DWORD]
    k.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
    k.Module32FirstW.argtypes = [wintypes.HANDLE, ctypes.POINTER(MODULEENTRY32W)]
    k.Module32FirstW.restype = wintypes.BOOL
    k.Module32NextW.argtypes = [wintypes.HANDLE, ctypes.POINTER(MODULEENTRY32W)]
    k.Module32NextW.restype = wintypes.BOOL
    k.Process32FirstW.argtypes = [wintypes.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
    k.Process32FirstW.restype = wintypes.BOOL
    k.Process32NextW.argtypes = [wintypes.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
    k.Process32NextW.restype = wintypes.BOOL
    k.QueryFullProcessImageNameW.argtypes = [
        wintypes.HANDLE,
        wintypes.DWORD,
        wintypes.LPWSTR,
        ctypes.POINTER(wintypes.DWORD),
    ]
    k.QueryFullProcessImageNameW.restype = wintypes.BOOL
    k.LoadLibraryW.argtypes = [wintypes.LPCWSTR]
    k.LoadLibraryW.restype = wintypes.HMODULE
    _KERNEL32 = k
    return k


def _get_user32():
    global _USER32
    if _USER32 is not None:
        return _USER32
    try:
        u = ctypes.WinDLL("user32", use_last_error=True)
    except Exception:
        return None
    u.SendMessageTimeoutW.argtypes = [
        wintypes.HWND,
        wintypes.UINT,
        wintypes.WPARAM,
        wintypes.LPARAM,
        wintypes.UINT,
        wintypes.UINT,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    u.SendMessageTimeoutW.restype = wintypes.LPARAM
    u.GetMenuItemInfoW.argtypes = [
        wintypes.HMENU,
        wintypes.UINT,
        wintypes.BOOL,
        ctypes.POINTER(MENUITEMINFOW),
    ]
    u.GetMenuItemInfoW.restype = wintypes.BOOL
    u.GetMenuStringW.argtypes = [
        wintypes.HMENU,
        wintypes.UINT,
        wintypes.LPWSTR,
        ctypes.c_int,
        wintypes.UINT,
    ]
    u.GetMenuStringW.restype = ctypes.c_int
    u.MenuItemFromPoint.argtypes = [wintypes.HWND, wintypes.HMENU, wintypes.POINT]
    u.MenuItemFromPoint.restype = ctypes.c_int
    u.GetCursorPos.argtypes = [ctypes.POINTER(wintypes.POINT)]
    u.GetCursorPos.restype = wintypes.BOOL
    u.GetWindowThreadProcessId.argtypes = [
        wintypes.HWND,
        ctypes.POINTER(wintypes.DWORD),
    ]
    u.GetWindowThreadProcessId.restype = wintypes.DWORD
    u.GetClassNameW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
    u.GetClassNameW.restype = ctypes.c_int
    u.GetAncestor.argtypes = [wintypes.HWND, wintypes.UINT]
    u.GetAncestor.restype = wintypes.HWND
    u.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
    u.GetWindowRect.restype = wintypes.BOOL
    u.EnumChildWindows.argtypes = [wintypes.HWND, WNDENUMPROC, wintypes.LPARAM]
    u.EnumChildWindows.restype = wintypes.BOOL
    _USER32 = u
    return u


def _get_ole32():
    global _OLE32
    if _OLE32 is not None:
        return _OLE32
    try:
        ole = ctypes.WinDLL("ole32", use_last_error=True)
    except Exception:
        return None
    ole.CoInitializeEx.argtypes = [ctypes.c_void_p, wintypes.DWORD]
    ole.CoInitializeEx.restype = ctypes.c_long
    ole.CoUninitialize.argtypes = []
    ole.CoUninitialize.restype = None
    _OLE32 = ole
    return ole


def _get_oleaut32():
    global _OLEAUT32
    if _OLEAUT32 is not None:
        return _OLEAUT32
    try:
        ole = ctypes.WinDLL("oleaut32", use_last_error=True)
    except Exception:
        return None
    ole.SysFreeString.argtypes = [ctypes.c_void_p]
    ole.SysFreeString.restype = None
    ole.VariantClear.argtypes = [ctypes.POINTER(_VARIANT)]
    ole.VariantClear.restype = ctypes.c_long
    _OLEAUT32 = ole
    return ole


def _get_oleacc():
    global _OLEACC
    if _OLEACC is not None:
        return _OLEACC
    k32 = _get_kernel32()
    if k32 is not None:
        try:
            k32.LoadLibraryW("oleacc.dll")
        except Exception:
            pass
    try:
        ole = ctypes.WinDLL("oleacc", use_last_error=True)
    except Exception:
        return None
    ole.AccessibleObjectFromPoint.argtypes = [
        wintypes.POINT,
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(_VARIANT),
    ]
    ole.AccessibleObjectFromPoint.restype = ctypes.c_long
    _OLEACC = ole
    return ole


# ---------------------------------------------------------------------------
# Memory readers
# ---------------------------------------------------------------------------


class MemoryReader(ABC):
    """Abstract read-only memory reader."""

    @staticmethod
    def is_valid_ptr(addr: int) -> bool:
        return (
            isinstance(addr, int)
            and not isinstance(addr, bool)
            and 0x10000 <= addr < 0x00007FFFFFFFFFFF
        )

    @abstractmethod
    def read_bytes(self, addr: int, size: int) -> bytes | None:
        raise NotImplementedError

    def _unpack(self, addr: int, fmt: str) -> int:
        size = struct.calcsize(fmt)
        data = self.read_bytes(addr, size)
        if not data or len(data) < size:
            return 0
        return struct.unpack(fmt, data[:size])[0]

    def read_u32(self, addr: int) -> int:
        return self._unpack(addr, "<I")

    def read_i32(self, addr: int) -> int:
        return self._unpack(addr, "<i")

    def read_u64(self, addr: int) -> int:
        return self._unpack(addr, "<Q")

    def read_cstr(self, addr: int, max_len: int = 256) -> str:
        if not isinstance(addr, int) or addr <= 0 or max_len <= 0:
            return ""
        data = self.read_bytes(addr, max_len)
        if data is None:
            chunks = bytearray()
            for i in range(max_len):
                chunk = self.read_bytes(addr + i, 1)
                if not chunk:
                    break
                if chunk[0] == 0:
                    break
                chunks.append(chunk[0])
            raw = bytes(chunks)
        else:
            nul = data.find(b"\x00")
            if nul != -1:
                data = data[:nul]
            raw = data
        if not raw:
            return ""
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            text = raw.decode("utf-8", errors="replace")
        # Strip non-printable control characters.
        return "".join(ch for ch in text if ch.isprintable())

    def read_utf16(self, addr: int, char_count: int, max_chars: int = 512) -> str:
        if not isinstance(char_count, int) or not (0 < char_count <= max_chars):
            return ""
        data = self.read_bytes(addr, char_count * 2)
        if not data or len(data) < 2:
            return ""
        if len(data) % 2:
            data = data[:-1]
        text = data.decode("utf-16-le", errors="replace")
        return text.rstrip("\x00")

    def close(self) -> None:
        return None

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb) -> bool:
        self.close()
        return False


class BufferMemoryReader(MemoryReader):
    """In-memory region-backed reader (used by offline unit tests)."""

    def __init__(self, regions: dict[int, bytes] | None = None) -> None:
        self._regions: dict[int, bytes] = {}
        if regions:
            for base, data in regions.items():
                self.add_region(base, data)

    def add_region(self, base: int, data: bytes) -> None:
        self._regions[int(base)] = bytes(data)

    def read_bytes(self, addr: int, size: int) -> bytes | None:
        if not isinstance(addr, int) or size is None:
            return None
        if size < 0:
            return None
        if size == 0:
            return b""
        for base, data in self._regions.items():
            if base <= addr and addr + size <= base + len(data):
                offset = addr - base
                return data[offset : offset + size]
        return None

    def close(self) -> None:
        return None


class Win32MemoryReader(MemoryReader):
    """Read-only target process memory reader via PROCESS_VM_READ."""

    PROCESS_VM_READ = PROCESS_VM_READ

    def __init__(self, pid: int) -> None:
        self.pid = int(pid)
        self.last_error = 0
        self.access_denied = False
        self._handle = None
        self._k32 = _get_kernel32()
        if self._k32 is None:
            return
        try:
            ctypes.set_last_error(0)
        except Exception:
            pass
        try:
            handle = self._k32.OpenProcess(PROCESS_VM_READ, False, self.pid)
        except Exception:
            handle = None
        if _is_bad_handle(handle):
            try:
                self.last_error = ctypes.get_last_error()
            except Exception:
                self.last_error = 0
            self.access_denied = self.last_error == ERROR_ACCESS_DENIED
            self._handle = None
        else:
            self._handle = handle

    def read_bytes(self, addr: int, size: int) -> bytes | None:
        if not isinstance(addr, int) or size is None or size <= 0:
            return None
        if self._handle is None or self._k32 is None:
            return None
        try:
            buf = ctypes.create_string_buffer(size)
            bytes_read = ctypes.c_size_t(0)
            ok = self._k32.ReadProcessMemory(
                self._handle,
                ctypes.c_void_p(addr),
                buf,
                size,
                ctypes.byref(bytes_read),
            )
            if not ok or bytes_read.value == 0:
                return None
            return buf.raw[: bytes_read.value]
        except Exception:
            return None

    def close(self) -> None:
        if self._handle is not None and self._k32 is not None:
            try:
                self._k32.CloseHandle(self._handle)
            except Exception:
                pass
        self._handle = None

    @staticmethod
    def enumerate_modules(pid: int) -> dict[str, ModuleSpan]:
        k32 = _get_kernel32()
        if k32 is None:
            return {}
        snapshot = None
        for attempt in range(5):
            try:
                ctypes.set_last_error(0)
            except Exception:
                pass
            try:
                snapshot = k32.CreateToolhelp32Snapshot(
                    TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32, int(pid)
                )
            except Exception:
                snapshot = None
            if not _is_bad_handle(snapshot):
                break
            try:
                err = ctypes.get_last_error()
            except Exception:
                err = 0
            if err != ERROR_BAD_LENGTH and attempt >= 2:
                break
            time.sleep(0.01)
        if _is_bad_handle(snapshot):
            return {}
        result: dict[str, ModuleSpan] = {}
        try:
            entry = MODULEENTRY32W()
            entry.dwSize = ctypes.sizeof(MODULEENTRY32W)
            ok = k32.Module32FirstW(snapshot, ctypes.byref(entry))
            while ok:
                name = entry.szModule or ""
                path = entry.szExePath or ""
                if name:
                    base = entry.modBaseAddr
                    if isinstance(base, ctypes.c_void_p):
                        base = base.value
                    base = int(base or 0)
                    result[name.lower()] = ModuleSpan(
                        name=name,
                        path=path,
                        base=base,
                        size=int(entry.modBaseSize or 0),
                    )
                ok = k32.Module32NextW(snapshot, ctypes.byref(entry))
        finally:
            try:
                k32.CloseHandle(snapshot)
            except Exception:
                pass
        return result


# ---------------------------------------------------------------------------
# Menu / UI helpers
# ---------------------------------------------------------------------------


def format_menu_item_type(ftype: int) -> str:
    try:
        value = int(ftype)
    except (TypeError, ValueError):
        return "MFT_STRING"
    flags = (
        (MFT_OWNERDRAW, "MFT_OWNERDRAW"),
        (MFT_SEPARATOR, "MFT_SEPARATOR"),
        (MFT_RADIOCHECK, "MFT_RADIOCHECK"),
        (MFT_MENUBARBREAK, "MFT_MENUBARBREAK"),
        (MFT_MENUBREAK, "MFT_MENUBREAK"),
        (MFT_RIGHTJUSTIFY, "MFT_RIGHTJUSTIFY"),
    )
    names: list[str] = []
    for bit, name in flags:
        if value & bit:
            names.append(name)
    if names:
        return "|".join(names)
    return "MFT_STRING"


_MNEMONIC_PAREN_RE = re.compile(r"[(\uff08]&[^()\uff08\uff09][)\uff09]")
_SHORTCUT_TAIL_RE = re.compile(
    r"\s*[(\uff08](?:Ctrl|Alt|Shift)[^()\uff08\uff09]*[)\uff09]\s*$",
    re.IGNORECASE,
)
_TRAILING_PUNCT_RE = re.compile(r"\s*(?:\.\.\.|\u2026|:|\uff1a)+\s*$")
_SPACE_RE = re.compile(r"\s+")


def normalize_menu_label(raw: str) -> str:
    if not raw:
        return ""
    text = str(raw)
    # Strip the tab + shortcut column and everything after it.
    text = text.split("\t", 1)[0]
    # Remove accelerator markers like "(&F)" / "（&F）".
    text = _MNEMONIC_PAREN_RE.sub("", text)
    # Preserve literal "&&" while dropping single "&" mnemonic prefixes.
    text = text.replace("&&", "\x00")
    text = text.replace("&", "")
    text = text.replace("\x00", "&")
    # Remove trailing shortcut hints such as "(Ctrl+O)" / "(Alt+F4)".
    while True:
        new_text = _SHORTCUT_TAIL_RE.sub("", text)
        if new_text == text:
            break
        text = new_text
    # Strip trailing ellipsis / colon.
    text = _TRAILING_PUNCT_RE.sub("", text)
    text = _SPACE_RE.sub(" ", text).strip()
    return text


def get_popup_hmenu(menu_hwnd: int, timeout_ms: int = 50) -> int:
    u32 = _get_user32()
    if u32 is None or not menu_hwnd:
        return 0
    res = ctypes.c_size_t(0)
    try:
        ok = u32.SendMessageTimeoutW(
            wintypes.HWND(menu_hwnd),
            MN_GETHMENU,
            0,
            0,
            SMTO_ABORTIFHUNG,
            int(timeout_ms),
            ctypes.byref(res),
        )
        if not ok:
            return 0
        return int(res.value)
    except Exception:
        return 0


def menu_item_from_point(menu_hwnd: int, hmenu: int, x: int, y: int) -> int:
    u32 = _get_user32()
    if u32 is None or not hmenu:
        return -1
    try:
        pt = wintypes.POINT(int(x), int(y))
        return int(u32.MenuItemFromPoint(wintypes.HWND(menu_hwnd), wintypes.HMENU(hmenu), pt))
    except Exception:
        return -1


def get_window_rect(hwnd: int) -> tuple[int, int, int, int] | None:
    u32 = _get_user32()
    if u32 is None or not hwnd:
        return None
    try:
        rect = wintypes.RECT()
        ok = u32.GetWindowRect(wintypes.HWND(int(hwnd)), ctypes.byref(rect))
        if not ok:
            return None
        return (
            int(rect.left),
            int(rect.top),
            int(rect.right),
            int(rect.bottom),
        )
    except Exception:
        return None


def read_menu_item_info(hmenu: int, pos: int) -> dict | None:
    u32 = _get_user32()
    if u32 is None or not hmenu:
        return None
    try:
        mii = MENUITEMINFOW()
        mii.cbSize = ctypes.sizeof(MENUITEMINFOW)
        mii.fMask = MIIM_NEEDED
        buf = ctypes.create_unicode_buffer(512)
        mii.dwTypeData = ctypes.cast(buf, ctypes.c_void_p)
        mii.cch = 512
        ok = u32.GetMenuItemInfoW(
            wintypes.HMENU(hmenu),
            wintypes.UINT(int(pos)),
            True,
            ctypes.byref(mii),
        )
        if not ok:
            return None
        ftype = int(mii.fType or 0)
        text = buf.value or ""
        hsub = mii.hSubMenu
        if isinstance(hsub, ctypes.c_void_p):
            hsub = hsub.value
        dw_data = mii.dwItemData
        if isinstance(dw_data, ctypes.c_void_p):
            dw_data = dw_data.value
        return {
            "ftype": ftype,
            "ftype_text": format_menu_item_type(ftype),
            "wid": int(mii.wID or 0),
            "hsubmenu": int(hsub or 0),
            "dw_item_data": int(dw_data or 0),
            "text": text,
            "is_ownerdraw": bool(ftype & MFT_OWNERDRAW),
            "is_separator": bool(ftype & MFT_SEPARATOR),
            "is_submenu": bool(hsub),
        }
    except Exception:
        return None


def read_menu_string(hmenu: int, pos: int) -> str:
    u32 = _get_user32()
    if u32 is None or not hmenu:
        return ""
    try:
        buf = ctypes.create_unicode_buffer(512)
        length = u32.GetMenuStringW(
            wintypes.HMENU(hmenu),
            wintypes.UINT(int(pos)),
            buf,
            512,
            MF_BYPOSITION,
        )
        if length <= 0:
            return ""
        return buf.value or ""
    except Exception:
        return ""


def _send_gettext(hwnd: int, timeout_ms: int, max_chars: int = 512) -> str:
    u32 = _get_user32()
    if u32 is None or not hwnd:
        return ""
    try:
        buf = ctypes.create_unicode_buffer(max_chars)
        res = ctypes.c_size_t(0)
        ok = u32.SendMessageTimeoutW(
            wintypes.HWND(hwnd),
            WM_GETTEXT,
            wintypes.WPARAM(max_chars),
            wintypes.LPARAM(ctypes.addressof(buf)),
            SMTO_ABORTIFHUNG,
            int(timeout_ms),
            ctypes.byref(res),
        )
        if not ok:
            return ""
        return buf.value or ""
    except Exception:
        return ""


def read_statusbar_text(root_hwnd: int, timeout_ms: int = 50) -> str:
    """Read statusbar text cross-process safely via marshaled WM_GETTEXT."""
    u32 = _get_user32()
    if u32 is None or not root_hwnd:
        return ""
    status_hwnds: list[int] = []

    def _callback(hwnd, _lparam):
        try:
            cls = get_window_class(int(hwnd or 0)).lower()
            if cls == "msctls_statusbar32":
                status_hwnds.append(int(hwnd or 0))
        except Exception:
            pass
        return True

    try:
        cb = WNDENUMPROC(_callback)
        u32.EnumChildWindows(wintypes.HWND(root_hwnd), cb, 0)
    except Exception:
        return ""
    texts: list[str] = []
    for hwnd in status_hwnds:
        text = _send_gettext(hwnd, timeout_ms)
        if text:
            texts.append(text)
    if not texts:
        return ""
    return " | ".join(texts)


def _read_com_string(vtable_addr: int, index: int, acc_addr: int, var: _VARIANT) -> str:
    oleaut = _get_oleaut32()
    try:
        raw_fn = ctypes.cast(
            ctypes.c_void_p(vtable_addr), ctypes.POINTER(ctypes.c_void_p)
        )[index]
        if isinstance(raw_fn, ctypes.c_void_p):
            raw_fn = raw_fn.value
        fn_addr = int(raw_fn or 0)
        if not fn_addr:
            return ""
        proto = ctypes.WINFUNCTYPE(
            ctypes.c_long,
            ctypes.c_void_p,
            ctypes.POINTER(_VARIANT),
            ctypes.POINTER(ctypes.c_void_p),
        )
        fn = proto(fn_addr)
        bstr = ctypes.c_void_p()
        hr = fn(ctypes.c_void_p(acc_addr), ctypes.byref(var), ctypes.byref(bstr))
        if hr != 0 or not bstr.value:
            return ""
        try:
            text = ctypes.wstring_at(bstr.value)
        except Exception:
            text = ""
        if oleaut is not None:
            try:
                oleaut.SysFreeString(bstr)
            except Exception:
                pass
        return text or ""
    except Exception:
        return ""


def read_msaa_at_point(x: int, y: int) -> tuple[str, str]:
    """Return (accName, accDescription/accValue) for the object at (x, y)."""
    try:
        ole32 = _get_ole32()
        oleacc = _get_oleacc()
        oleaut = _get_oleaut32()
        if ole32 is None or oleacc is None:
            return ("", "")
        try:
            hr_init = int(ole32.CoInitializeEx(None, 0x2))
        except Exception:
            return ("", "")
        need_uninit = hr_init in (0, 1)
        if not need_uninit and (hr_init & 0xFFFFFFFF) != 0x80010106:
            return ("", "")
        try:
            pt = wintypes.POINT(int(x), int(y))
            var = _VARIANT()
            var.vt = 3  # VT_I4
            acc = ctypes.c_void_p()
            vtbl_addr = 0
            try:
                hr = int(
                    oleacc.AccessibleObjectFromPoint(
                        pt, ctypes.byref(acc), ctypes.byref(var)
                    )
                )
                if hr != 0 or not acc.value:
                    return ("", "")
                acc_addr = int(acc.value)
                try:
                    vtbl_raw = ctypes.cast(
                        ctypes.c_void_p(acc_addr), ctypes.POINTER(ctypes.c_void_p)
                    )[0]
                    if isinstance(vtbl_raw, ctypes.c_void_p):
                        vtbl_addr = int(vtbl_raw.value or 0)
                    else:
                        vtbl_addr = int(vtbl_raw or 0)
                except Exception:
                    vtbl_addr = 0
                if not vtbl_addr:
                    return ("", "")
                name = _read_com_string(
                    vtbl_addr, 10, acc_addr, var
                )  # get_accName
                description = _read_com_string(
                    vtbl_addr, 12, acc_addr, var
                )  # get_accDescription
                if not description:
                    description = _read_com_string(
                        vtbl_addr, 11, acc_addr, var
                    )  # get_accValue
                return (name, description)
            finally:
                try:
                    if oleaut is not None:
                        oleaut.VariantClear(ctypes.byref(var))
                except Exception:
                    pass
                try:
                    if acc.value:
                        release_addr = 0
                        vtable = vtbl_addr
                        if not vtable:
                            try:
                                raw_vtbl = ctypes.cast(
                                    ctypes.c_void_p(int(acc.value)),
                                    ctypes.POINTER(ctypes.c_void_p),
                                )[0]
                                if isinstance(raw_vtbl, ctypes.c_void_p):
                                    vtable = int(raw_vtbl.value or 0)
                                else:
                                    vtable = int(raw_vtbl or 0)
                            except Exception:
                                vtable = 0
                        if vtable:
                            try:
                                raw_release = ctypes.cast(
                                    ctypes.c_void_p(vtable),
                                    ctypes.POINTER(ctypes.c_void_p),
                                )[2]
                                if isinstance(raw_release, ctypes.c_void_p):
                                    release_addr = int(raw_release.value or 0)
                                else:
                                    release_addr = int(raw_release or 0)
                            except Exception:
                                release_addr = 0
                        if release_addr:
                            release_proto = ctypes.WINFUNCTYPE(
                                ctypes.c_ulong, ctypes.c_void_p
                            )
                            release_proto(release_addr)(
                                ctypes.c_void_p(int(acc.value))
                            )
                except Exception:
                    pass
        finally:
            if need_uninit:
                try:
                    ole32.CoUninitialize()
                except Exception:
                    pass
    except Exception:
        return ("", "")


def get_cursor_pos() -> tuple[int, int]:
    u32 = _get_user32()
    if u32 is None:
        return (0, 0)
    try:
        pt = wintypes.POINT()
        if not u32.GetCursorPos(ctypes.byref(pt)):
            return (0, 0)
        return (int(pt.x), int(pt.y))
    except Exception:
        return (0, 0)


def get_window_pid(hwnd: int) -> int:
    u32 = _get_user32()
    if u32 is None or not hwnd:
        return 0
    try:
        pid = wintypes.DWORD(0)
        u32.GetWindowThreadProcessId(wintypes.HWND(hwnd), ctypes.byref(pid))
        return int(pid.value)
    except Exception:
        return 0


def get_window_class(hwnd: int) -> str:
    u32 = _get_user32()
    if u32 is None or not hwnd:
        return ""
    try:
        buf = ctypes.create_unicode_buffer(256)
        n = u32.GetClassNameW(wintypes.HWND(hwnd), buf, 256)
        if n <= 0:
            return ""
        return buf.value or ""
    except Exception:
        return ""


def get_root_hwnd(hwnd: int) -> int:
    u32 = _get_user32()
    if u32 is None or not hwnd:
        return int(hwnd or 0)
    try:
        root = u32.GetAncestor(wintypes.HWND(hwnd), GA_ROOT)
        if isinstance(root, ctypes.c_void_p):
            root = root.value
        return int(root or hwnd)
    except Exception:
        return int(hwnd or 0)


def get_process_basename(pid: int) -> str:
    k32 = _get_kernel32()
    if k32 is None or not pid:
        return ""
    handle = None
    try:
        ctypes.set_last_error(0)
        handle = k32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, int(pid))
        if _is_bad_handle(handle):
            return ""
        buf = ctypes.create_unicode_buffer(1024)
        size = wintypes.DWORD(len(buf))
        if not k32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(size)):
            return ""
        return os.path.basename(buf.value) if buf.value else ""
    except Exception:
        return ""
    finally:
        if handle is not None and not _is_bad_handle(handle):
            try:
                k32.CloseHandle(handle)
            except Exception:
                pass


def list_cnext_pids() -> list[int]:
    k32 = _get_kernel32()
    if k32 is None:
        return []
    snapshot = None
    for _ in range(3):
        try:
            ctypes.set_last_error(0)
        except Exception:
            pass
        try:
            snapshot = k32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
        except Exception:
            snapshot = None
        if not _is_bad_handle(snapshot):
            break
        time.sleep(0.01)
    if _is_bad_handle(snapshot):
        return []
    pids: list[int] = []
    try:
        entry = PROCESSENTRY32W()
        entry.dwSize = ctypes.sizeof(PROCESSENTRY32W)
        ok = k32.Process32FirstW(snapshot, ctypes.byref(entry))
        while ok:
            name = (entry.szExeFile or "").lower()
            if name == "cnext.exe":
                pids.append(int(entry.th32ProcessID))
            ok = k32.Process32NextW(snapshot, ctypes.byref(entry))
    except Exception:
        return pids
    finally:
        try:
            k32.CloseHandle(snapshot)
        except Exception:
            pass
    return pids
