#!/usr/bin/env python3
"""Offline unit tests for the CATIA V5 menu direct-ID inspector.

Pure Python 3 stdlib only (no OS hooks are ever installed).  Tests cover the
Win32 memory helpers, PE ABI micro-decoders, synthetic CATIA menu-object graphs
for Tier 0/1/2 resolution, the SQLite catalog fallback, hook monitor event
classification and the CLI report formatter/builder.
"""

from __future__ import annotations

import json
import os
import sqlite3
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

_REPO_ROOT = Path(__file__).resolve().parents[2]
_SCRIPTS_DIR = _REPO_ROOT / "scripts"
if str(_SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS_DIR))

from catia_menu_id import (  # noqa: E402
    AbiProfile,
    CandidateHit,
    CatiaOffsets,
    MenuInspectResult,
    ModuleSpan,
    SubscriberDiag,
)
from catia_menu_id import catalog_fallback as catalog_mod  # noqa: E402
from catia_menu_id import cli as cli_mod  # noqa: E402
from catia_menu_id import hook_monitor as hook_mod  # noqa: E402
from catia_menu_id import menu_chain as menu_chain_mod  # noqa: E402
from catia_menu_id import pe_abi as pe_abi_mod  # noqa: E402
from catia_menu_id import win32_mem as win32_mod  # noqa: E402


# ---------------------------------------------------------------------------
# 1. Win32 memory helpers
# ---------------------------------------------------------------------------


class TestWin32MemHelpers(unittest.TestCase):
    def _reader(self) -> win32_mod.BufferMemoryReader:
        region = bytearray(64)
        region[0:8] = b"\x01\x02\x03\x04\x05\x06\x07\x08"
        region[16:24] = struct.pack("<Q", 0x1122334455667788)
        region[24:28] = struct.pack("<i", -12345)
        region[32:45] = b"Hello\x00World!!"
        return win32_mod.BufferMemoryReader({0x20000: bytes(region)})

    def test_read_bytes_and_bounds(self) -> None:
        reader = self._reader()
        self.assertEqual(reader.read_bytes(0x20000, 4), b"\x01\x02\x03\x04")
        self.assertEqual(reader.read_bytes(0x20000 + 2, 3), b"\x03\x04\x05")
        self.assertEqual(reader.read_bytes(0x20000, 0), b"")
        self.assertIsNone(reader.read_bytes(0x20000, -1))
        self.assertIsNone(reader.read_bytes(0x20000, 65))
        self.assertIsNone(reader.read_bytes(0x10000, 4))
        self.assertIsNone(reader.read_bytes(None, 4))  # type: ignore[arg-type]

    def test_integer_reads(self) -> None:
        reader = self._reader()
        self.assertEqual(reader.read_u64(0x20000 + 16), 0x1122334455667788)
        self.assertEqual(reader.read_i32(0x20000 + 24), -12345)
        self.assertEqual(reader.read_u64(0x20000 + 60), 0)
        self.assertEqual(reader.read_i32(0x99999), 0)

    def test_read_cstr(self) -> None:
        reader = self._reader()
        self.assertEqual(reader.read_cstr(0x20000 + 32), "Hello")
        self.assertEqual(reader.read_cstr(0x20000 + 32, max_len=0), "")
        self.assertEqual(reader.read_cstr(0), "")
        self.assertEqual(reader.read_cstr(-5), "")
        self.assertEqual(reader.read_cstr(0x99999), "")

    def test_read_cstr_per_byte_fallback(self) -> None:
        # Region is shorter than max_len, so read_bytes(addr, max_len) fails and
        # read_cstr falls back to one-byte reads until the NUL terminator.
        reader = win32_mod.BufferMemoryReader({0x30000: b"Hi\x00xxxx"})
        self.assertEqual(reader.read_cstr(0x30000, max_len=256), "Hi")

    def test_read_utf16(self) -> None:
        text = "打开O\u4ef6"
        payload = text.encode("utf-16-le") + b"\x00\x00"
        reader = win32_mod.BufferMemoryReader({0x40000: payload})
        self.assertEqual(reader.read_utf16(0x40000, len(text) + 1), text)
        self.assertEqual(reader.read_utf16(0x40000, 0), "")
        self.assertEqual(reader.read_utf16(0x40000, 10000), "")
        self.assertEqual(reader.read_utf16(0x99999, 3), "")

    def test_is_valid_ptr(self) -> None:
        is_valid = win32_mod.BufferMemoryReader.is_valid_ptr
        self.assertTrue(is_valid(0x10000))
        self.assertTrue(is_valid(0x7FF000000000))
        self.assertFalse(is_valid(0))
        self.assertFalse(is_valid(0xFFFF))
        self.assertFalse(is_valid(0x7FFFFFFFFFFF))
        self.assertFalse(is_valid(True))
        self.assertFalse(is_valid("0x10000"))  # type: ignore[arg-type]
        self.assertFalse(is_valid(None))  # type: ignore[arg-type]

    def test_missing_and_unmapped_fallbacks(self) -> None:
        reader = win32_mod.BufferMemoryReader()
        self.assertIsNone(reader.read_bytes(0x50000, 8))
        self.assertEqual(reader.read_u64(0x50000), 0)
        self.assertEqual(reader.read_i32(0x50000), 0)
        self.assertEqual(reader.read_cstr(0x50000), "")
        self.assertEqual(reader.read_utf16(0x50000, 4), "")

    def test_format_menu_item_type(self) -> None:
        fmt = win32_mod.format_menu_item_type
        self.assertEqual(fmt(0), "MFT_STRING")
        self.assertEqual(fmt(0x100), "MFT_OWNERDRAW")
        self.assertEqual(fmt(0x800), "MFT_SEPARATOR")
        self.assertEqual(fmt(0x900), "MFT_OWNERDRAW|MFT_SEPARATOR")
        self.assertEqual(fmt(None), "MFT_STRING")  # type: ignore[arg-type]

    def test_normalize_menu_label_basic(self) -> None:
        norm = win32_mod.normalize_menu_label
        self.assertEqual(norm("Open...\tCtrl+O"), "Open")
        self.assertEqual(norm("打开(&O)..."), "打开")
        self.assertEqual(norm("文件（&F）"), "文件")
        self.assertEqual(norm(""), "")
        self.assertEqual(norm("Open   File"), "Open File")

    def test_normalize_menu_label_ampersand_and_punctuation(self) -> None:
        norm = win32_mod.normalize_menu_label
        self.assertEqual(norm("Save && &Close"), "Save & Close")
        self.assertEqual(norm("Close (Ctrl+S)"), "Close")
        self.assertEqual(norm("Export (Alt+F4)"), "Export")
        self.assertEqual(norm("Label:"), "Label")
        self.assertEqual(norm("Label："), "Label")
        self.assertEqual(norm("More…"), "More")


# ---------------------------------------------------------------------------
# 2. PE ABI micro-decoders + profile resolution
# ---------------------------------------------------------------------------

_AF_HEADER_ACCESS_SYM = "?GetID@CATCommandHeader@@QEAAPEBDXZ"
_AF_ACCESS_NAME_SYM = "?GetName@CATCmdAccess@@QEBAAEBVCATString@@XZ"
_AF_SET_DIALOG_SYM = "?SetDialog@CATCmdStarterRepMenu@@UEAAXPEAVCATDialog@@@Z"

_DI0_L_DIALOG_NAME_SYM = "?GetName@l_CATDialog@@QEAAAEAVCATString@@XZ"
_DI0_L_DIALOG_TITLE_SYM = "?GetTitle@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ"
_DI0_L_DIALOG_HELP_SYM = "?GetHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ"
_DI0_L_DIALOG_SHORT_HELP_SYM = "?GetShortHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ"
_DI0_L_DIALOG_LONG_HELP_SYM = "?GetLongHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ"
_DI0_L_DIALOG_DIALOG_SYM = (
    "?SendNotification@l_CATDialog@@AEAAXPEAVCATNotification@@@Z"
)
_DI0_ITEM_UPDATE_SYM = "?update@l_CATDlgMenuItem@@MEAAXK@Z"
_DI0_SUBMENU_UPDATE_SYM = "?update@l_CATDlgSubMenu@@MEAAXK@Z"

_JS0G_USTR_LEN_SYM = "?GetLengthInChar@CATUnicodeString@@QEBAHXZ"
_JS0G_USTR_WPTR_SYM = "?ConvertToWChar@CATUnicodeString@@QEBAXPEAG@Z"
_JS0G_CB_DISPATCH_SYM = (
    "?DispatchCallbacks@CATCallbackManager@@QEAAXPEBDPEAVCATNotification@@PEAX@Z"
)
_JS0F_GET_CBMGR_SYM = (
    "?GetCallbackManager@CATCommand@@UEAAPEAVCATCallbackManager@@XZ"
)


class _FakePeImage:
    """Duck-typed PeImage exposing exports + code bytes for decode tests."""

    def __init__(self, code_by_symbol: dict[str, bytes]) -> None:
        self.exports: dict[str, int] = {}
        self._code: dict[int, bytes] = {}
        rva = 0x1000
        for symbol in sorted(code_by_symbol):
            self.exports[symbol] = rva
            self._code[rva] = bytes(code_by_symbol[symbol])
            rva += 0x100
        self.image_base = 0x7FF700000000
        self.size_of_image = 0x100000
        self.path = ""

    def read_bytes_at_rva(self, rva: int, size: int) -> bytes:
        data = self._code.get(int(rva))
        if data is None:
            return b""
        return data[: int(size)]


def _real_pattern_pe_images() -> tuple[_FakePeImage, _FakePeImage, _FakePeImage, _FakePeImage]:
    af = _FakePeImage(
        {
            _AF_HEADER_ACCESS_SYM: bytes.fromhex("488B81F0000000"),
            _AF_ACCESS_NAME_SYM: bytes.fromhex("488D8130000000"),
            _AF_SET_DIALOG_SYM: bytes.fromhex(
                "488D9140000000"
                "4883794000"
                "488B8960000000"
            ),
        }
    )
    di0 = _FakePeImage(
        {
            _DI0_L_DIALOG_NAME_SYM: bytes.fromhex("488D8138000000"),
            _DI0_L_DIALOG_TITLE_SYM: bytes.fromhex("488D8170000000"),
            _DI0_L_DIALOG_HELP_SYM: bytes.fromhex("488D8158010000"),
            _DI0_L_DIALOG_SHORT_HELP_SYM: bytes.fromhex("488D8160010000"),
            _DI0_L_DIALOG_LONG_HELP_SYM: bytes.fromhex("488D8168010000"),
            _DI0_L_DIALOG_DIALOG_SYM: bytes.fromhex("488B89A8010000"),
            _DI0_ITEM_UPDATE_SYM: bytes.fromhex("4C8DB300020000"),
            _DI0_SUBMENU_UPDATE_SYM: bytes.fromhex("4C8DB620020000"),
        }
    )
    js0g = _FakePeImage(
        {
            _JS0G_USTR_LEN_SYM: bytes.fromhex("8B403C"),
            _JS0G_USTR_WPTR_SYM: bytes.fromhex("8B483C488B8008000000"),
            _JS0G_CB_DISPATCH_SYM: bytes.fromhex("488B8120000000"),
        }
    )
    js0f = _FakePeImage(
        {_JS0F_GET_CBMGR_SYM: bytes.fromhex("488B8120000000488B8028000000")}
    )
    return di0, af, js0g, js0f


class TestPeAbi(unittest.TestCase):
    def test_decode_header_access_name(self) -> None:
        mod = pe_abi_mod
        self.assertEqual(mod._decode_header_to_access(bytes.fromhex("488B81F0000000")), 0xF0)
        self.assertEqual(mod._decode_access_to_name(bytes.fromhex("488D8130000000")), 0x30)
        self.assertIsNone(mod._decode_header_to_access(b"\x90" * 16))
        self.assertIsNone(mod._decode_header_to_access(None))
        self.assertIsNone(mod._decode_access_to_name(b"\x90" * 16))

    def test_decode_rep_to_dialog_and_header(self) -> None:
        mod = pe_abi_mod
        code = bytes.fromhex(
            "488D9140000000"
            "4883794000"
            "488B8960000000"
        )
        self.assertEqual(mod._decode_rep_to_dialog(code), 0x40)
        self.assertEqual(mod._decode_rep_to_header(code, 0x40), 0x60)
        self.assertIsNone(mod._decode_rep_to_header(code, 0x50))
        self.assertIsNone(mod._decode_rep_to_dialog(b"\x90" * 32))

    def test_decode_l_dialog_offsets(self) -> None:
        mod = pe_abi_mod
        self.assertEqual(mod._decode_lea_rax(bytes.fromhex("488D8138000000"), 24, {1}), 0x38)
        self.assertEqual(mod._decode_lea_rax(bytes.fromhex("488D8170000000"), 64, {1, 3}), 0x70)
        self.assertEqual(mod._decode_lea_rax(bytes.fromhex("488D8158010000"), 64, {1, 3}), 0x158)
        self.assertEqual(mod._decode_lea_rax(bytes.fromhex("488D8160010000"), 64, {1, 3}), 0x160)
        self.assertEqual(mod._decode_lea_rax(bytes.fromhex("488D8168010000"), 64, {1, 3}), 0x168)
        self.assertEqual(mod._decode_l_dialog_to_dialog(bytes.fromhex("488B89A8010000")), 0x1A8)
        self.assertIsNone(mod._decode_l_dialog_to_dialog(b"\x90" * 32))

    def test_decode_item_and_submenu_title(self) -> None:
        mod = pe_abi_mod
        self.assertEqual(mod._decode_l_item_to_menu_title(bytes.fromhex("4C8DB300020000")), 0x200)
        self.assertEqual(mod._decode_l_submenu_to_menu_title(bytes.fromhex("4C8DB620020000")), 0x220)
        self.assertIsNone(mod._decode_l_item_to_menu_title(b"\x90" * 32))
        self.assertIsNone(mod._decode_l_submenu_to_menu_title(b"\x90" * 32))

    def test_decode_ustr_and_callback_chain(self) -> None:
        mod = pe_abi_mod
        self.assertEqual(mod._decode_ustr_rep_to_len(bytes.fromhex("8B403C")), 0x3C)
        self.assertEqual(
            mod._decode_ustr_rep_to_wptr(bytes.fromhex("8B483C488B8008000000"), 0x3C),
            0x08,
        )
        self.assertEqual(mod._decode_cbmgr_to_list(bytes.fromhex("488B8120000000")), 0x20)
        self.assertEqual(
            mod._decode_get_callback_manager(
                bytes.fromhex("488B8120000000488B8028000000")
            ),
            (0x20, 0x28),
        )
        self.assertIsNone(mod._decode_ustr_rep_to_len(b"\x90" * 16))
        self.assertIsNone(mod._decode_cbmgr_to_list(b"\x90" * 16))
        self.assertEqual(mod._decode_get_callback_manager(None), (None, None))

    def test_decode_offsets_from_pe_real_patterns(self) -> None:
        di0, af, js0g, js0f = _real_pattern_pe_images()
        offsets, warnings = pe_abi_mod.decode_offsets_from_pe(di0, af, js0g, js0f)
        self.assertEqual(warnings, [])
        expected = {
            "header_to_access": 0xF0,
            "access_to_name": 0x30,
            "rep_to_dialog": 0x40,
            "rep_to_header": 0x60,
            "l_dialog_to_name": 0x38,
            "l_dialog_to_title": 0x70,
            "l_dialog_to_help": 0x158,
            "l_dialog_to_short_help": 0x160,
            "l_dialog_to_long_help": 0x168,
            "l_dialog_to_dialog": 0x1A8,
            "l_item_to_menu_title": 0x200,
            "l_submenu_to_menu_title": 0x220,
            "ustr_rep_to_wptr": 0x08,
            "ustr_rep_to_len": 0x3C,
            "cmd_to_data": 0x20,
            "data_to_cbmgr": 0x28,
            "cbmgr_to_list": 0x20,
        }
        for field, value in expected.items():
            self.assertEqual(getattr(offsets, field), value, field)
            self.assertEqual(offsets.sources[field], "decoded", field)
        self.assertEqual(
            sum(1 for v in offsets.sources.values() if v == "decoded"), 17
        )
        self.assertEqual(
            sum(1 for v in offsets.sources.values() if v == "fallback_b27"), 5
        )

    def test_decode_offsets_from_pe_garbage_fallback(self) -> None:
        garbage: dict[str, bytes] = {}
        for symbol in (
            _AF_HEADER_ACCESS_SYM,
            _AF_ACCESS_NAME_SYM,
            _AF_SET_DIALOG_SYM,
            _DI0_L_DIALOG_NAME_SYM,
            _DI0_L_DIALOG_TITLE_SYM,
            _DI0_L_DIALOG_HELP_SYM,
            _DI0_L_DIALOG_SHORT_HELP_SYM,
            _DI0_L_DIALOG_LONG_HELP_SYM,
            _DI0_L_DIALOG_DIALOG_SYM,
            _DI0_ITEM_UPDATE_SYM,
            _DI0_SUBMENU_UPDATE_SYM,
            _JS0G_USTR_LEN_SYM,
            _JS0G_USTR_WPTR_SYM,
            _JS0G_CB_DISPATCH_SYM,
            _JS0F_GET_CBMGR_SYM,
        ):
            garbage[symbol] = b"\x90" * 64
        di0, af, js0g, js0f = (
            _FakePeImage(garbage),
            _FakePeImage(garbage),
            _FakePeImage(garbage),
            _FakePeImage(garbage),
        )
        offsets, warnings = pe_abi_mod.decode_offsets_from_pe(di0, af, js0g, js0f)
        defaults = CatiaOffsets()
        self.assertTrue(warnings)
        decoded_fields = (
            "header_to_access",
            "access_to_name",
            "rep_to_dialog",
            "rep_to_header",
            "l_dialog_to_name",
            "l_dialog_to_title",
            "l_dialog_to_help",
            "l_dialog_to_short_help",
            "l_dialog_to_long_help",
            "l_dialog_to_dialog",
            "l_item_to_menu_title",
            "l_submenu_to_menu_title",
            "ustr_rep_to_wptr",
            "ustr_rep_to_len",
            "cmd_to_data",
            "data_to_cbmgr",
            "cbmgr_to_list",
        )
        for field in decoded_fields:
            self.assertEqual(getattr(offsets, field), getattr(defaults, field), field)
            self.assertEqual(offsets.sources[field], "fallback_b27", field)
        self.assertEqual(
            sum(1 for v in offsets.sources.values() if v == "fallback_b27"), 22
        )

    @unittest.skipUnless(
        os.path.isfile(
            r"C:\Program Files\Dassault Systemes\B27\win_b64\code\bin\DI0PANV2.dll"
        ),
        "CATIA V5R27 DI0PANV2.dll is not installed",
    )
    def test_build_profile_from_dir_real_b27(self) -> None:
        dll_path = (
            r"C:\Program Files\Dassault Systemes\B27\win_b64\code\bin\DI0PANV2.dll"
        )
        resolver = pe_abi_mod.PeAbiResolver()
        profile = resolver.build_profile_from_dir(os.path.dirname(dll_path))
        self.assertEqual(profile.warnings, [])
        sources = profile.offsets.sources
        self.assertEqual(
            sum(1 for v in sources.values() if v == "decoded"), 17, sources
        )
        self.assertEqual(
            sum(1 for v in sources.values() if v == "fallback_b27"), 5, sources
        )
        self.assertEqual(len(profile.l_item_vtables), 4)
        self.assertEqual(len(profile.l_submenu_vtables), 1)
        self.assertEqual(len(profile.rep_vtables), 5)
        offsets = profile.offsets
        self.assertEqual(offsets.header_to_access, 0xF0)
        self.assertEqual(offsets.access_to_name, 0x30)
        self.assertEqual(offsets.rep_to_dialog, 0x40)
        self.assertEqual(offsets.rep_to_header, 0x60)
        self.assertEqual(offsets.l_item_to_menu_title, 0x200)
        self.assertEqual(offsets.l_submenu_to_menu_title, 0x220)
        self.assertEqual(offsets.l_dialog_to_dialog, 0x1A8)
        self.assertEqual(offsets.cmd_to_data, 0x20)
        self.assertEqual(offsets.data_to_cbmgr, 0x28)
        self.assertEqual(offsets.ustr_rep_to_len, 0x3C)
        self.assertEqual(offsets.ustr_rep_to_wptr, 0x08)


# ---------------------------------------------------------------------------
# 3. Menu chain inspection with synthetic 64-bit CATIA object graphs
# ---------------------------------------------------------------------------

VT_ITEM = 0x7FF700001000
VT_SUB = 0x7FF700002000
VT_REP_BASE = 0x7FF700010000
CUSTOM_PLUGIN_BASE = 0x7FF800000000
VT_CUSTOM_PLUGIN = CUSTOM_PLUGIN_BASE + 0x1234

ITEM_CLASS = "??_7l_CATDlgPushItem@@6B@"
SUB_CLASS = "??_7l_CATDlgSubMenu@@6B@"

REP_CLASSES = (
    "??_7CATCmdStarterRepMenu@@6B@",
    "??_7CATCmdCheckRepMenu@@6B@",
    "??_7CATCmdRadioRepMenu@@6B@",
    "??_7CATFrmActivateRep@@6B@",
    "??_7CATCmdStarterRep@@6B@",
)

B27_DLL = r"C:\Program Files\Dassault Systemes\B27\win_b64\code\bin\DI0PANV2.dll"


class _GraphMemory:
    """Tiny bump allocator over independent read-only memory regions."""

    def __init__(self) -> None:
        self._cursor = 0x200000
        self._regions: dict[int, bytearray] = {}

    def alloc(self, size: int) -> int:
        base = (self._cursor + 0xF) & ~0xF
        size = max(int(size), 0x10)
        self._cursor = base + size
        self._regions[base] = bytearray(size)
        return base

    def _locate(self, addr: int, size: int) -> tuple[int, bytearray]:
        for base, buf in self._regions.items():
            if base <= addr and addr + size <= base + len(buf):
                return base, buf
        raise AssertionError(f"write outside region: 0x{addr:x}+{size}")

    def write(self, addr: int, data: bytes) -> None:
        base, buf = self._locate(addr, len(data))
        off = addr - base
        buf[off : off + len(data)] = data

    def write_u64(self, addr: int, value: int) -> None:
        self.write(addr, struct.pack("<Q", int(value)))

    def write_i32(self, addr: int, value: int) -> None:
        self.write(addr, struct.pack("<i", int(value)))

    def alloc_cstr(self, text: str) -> int:
        raw = str(text).encode("utf-8") + b"\x00"
        addr = self.alloc(len(raw) + 8)
        self.write(addr, raw)
        return addr

    def alloc_unicode_string(self, text: str) -> int:
        off = CatiaOffsets()
        rep = self.alloc(0x60)
        raw = str(text).encode("utf-16-le") + b"\x00\x00"
        wptr = self.alloc(len(raw))
        self.write(wptr, raw)
        self.write_u64(rep + off.ustr_rep_to_wptr, wptr)
        self.write_i32(rep + off.ustr_rep_to_len, len(text))
        return rep

    def write_cat_string(self, field_addr: int, text: str) -> None:
        self.write_u64(field_addr, self.alloc_cstr(text))

    def write_unicode(self, field_addr: int, text: str) -> None:
        self.write_u64(field_addr, self.alloc_unicode_string(text))

    def build_reader(self) -> win32_mod.BufferMemoryReader:
        return win32_mod.BufferMemoryReader(
            {base: bytes(buf) for base, buf in self._regions.items()}
        )


def _build_graph(
    *,
    rep_vtable: int = VT_REP_BASE + 0x1000,
    rep_class: str = REP_CLASSES[0],
    item_vtable: int = VT_ITEM,
    item_class: str = ITEM_CLASS,
    item_offset: int = 0x200,
    backref_ok: bool = True,
    custom_vtable: int = 0,
    custom_module: ModuleSpan | None = None,
    header_id: str = "Cmd_FileOpen",
    title: str = "Open File",
    help_text: str = "Open an existing document",
    short_help: str = "Open file",
    long_help: str = "Opens an existing document file",
    starter_name: str = "FileOpenStarter",
) -> dict:
    """Construct a synthetic l_CATDialog -> CATDialog -> rep -> header graph."""
    off = CatiaOffsets()
    mem = _GraphMemory()

    item = mem.alloc(max(item_offset + 0x30, 0x240))
    mem.write_u64(item, item_vtable)
    dw_item_data = item + item_offset
    mem.write_unicode(dw_item_data, title)
    mem.write_cat_string(item + off.l_dialog_to_name, starter_name)
    mem.write_unicode(item + off.l_dialog_to_title, title)
    mem.write_unicode(item + off.l_dialog_to_help, help_text)
    mem.write_unicode(item + off.l_dialog_to_short_help, short_help)
    mem.write_unicode(item + off.l_dialog_to_long_help, long_help)

    dialog = mem.alloc(0x40)
    mem.write_u64(item + off.l_dialog_to_dialog, dialog)

    cmd_data = mem.alloc(0x40)
    mem.write_u64(dialog + off.cmd_to_data, cmd_data)

    cb_mgr = mem.alloc(0x40)
    mem.write_u64(cmd_data + off.data_to_cbmgr, cb_mgr)

    cb_list = mem.alloc(0x20)
    mem.write_u64(cb_mgr + off.cbmgr_to_list, cb_list)

    ptrs = mem.alloc(8)
    mem.write_u64(cb_list + off.cblist_to_ptrs, ptrs)
    mem.write_i32(cb_list + off.cblist_to_count, 1)

    entry = mem.alloc(0x40)
    mem.write_u64(ptrs, entry)
    event_ptr = mem.alloc_cstr("Activate")
    mem.write_u64(entry + off.cbentry_to_event, event_ptr)

    subscriber = mem.alloc(0x80)
    subscriber_vt = custom_vtable if custom_vtable else rep_vtable
    mem.write_u64(subscriber, subscriber_vt)
    mem.write_u64(entry + off.cbentry_to_subscriber, subscriber)
    mem.write_u64(entry + off.cbentry_to_client_data, 0x5678)

    backref_target = dialog if backref_ok else mem.alloc(0x40)
    mem.write_u64(subscriber + off.rep_to_dialog, backref_target)

    header = mem.alloc(0x100)
    access = mem.alloc(0x40)
    mem.write_u64(subscriber + off.rep_to_header, header)
    mem.write_u64(header + off.header_to_access, access)
    mem.write_cat_string(access + off.access_to_name, header_id)

    modules: dict[str, ModuleSpan] = {}
    if custom_module is not None:
        modules[custom_module.name.lower()] = custom_module

    l_item_vtables: dict[int, str] = {}
    if item_vtable != VT_SUB:
        l_item_vtables[item_vtable] = item_class
    l_submenu_vtables = {VT_SUB: SUB_CLASS}
    if custom_vtable:
        rep_vtables = {VT_REP_BASE: REP_CLASSES[4]}
    else:
        rep_vtables = {rep_vtable: rep_class}

    profile = AbiProfile(
        pid=0,
        offsets=off,
        modules=modules,
        l_item_vtables=l_item_vtables,
        l_submenu_vtables=l_submenu_vtables,
        rep_vtables=rep_vtables,
    )
    return {
        "reader": mem.build_reader(),
        "profile": profile,
        "dw_item_data": dw_item_data,
        "item": item,
        "dialog": dialog,
        "subscriber": subscriber,
        "header": header,
        "access": access,
    }


def _empty_profile() -> AbiProfile:
    return AbiProfile(
        pid=0,
        offsets=CatiaOffsets(),
        modules={},
        l_item_vtables={},
        l_submenu_vtables={},
        rep_vtables={},
    )


class _StaticResolver:
    def __init__(self, profile: AbiProfile) -> None:
        self.profile = profile

    def build_profile_for_pid(self, pid: int, modules=None) -> AbiProfile:
        return self.profile

    def resolve_runtime_symbol(self, profile: AbiProfile, addr: int) -> tuple[str, str]:
        return ("", f"0x{int(addr):x}")


class TestMenuChainInspector(unittest.TestCase):
    def setUp(self) -> None:
        self.inspector = menu_chain_mod.CatiaMenuChainInspector()

    def test_all_five_rep_classes_direct_id(self) -> None:
        for index, rep_class in enumerate(REP_CLASSES):
            with self.subTest(rep_class=rep_class):
                rep_vt = VT_REP_BASE + (index + 2) * 0x1000
                graph = _build_graph(rep_vtable=rep_vt, rep_class=rep_class)
                result = self.inspector.inspect_from_memory(
                    graph["reader"],
                    graph["profile"],
                    graph["dw_item_data"],
                    source="context_menu",
                )
                self.assertTrue(result.ok)
                self.assertEqual(result.tier, "tier0_direct_id")
                self.assertEqual(result.method, "direct_mem")
                self.assertEqual(result.header_id, "Cmd_FileOpen")
                self.assertEqual(result.rep_class, rep_class)
                self.assertEqual(result.l_item_class, ITEM_CLASS)
                self.assertEqual(result.title, "Open File")
                self.assertEqual(result.help_text, "Open an existing document")
                self.assertEqual(result.starter_name, "FileOpenStarter")
                self.assertEqual(result.rep_addr, graph["subscriber"])
                self.assertEqual(result.header_addr, graph["header"])
                self.assertEqual(result.dialog_addr, graph["dialog"])
                self.assertEqual(len(result.subscribers), 1)
                diag = result.subscribers[0]
                self.assertIsInstance(diag, SubscriberDiag)
                self.assertTrue(diag.matched_rep)
                self.assertTrue(diag.dialog_backref_ok)
                self.assertEqual(diag.event_name, "Activate")

    def test_reverse_vtable_anchoring_when_offset_drifts(self) -> None:
        graph = _build_graph(item_offset=0x218)
        self.assertNotEqual(graph["profile"].offsets.l_item_to_menu_title, 0x218)
        result = self.inspector.inspect_from_memory(
            graph["reader"], graph["profile"], graph["dw_item_data"]
        )
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "tier0_direct_id")
        self.assertEqual(result.method, "direct_mem")
        self.assertEqual(result.header_id, "Cmd_FileOpen")
        self.assertEqual(result.l_item_addr, graph["item"])
        self.assertEqual(result.l_item_class, ITEM_CLASS)
        self.assertEqual(graph["profile"].offsets.l_item_to_menu_title, 0x218)
        self.assertEqual(
            graph["profile"].offsets.sources["l_item_to_menu_title"], "anchored"
        )

    def test_submenu_anchors_and_extracts_title_and_starter(self) -> None:
        graph = _build_graph(
            item_vtable=VT_SUB,
            item_class=SUB_CLASS,
            item_offset=0x220,
        )
        result = self.inspector.inspect_from_memory(
            graph["reader"],
            graph["profile"],
            graph["dw_item_data"],
            is_submenu=True,
        )
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "submenu")
        self.assertEqual(result.method, "direct_mem")
        self.assertTrue(result.is_submenu)
        self.assertEqual(result.title, "Open File")
        self.assertEqual(result.starter_name, "FileOpenStarter")
        self.assertEqual(result.l_item_class, SUB_CLASS)
        self.assertEqual(result.l_item_addr, graph["item"])

    def test_separator_short_circuits(self) -> None:
        result = self.inspector.inspect_from_memory(
            win32_mod.BufferMemoryReader(),
            _empty_profile(),
            0,
            is_separator=True,
        )
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "separator")
        self.assertEqual(result.method, "direct_mem")

    def test_dialog_backref_mismatch_rejects_spoofed_rep(self) -> None:
        graph = _build_graph(backref_ok=False)
        result = self.inspector.inspect_from_memory(
            graph["reader"], graph["profile"], graph["dw_item_data"]
        )
        self.assertEqual(len(result.subscribers), 1)
        diag = result.subscribers[0]
        self.assertTrue(diag.matched_rep)
        self.assertFalse(diag.dialog_backref_ok)
        self.assertEqual(result.header_id, "")
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "tier1_mem_meta")
        self.assertEqual(result.method, "mem_meta_fallback")
        self.assertEqual(result.title, "Open File")

    def test_custom_subscriber_module_diag_degrades_to_tier1(self) -> None:
        plugin = ModuleSpan(
            name="CustomPlugin.dll",
            path="",
            base=CUSTOM_PLUGIN_BASE,
            size=0x100000,
        )
        graph = _build_graph(custom_vtable=VT_CUSTOM_PLUGIN, custom_module=plugin)
        result = self.inspector.inspect_from_memory(
            graph["reader"], graph["profile"], graph["dw_item_data"]
        )
        self.assertEqual(len(result.subscribers), 1)
        diag = result.subscribers[0]
        self.assertIsInstance(diag, SubscriberDiag)
        self.assertFalse(diag.matched_rep)
        self.assertEqual(diag.module_name, "CustomPlugin.dll")
        self.assertEqual(diag.symbol_name, "0x1234")
        self.assertEqual(result.header_id, "")
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "tier1_mem_meta")

    def test_tier2_win32_text_fallback(self) -> None:
        result = self.inspector.inspect_from_memory(
            win32_mod.BufferMemoryReader(),
            _empty_profile(),
            0,
            win32_text="Open File",
        )
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "tier2_ui")
        self.assertEqual(result.method, "win32_text")
        self.assertEqual(result.title, "Open File")

    def test_tier2_msaa_fallback(self) -> None:
        result = self.inspector.inspect_from_memory(
            win32_mod.BufferMemoryReader(),
            _empty_profile(),
            0,
            msaa_text="Open via MSAA",
        )
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "tier2_ui")
        self.assertEqual(result.method, "msaa")
        self.assertEqual(result.title, "Open via MSAA")

    def test_tier2_statusbar_help_fallback(self) -> None:
        result = self.inspector.inspect_from_memory(
            win32_mod.BufferMemoryReader(),
            _empty_profile(),
            0,
            statusbar_text="Help from statusbar",
        )
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "tier2_ui")
        self.assertEqual(result.method, "statusbar_help")
        self.assertEqual(result.help_text, "Help from statusbar")

    def test_all_empty_fails(self) -> None:
        result = self.inspector.inspect_from_memory(
            win32_mod.BufferMemoryReader(), _empty_profile(), 0
        )
        self.assertFalse(result.ok)
        self.assertEqual(result.tier, "failed")
        self.assertEqual(result.method, "none")

    def test_inspect_live_keyboard_hover_direct_id(self) -> None:
        graph = _build_graph()
        info = {
            "ftype": 0,
            "ftype_text": "MFT_STRING",
            "wid": 42,
            "hsubmenu": 0,
            "dw_item_data": graph["dw_item_data"],
            "text": "Open File",
            "is_ownerdraw": False,
            "is_separator": False,
            "is_submenu": False,
        }
        inspector = menu_chain_mod.CatiaMenuChainInspector(
            abi_resolver=_StaticResolver(graph["profile"]),
            reader_factory=lambda pid: graph["reader"],
        )
        with (
            mock.patch.object(
                menu_chain_mod, "read_menu_item_info", return_value=info
            ) as mock_info,
            mock.patch.object(
                menu_chain_mod, "read_menu_string", return_value="Open File"
            ),
            mock.patch.object(
                menu_chain_mod, "menu_item_from_point", return_value=1
            ) as mock_mifp,
            mock.patch.object(
                menu_chain_mod, "get_cursor_pos", return_value=(120, 340)
            ),
            mock.patch.object(
                menu_chain_mod,
                "read_msaa_at_point",
                return_value=("MSAA Open", "MSAA help"),
            ) as mock_msaa,
        ):
            result = inspector.inspect_live_menu_item(
                4242,
                menu_hwnd=0x2000,
                hmenu=0x1234,
                id_child=3,
                screen_x=None,
                screen_y=None,
                source="context_menu",
                workbench_id="PartDesignWorkbench",
                cso_type="CSO_Test",
            )
        mock_info.assert_called_once_with(0x1234, 2)
        mock_mifp.assert_not_called()
        mock_msaa.assert_not_called()
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "tier0_direct_id")
        self.assertEqual(result.method, "direct_mem")
        self.assertEqual(result.header_id, "Cmd_FileOpen")
        self.assertEqual(result.item_pos, 2)
        self.assertEqual(result.wid, 42)
        self.assertEqual(result.title, "Open File")
        self.assertEqual(result.source, "context_menu")
        self.assertEqual(result.workbench_id, "PartDesignWorkbench")
        self.assertEqual(result.cso_type, "CSO_Test")

    def test_inspect_live_access_denied_lazy_msaa_fallback(self) -> None:
        reader = win32_mod.BufferMemoryReader()
        reader.access_denied = True
        info = {
            "ftype": 0,
            "ftype_text": "MFT_STRING",
            "wid": 0,
            "hsubmenu": 0,
            "dw_item_data": 0,
            "text": "",
            "is_ownerdraw": False,
            "is_separator": False,
            "is_submenu": False,
        }
        inspector = menu_chain_mod.CatiaMenuChainInspector(
            abi_resolver=_StaticResolver(_empty_profile()),
            reader_factory=lambda pid: reader,
        )
        with (
            mock.patch.object(
                menu_chain_mod, "read_menu_item_info", return_value=info
            ),
            mock.patch.object(menu_chain_mod, "read_menu_string", return_value=""),
            mock.patch.object(
                menu_chain_mod, "get_cursor_pos", return_value=(120, 340)
            ),
            mock.patch.object(
                menu_chain_mod,
                "read_msaa_at_point",
                return_value=("Pin", "Pin help"),
            ) as mock_msaa,
        ):
            result = inspector.inspect_live_menu_item(
                4242,
                menu_hwnd=0x2000,
                hmenu=0x1234,
                item_pos=1,
                source="menubar",
            )
        mock_msaa.assert_called_once_with(120, 340)
        self.assertTrue(result.ok)
        self.assertEqual(result.tier, "tier2_ui")
        self.assertEqual(result.method, "msaa")
        self.assertEqual(result.title, "Pin")
        self.assertEqual(result.help_text, "Pin help")
        self.assertTrue(
            any("access denied" in line for line in result.trace), result.trace
        )


# ---------------------------------------------------------------------------
# 4. Catalog fallback resolver
# ---------------------------------------------------------------------------

_SCHEMA_SQL = """
CREATE TABLE commands (
  header_id TEXT PRIMARY KEY,
  title_en TEXT NOT NULL DEFAULT '',
  title_zh TEXT NOT NULL DEFAULT '',
  short_help_en TEXT NOT NULL DEFAULT '',
  short_help_zh TEXT NOT NULL DEFAULT '',
  icon_name TEXT NOT NULL DEFAULT '',
  icon_dir_id INTEGER NOT NULL DEFAULT 0,
  icon_file TEXT NOT NULL DEFAULT '',
  workbench_id TEXT NOT NULL DEFAULT '',
  accelerator TEXT NOT NULL DEFAULT '',
  source_layer TEXT NOT NULL DEFAULT '',
  source_file TEXT NOT NULL DEFAULT '',
  source_dir_id INTEGER NOT NULL DEFAULT 0,
  source_file_name TEXT NOT NULL DEFAULT '',
  confidence REAL NOT NULL DEFAULT 0.0
);
CREATE TABLE command_aliases (
  header_id TEXT NOT NULL,
  alias TEXT NOT NULL,
  PRIMARY KEY (header_id, alias),
  FOREIGN KEY (header_id) REFERENCES commands(header_id) ON DELETE CASCADE
);
"""


class TestCatalogFallback(unittest.TestCase):
    def setUp(self) -> None:
        self.conn = sqlite3.connect(":memory:")
        self.conn.executescript(_SCHEMA_SQL)
        self.resolver = catalog_mod.CatalogFallbackResolver.from_connection(
            self.conn
        )
        self.addCleanup(self.conn.close)

    def _insert_command(
        self,
        header_id: str,
        *,
        title_zh: str = "",
        title_en: str = "",
        short_help_zh: str = "",
        short_help_en: str = "",
        workbench_id: str = "",
        source_layer: str = "catalog",
        confidence: float = 0.0,
    ) -> None:
        self.conn.execute(
            "INSERT INTO commands ("
            "header_id, title_zh, title_en, short_help_zh, short_help_en, "
            "workbench_id, source_layer, confidence"
            ") VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            (
                header_id,
                title_zh,
                title_en,
                short_help_zh,
                short_help_en,
                workbench_id,
                source_layer,
                confidence,
            ),
        )

    def _insert_alias(self, header_id: str, alias: str) -> None:
        self.conn.execute(
            "INSERT INTO command_aliases (header_id, alias) VALUES (?, ?)",
            (header_id, alias),
        )

    def test_tier0_known_header_id_attaches_hit(self) -> None:
        self._insert_command(
            "CATCmd_Open",
            title_zh="打开",
            title_en="Open",
            short_help_zh="打开文档",
            short_help_en="Open document",
            workbench_id="PartDesignWorkbench",
            source_layer="builtin",
            confidence=0.8,
        )
        result = MenuInspectResult(
            ok=True,
            tier="tier0_direct_id",
            method="direct_mem",
            header_id="CATCmd_Open",
        )
        out = self.resolver.enrich_or_resolve(result)
        self.assertIs(out, result)
        self.assertEqual(len(out.candidates), 1)
        hit = out.candidates[0]
        self.assertIsInstance(hit, CandidateHit)
        self.assertEqual(hit.header_id, "CATCmd_Open")
        self.assertEqual(hit.match_reason, "header_id_exact")
        self.assertEqual(hit.score, 1000.0)
        self.assertEqual(hit.source_layer, "builtin")
        self.assertEqual(hit.title_zh, "打开")
        self.assertEqual(hit.title_en, "Open")
        self.assertEqual(hit.workbench_id, "PartDesignWorkbench")

    def test_tier0_unknown_header_id_preserved(self) -> None:
        self._insert_command("CATCmd_Open", title_zh="打开")
        result = MenuInspectResult(
            ok=True,
            tier="tier0_direct_id",
            method="direct_mem",
            header_id="Custom_Unknown_999",
        )
        out = self.resolver.enrich_or_resolve(result)
        self.assertIs(out, result)
        self.assertEqual(out.header_id, "Custom_Unknown_999")
        self.assertEqual(out.candidates, [])

    def test_tier1_homonym_disambiguated_by_help_text(self) -> None:
        self._insert_command(
            "CATCmd_FileOpen",
            title_zh="打开...",
            short_help_zh="打开已存在的文档",
            workbench_id="PartDesignWorkbench",
            confidence=0.5,
        )
        self._insert_command(
            "CATCmd_AssemblyOpen",
            title_zh="打开...",
            short_help_zh="打开装配体",
            workbench_id="AssemblyWorkbench",
            confidence=0.5,
        )
        result = MenuInspectResult(
            ok=True,
            tier="tier1_mem_meta",
            method="mem_meta_fallback",
            title="打开",
            help_text="打开已存在的文档",
        )
        out = self.resolver.enrich_or_resolve(result)
        self.assertGreaterEqual(len(out.candidates), 1)
        top = out.candidates[0]
        self.assertEqual(top.header_id, "CATCmd_FileOpen")
        self.assertEqual(top.match_reason, "title_exact+help_exact")
        self.assertIn("CATCmd_AssemblyOpen", [c.header_id for c in out.candidates])

    def test_tier1_homonym_disambiguated_by_short_help(self) -> None:
        self._insert_command(
            "CATCmd_FileOpen",
            title_zh="打开...",
            short_help_zh="打开已存在的文档",
            confidence=0.5,
        )
        self._insert_command(
            "CATCmd_AssemblyOpen",
            title_zh="打开...",
            short_help_zh="打开装配体",
            confidence=0.5,
        )
        result = MenuInspectResult(
            ok=True,
            tier="tier1_mem_meta",
            method="mem_meta_fallback",
            title="打开",
            short_help="打开装配体",
        )
        out = self.resolver.enrich_or_resolve(result)
        top = out.candidates[0]
        self.assertEqual(top.header_id, "CATCmd_AssemblyOpen")
        self.assertEqual(top.match_reason, "title_exact+help_exact")

    def test_tier1_workbench_boost(self) -> None:
        self._insert_command(
            "CATCmd_Save_Part",
            title_zh="保存",
            workbench_id="PartDesignWorkbench",
        )
        self._insert_command(
            "CATCmd_Save_Asm",
            title_zh="保存",
            workbench_id="AssemblyWorkbench",
        )
        result = MenuInspectResult(
            ok=True,
            tier="tier1_mem_meta",
            method="mem_meta_fallback",
            title="保存",
            workbench_id="PartDesignWorkbench",
        )
        out = self.resolver.enrich_or_resolve(result)
        self.assertEqual(len(out.candidates), 2)
        self.assertEqual(out.candidates[0].header_id, "CATCmd_Save_Part")
        self.assertGreater(
            out.candidates[0].score, out.candidates[1].score
        )

    def test_tier1_nonempty_cso_type_accepted(self) -> None:
        self._insert_command(
            "CATCmd_Open", title_zh="打开", workbench_id="PartDesignWorkbench"
        )
        result = MenuInspectResult(
            ok=True,
            tier="tier1_mem_meta",
            method="mem_meta_fallback",
            title="打开",
            cso_type="CSO_Dialog",
        )
        out = self.resolver.enrich_or_resolve(result)
        self.assertEqual(out.cso_type, "CSO_Dialog")
        self.assertEqual(len(out.candidates), 1)
        self.assertEqual(out.candidates[0].header_id, "CATCmd_Open")
        direct = self.resolver.search_candidates(
            title="打开", cso_type="CSO_Test", workbench_id="Other"
        )
        self.assertEqual(len(direct), 1)
        self.assertEqual(direct[0].header_id, "CATCmd_Open")

    def test_tier1_starter_matches_header_id_and_alias(self) -> None:
        self._insert_command("CATCmd_SaveAs", title_zh="另存为...")
        self._insert_command("CATCmd_Save", title_zh="保存")
        self._insert_alias("CATCmd_SaveAs", "SaveAsAlias")

        by_header = self.resolver.enrich_or_resolve(
            MenuInspectResult(
                tier="tier1_mem_meta",
                starter_name="CATCmd_SaveAs",
            )
        )
        self.assertTrue(by_header.candidates)
        self.assertEqual(by_header.candidates[0].header_id, "CATCmd_SaveAs")
        self.assertEqual(by_header.candidates[0].match_reason, "starter_exact")
        self.assertEqual(by_header.header_id, "")
        self.assertEqual(by_header.tier, "tier1_mem_meta")

        by_alias = self.resolver.enrich_or_resolve(
            MenuInspectResult(
                tier="tier1_mem_meta",
                starter_name="SaveAsAlias",
            )
        )
        self.assertTrue(by_alias.candidates)
        self.assertEqual(by_alias.candidates[0].header_id, "CATCmd_SaveAs")
        self.assertEqual(by_alias.candidates[0].match_reason, "starter_exact")

    def test_tier1_preserves_empty_header_and_tier(self) -> None:
        self._insert_command("CATCmd_Save", title_zh="保存")
        result = MenuInspectResult(
            ok=True,
            tier="tier1_mem_meta",
            method="mem_meta_fallback",
            header_id="",
            title="保存",
        )
        out = self.resolver.enrich_or_resolve(result)
        self.assertEqual(out.header_id, "")
        self.assertEqual(out.tier, "tier1_mem_meta")
        self.assertTrue(out.candidates)
        self.assertEqual(out.candidates[0].header_id, "CATCmd_Save")

    def test_submenu_and_separator_unmodified(self) -> None:
        self._insert_command("CATCmd_Save", title_zh="保存")
        sentinel = [CandidateHit(header_id="Sentinel_Keep")]

        submenu = MenuInspectResult(
            ok=True,
            tier="submenu",
            method="direct_mem",
            is_submenu=True,
            title="保存",
            candidates=list(sentinel),
        )
        out_sub = self.resolver.enrich_or_resolve(submenu)
        self.assertIs(out_sub, submenu)
        self.assertEqual(
            [c.header_id for c in out_sub.candidates], ["Sentinel_Keep"]
        )

        separator = MenuInspectResult(
            ok=True,
            tier="separator",
            method="direct_mem",
            is_separator=True,
            title="保存",
            candidates=list(sentinel),
        )
        out_sep = self.resolver.enrich_or_resolve(separator)
        self.assertIs(out_sep, separator)
        self.assertEqual(
            [c.header_id for c in out_sep.candidates], ["Sentinel_Keep"]
        )


# ---------------------------------------------------------------------------
# 5. Hook monitor (mocked; installs no OS hooks)
# ---------------------------------------------------------------------------


class _StubInspector:
    def __init__(self, result: MenuInspectResult | None = None) -> None:
        self.result = result or MenuInspectResult(
            ok=True,
            tier="tier2_ui",
            method="win32_text",
            title="Open",
        )
        self.calls: list[tuple[tuple, dict]] = []

    def inspect_live_menu_item(self, *args, **kwargs):
        self.calls.append((args, kwargs))
        return self.result


class TestHookMonitor(unittest.TestCase):
    def _make_monitor(
        self,
        inspector: _StubInspector | None = None,
        events: list | None = None,
    ) -> hook_mod.CatiaMenuMonitor:
        inspector = inspector or _StubInspector()
        if events is None:
            events = []
        monitor = hook_mod.CatiaMenuMonitor(
            inspector,  # type: ignore[arg-type]
            None,
            on_event=lambda name, result: events.append((name, result)),
            capture_hover=False,
            snapshot_retention_ms=60000,
        )
        monitor._root_hwnd = 0x1000
        return monitor

    def test_classify_menu_source_window_boundaries(self) -> None:
        classify = hook_mod.classify_menu_source
        self.assertEqual(classify(1000, 1500), "context_menu")
        self.assertEqual(classify(1000, 1650), "context_menu")
        self.assertEqual(classify(1000, 1651), "menubar")
        self.assertEqual(classify(0, 1500), "menubar")
        self.assertEqual(classify(2000, 1500), "menubar")
        self.assertEqual(
            classify(1000, 1300, window_ms=300), "context_menu"
        )
        self.assertEqual(classify(1000, 1301, window_ms=300), "menubar")

    def test_kernel32_and_user32_exports(self) -> None:
        k32 = hook_mod._get_kernel32()
        self.assertIsNotNone(k32)
        self.assertTrue(hasattr(k32, "GetCurrentThreadId"))
        u32 = hook_mod._get_user32()
        self.assertIsNotNone(u32)
        self.assertFalse(hasattr(u32, "GetCurrentThreadId"))

    def test_hover_ignores_non_positive_id_child(self) -> None:
        inspector = _StubInspector()
        monitor = self._make_monitor(inspector)
        with (
            mock.patch.object(monitor, "_pid_for_hwnd", return_value=123),
            mock.patch.object(monitor, "_is_cnext_pid", return_value=True),
            mock.patch.object(monitor, "_window_class", return_value="#32768"),
            mock.patch.object(
                hook_mod, "get_window_rect", return_value=(0, 0, 100, 100)
            ),
        ):
            monitor._win_event_proc(
                None, hook_mod.EVENT_OBJECT_FOCUS, 0x3000, 0, 0, 0, 0
            )
            monitor._win_event_proc(
                None, hook_mod.EVENT_OBJECT_FOCUS, 0x3000, 0, -1, 0, 0
            )
            self.assertEqual(len(inspector.calls), 0)
            monitor._win_event_proc(
                None, hook_mod.EVENT_OBJECT_FOCUS, 0x3000, 0, 3, 0, 0
            )
            self.assertEqual(len(inspector.calls), 1)

    def test_hover_deduplicates_within_window(self) -> None:
        inspector = _StubInspector()
        monitor = self._make_monitor(inspector)
        with mock.patch.object(
            hook_mod, "get_window_rect", return_value=(0, 0, 100, 100)
        ):
            monitor._handle_hover_event(0x3000, 3, 123, 1000)
            monitor._handle_hover_event(0x3000, 3, 123, 1050)
            self.assertEqual(len(inspector.calls), 1)
            self.assertEqual(monitor.get_stats()["deduped_hovers"], 1)
            monitor._handle_hover_event(
                0x3000, 3, 123, 1000 + hook_mod.HOVER_DEDUPE_MS
            )
            monitor._handle_hover_event(
                0x3000, 4, 123, 1000 + hook_mod.HOVER_DEDUPE_MS + 10
            )
        self.assertEqual(len(inspector.calls), 3)
        self.assertEqual(monitor.get_stats()["deduped_hovers"], 1)

    def test_click_enter_dispatches_snapshot_without_window_from_point(
        self,
    ) -> None:
        result = MenuInspectResult(
            ok=True, tier="tier0_direct_id", method="direct_mem", header_id="ID_A"
        )
        events: list = []
        monitor = self._make_monitor(_StubInspector(result), events)
        monitor._last_snapshot = (hook_mod._now_ms(), result)
        with mock.patch.object(monitor, "_window_from_point") as mock_wfp:
            monitor._handle_click_event(enter=True)
        mock_wfp.assert_not_called()
        self.assertEqual(events, [("click", result)])
        self.assertEqual(monitor.get_stats()["enter_events"], 1)
        self.assertEqual(monitor.get_stats()["click_events"], 1)

    def test_click_cancel_outside_rect_emits_no_event(self) -> None:
        result = MenuInspectResult(
            ok=True, tier="tier2_ui", method="win32_text", title="Hovered"
        )
        events: list = []
        monitor = self._make_monitor(_StubInspector(result), events)
        now = hook_mod._now_ms()
        monitor._last_snapshot = (now, result)
        monitor._last_menu_rect = (now, (0, 0, 100, 100))
        monitor._click_pos = (500, 500)
        with (
            mock.patch.object(
                monitor, "_window_from_point", return_value=0x9999
            ) as mock_wfp,
            mock.patch.object(monitor, "_window_class", return_value="Notepad"),
        ):
            monitor._handle_click_event(enter=False)
        mock_wfp.assert_called_once_with(500, 500)
        self.assertEqual(events, [])
        self.assertEqual(monitor.get_stats()["click_events"], 0)

    def test_click_inside_fresh_rect_falls_back_to_snapshot(self) -> None:
        result = MenuInspectResult(
            ok=True, tier="tier1_mem_meta", method="mem_meta_fallback", title="Open"
        )
        events: list = []
        monitor = self._make_monitor(_StubInspector(result), events)
        now = hook_mod._now_ms()
        monitor._last_snapshot = (now, result)
        monitor._last_menu_rect = (now, (0, 0, 100, 100))
        monitor._click_pos = (50, 50)
        with (
            mock.patch.object(monitor, "_window_from_point", return_value=0x9999),
            mock.patch.object(monitor, "_window_class", return_value="Notepad"),
        ):
            monitor._handle_click_event(enter=False)
        self.assertEqual(events, [("click", result)])
        self.assertEqual(monitor.get_stats()["click_events"], 1)


# ---------------------------------------------------------------------------
# 6. CLI reporting
# ---------------------------------------------------------------------------


class TestCliReporting(unittest.TestCase):
    def test_format_event_line_tier0_header_id(self) -> None:
        result = MenuInspectResult(
            ok=True,
            tier="tier0_direct_id",
            method="direct_mem",
            header_id="CATCmd_Open",
            source="context_menu",
            title="Open",
            help_text="Open a document",
            l_item_class="l_CATDlgPushItem",
            rep_class="CATCmdStarterRepMenu",
            elapsed_ms=1.25,
        )
        line = cli_mod.format_event_line("click", result)
        self.assertIn("header=CATCmd_Open", line)
        self.assertNotIn("~top1=", line)
        self.assertIn("tier=tier0_direct_id", line)
        self.assertIn("title='Open'", line)
        self.assertIn("1.2ms", line)

    def test_format_event_line_tier1_candidates(self) -> None:
        result = MenuInspectResult(
            ok=True,
            tier="tier1_mem_meta",
            method="mem_meta_fallback",
            header_id="",
            source="menubar",
            title="Save",
            candidates=[CandidateHit(header_id="CATCmd_Save")],
        )
        line = cli_mod.format_event_line("hover", result)
        self.assertIn("~top1=CATCmd_Save", line)
        self.assertNotIn("header=", line)

    def test_format_event_line_tier2_no_candidates(self) -> None:
        result = MenuInspectResult(
            ok=True,
            tier="tier2_ui",
            method="win32_text",
            header_id="",
            source="menubar",
            title="Unknown",
        )
        line = cli_mod.format_event_line("hover", result)
        self.assertIn("~top1=?", line)
        self.assertNotIn("header=", line)

    def test_build_report_summary_counts(self) -> None:
        events = [
            {
                "action": "click",
                "tier": "tier0_direct_id",
                "header_id": "ID_Beta",
                "source": "context_menu",
                "is_ownerdraw": True,
                "subscribers": [
                    {
                        "matched_rep": True,
                        "module_name": "CATApplicationFrame.dll",
                        "symbol_name": "CATCmdStarterRepMenu",
                    },
                    {
                        "matched_rep": False,
                        "module_name": "CustomPlugin.dll",
                        "symbol_name": "0x1234",
                    },
                ],
            },
            {
                "action": "hover",
                "tier": "tier1_mem_meta",
                "header_id": "",
                "title": "Save",
                "source": "menubar",
                "subscribers": [
                    {
                        "matched_rep": False,
                        "module_name": "CustomPlugin.dll",
                        "symbol_name": "0x1234",
                    },
                ],
            },
            {
                "action": "click",
                "tier": "tier2_ui",
                "is_submenu": True,
                "source": "menubar",
                "is_ownerdraw": True,
            },
            {
                "action": "hover",
                "tier": "tier2_ui",
                "is_separator": True,
                "source": "context_menu",
            },
            {
                "action": "click",
                "tier": "tier0_direct_id",
                "header_id": "ID_Alpha",
                "source": "menubar",
            },
        ]
        report = cli_mod.build_report(
            events,
            started_at="2026-01-01T00:00:00+08:00",
            abi_profiles=[{"pid": 1, "warnings": []}],
            catalog_info={"available": True, "command_count": 2},
        )
        summary = report["summary"]
        expected = {
            "total_events": 5,
            "click_events": 3,
            "hover_events": 2,
            "context_menu_events": 2,
            "menubar_events": 3,
            "tier0_direct_id_hits": 2,
            "tier1_mem_meta_hits": 1,
            "tier2_ui_hits": 2,
            "submenu_events": 1,
            "separator_events": 1,
            "ownerdraw_count": 2,
            "unique_direct_ids": ["ID_Alpha", "ID_Beta"],
        }
        for key, value in expected.items():
            self.assertEqual(summary[key], value, key)
        self.assertEqual(
            summary["non_header_subscribers"],
            {"CustomPlugin.dll!0x1234": 2},
        )
        self.assertNotIn(
            "CATApplicationFrame.dll!CATCmdStarterRepMenu",
            summary["non_header_subscribers"],
        )
        self.assertEqual(report["meta"]["tool"], cli_mod.TOOL_NAME)
        self.assertEqual(len(report["events"]), 5)

    def test_build_report_non_header_subscribers_filtering(self) -> None:
        events = [
            {
                "action": "click",
                "tier": "tier0_direct_id",
                "header_id": "ID_Only",
                "source": "menubar",
                "subscribers": [
                    {
                        "matched_rep": True,
                        "module_name": "CATApplicationFrame.dll",
                        "symbol_name": "CATCmdStarterRepMenu",
                    },
                    {
                        "matched_rep": False,
                        "module_name": "PluginA.dll",
                        "symbol_name": "SubA",
                    },
                    {
                        "matched_rep": False,
                        "module_name": "PluginB.dll",
                        "symbol_name": "SubB",
                    },
                ],
            },
            {
                "action": "click",
                "tier": "tier1_mem_meta",
                "header_id": "",
                "source": "menubar",
                "subscribers": [
                    {
                        "matched_rep": False,
                        "module_name": "PluginA.dll",
                        "symbol_name": "SubA",
                    },
                ],
            },
        ]
        report = cli_mod.build_report(
            events,
            started_at="2026-01-01T00:00:00+08:00",
            abi_profiles=[],
            catalog_info={},
        )
        self.assertEqual(
            report["summary"]["non_header_subscribers"],
            {"PluginA.dll!SubA": 2, "PluginB.dll!SubB": 1},
        )

    def test_save_report_atomic_utf8_json(self) -> None:
        report = cli_mod.build_report(
            [
                {
                    "action": "click",
                    "tier": "tier2_ui",
                    "title": "打开文件",
                    "source": "menubar",
                }
            ],
            started_at="2026-01-01T00:00:00+08:00",
            abi_profiles=[{"pid": 1, "warnings": []}],
            catalog_info={"available": True, "command_count": 2},
        )
        with tempfile.TemporaryDirectory() as tmp:
            out_path = os.path.join(tmp, "nested", "report.json")
            saved = cli_mod.save_report(report, out_path)
            self.assertEqual(saved, out_path)
            self.assertTrue(os.path.isfile(out_path))
            raw = Path(out_path).read_bytes()
            self.assertFalse(raw.startswith(b"\xef\xbb\xbf"))
            text = raw.decode("utf-8")
            self.assertIn("打开文件", text)
            self.assertTrue(text.endswith("\n"))
            with open(out_path, "r", encoding="utf-8") as handle:
                loaded = json.load(handle)
            self.assertEqual(loaded, report)
            leftovers = [
                name
                for name in os.listdir(os.path.dirname(out_path))
                if ".tmp." in name
            ]
            self.assertEqual(leftovers, [])


if __name__ == "__main__":
    unittest.main()
