"""Pure-stdlib PE32+ parser, CATIA ABI micro-decoders and runtime resolver."""

from __future__ import annotations

import os
import struct

from . import AbiProfile, CatiaOffsets, ModuleSpan

__all__ = [
    "PeImage",
    "DI0_ITEM_VTABLE_SYMBOLS",
    "DI0_SUBMENU_VTABLE_SYMBOLS",
    "AF_REP_VTABLE_SYMBOLS",
    "decode_offsets_from_pe",
    "PeAbiResolver",
]

DLL_NAMES = (
    "CATApplicationFrame.dll",
    "DI0PANV2.dll",
    "JS0GROUP.dll",
    "JS0FM.dll",
)

DI0_ITEM_VTABLE_SYMBOLS = (
    "??_7l_CATDlgPushItem@@6B@",
    "??_7l_CATDlgCheckItem@@6B@",
    "??_7l_CATDlgRadioItem@@6B@",
    "??_7l_CATDlgMenuItem@@6B@",
)

DI0_SUBMENU_VTABLE_SYMBOLS = ("??_7l_CATDlgSubMenu@@6B@",)

AF_REP_VTABLE_SYMBOLS = (
    "??_7CATCmdStarterRepMenu@@6B@",
    "??_7CATCmdCheckRepMenu@@6B@",
    "??_7CATCmdRadioRepMenu@@6B@",
    "??_7CATFrmActivateRep@@6B@",
    "??_7CATCmdStarterRep@@6B@",
)


class PeImage:
    """Minimal PE32+ parser (headers, sections, export directory)."""

    def __init__(self, data: bytes, path: str = "") -> None:
        self.data = bytes(data)
        self.path = path
        self.image_base = 0
        self.size_of_image = 0
        self.size_of_headers = 0
        self.is_pe32plus = False
        # (name, virtual_address, virtual_size, raw_pointer, raw_size)
        self.sections: list[tuple[str, int, int, int, int]] = []
        self.exports: dict[str, int] = {}
        self._rva_symbols: list[tuple[int, str]] = []
        self._parse()

    @classmethod
    def from_file(cls, path: str) -> "PeImage":
        with open(path, "rb") as fh:
            data = fh.read()
        return cls(data, path=path)

    @classmethod
    def from_bytes(cls, data: bytes) -> "PeImage":
        return cls(data)

    def _parse(self) -> None:
        d = self.data
        if len(d) < 0x40 or d[:2] != b"MZ":
            raise ValueError("missing DOS MZ header")
        e_lfanew = struct.unpack_from("<I", d, 0x3C)[0]
        if e_lfanew + 24 > len(d) or d[e_lfanew : e_lfanew + 4] != b"PE\x00\x00":
            raise ValueError("missing PE signature")
        coff = e_lfanew + 4
        (
            _machine,
            num_sections,
            _timestamp,
            _ptr_symtab,
            _num_symbols,
            opt_size,
            _characteristics,
        ) = struct.unpack_from("<HHIIIHH", d, coff)
        opt_off = coff + 20
        if opt_size < 112 or opt_off + opt_size > len(d):
            raise ValueError("truncated PE optional header")
        magic = struct.unpack_from("<H", d, opt_off)[0]
        if magic != 0x20B:
            raise ValueError(f"unsupported optional header magic 0x{magic:x} (expected PE32+ 0x20B)")
        self.is_pe32plus = True
        self.image_base = struct.unpack_from("<Q", d, opt_off + 24)[0]
        self.size_of_image = struct.unpack_from("<I", d, opt_off + 56)[0]
        self.size_of_headers = struct.unpack_from("<I", d, opt_off + 60)[0]
        num_rva = struct.unpack_from("<I", d, opt_off + 108)[0]

        export_rva = 0
        export_size = 0
        if num_rva > 0 and opt_size >= 120:
            export_rva, export_size = struct.unpack_from("<II", d, opt_off + 112)

        sec_off = opt_off + opt_size
        for idx in range(num_sections):
            off = sec_off + idx * 40
            if off + 40 > len(d):
                break
            raw_name = d[off : off + 8]
            name = raw_name.split(b"\x00", 1)[0].decode("ascii", errors="replace")
            vsize, va, raw_size, raw_ptr = struct.unpack_from("<IIII", d, off + 8)
            self.sections.append((name, int(va), int(vsize), int(raw_ptr), int(raw_size)))

        if export_rva and export_size:
            self._parse_exports(export_rva)

    def rva_to_offset(self, rva: int) -> int | None:
        try:
            rva = int(rva)
        except (TypeError, ValueError):
            return None
        if rva < 0:
            return None
        for _name, va, vsize, raw_ptr, raw_size in self.sections:
            span = max(vsize, raw_size)
            if va <= rva < va + span:
                delta = rva - va
                if delta < raw_size:
                    off = raw_ptr + delta
                    if 0 <= off < len(self.data):
                        return off
                return None
        if rva < self.size_of_headers and rva < len(self.data):
            return rva
        return None

    def read_bytes_at_rva(self, rva: int, size: int) -> bytes:
        if size is None or int(size) <= 0:
            return b""
        off = self.rva_to_offset(rva)
        if off is None:
            return b""
        return self.data[off : off + int(size)]

    def _read_cstr_rva(self, rva: int, max_len: int = 512) -> str:
        off = self.rva_to_offset(rva)
        if off is None:
            return ""
        raw = self.data[off : off + max_len]
        nul = raw.find(b"\x00")
        if nul != -1:
            raw = raw[:nul]
        return raw.decode("ascii", errors="replace")

    def _parse_exports(self, export_rva: int) -> None:
        ed = self.read_bytes_at_rva(export_rva, 40)
        if len(ed) < 40:
            return
        (
            _chars,
            _timestamp,
            _major,
            _minor,
            _name_rva,
            _base,
            num_funcs,
            num_names,
            funcs_rva,
            names_rva,
            ords_rva,
        ) = struct.unpack_from("<IIHHIIIIIII", ed, 0)
        if num_names <= 0 or num_names > 200000:
            return
        names_blob = self.read_bytes_at_rva(names_rva, num_names * 4)
        ords_blob = self.read_bytes_at_rva(ords_rva, num_names * 2)
        funcs_blob = self.read_bytes_at_rva(funcs_rva, num_funcs * 4)
        if len(names_blob) < num_names * 4 or len(ords_blob) < num_names * 2:
            return
        exports: dict[str, int] = {}
        for i in range(num_names):
            name_rva = struct.unpack_from("<I", names_blob, i * 4)[0]
            ordinal_index = struct.unpack_from("<H", ords_blob, i * 2)[0]
            if ordinal_index * 4 + 4 > len(funcs_blob):
                continue
            func_rva = struct.unpack_from("<I", funcs_blob, ordinal_index * 4)[0]
            if not func_rva:
                continue
            name = self._read_cstr_rva(name_rva)
            if name:
                exports[name] = int(func_rva)
        self.exports = exports
        self._rva_symbols = sorted(((rva, name) for name, rva in exports.items()), key=lambda x: (x[0], x[1]))

    def rva_to_symbol(self, rva: int) -> str | None:
        try:
            rva = int(rva)
        except (TypeError, ValueError):
            return None
        for sym_rva, name in self._rva_symbols:
            if sym_rva == rva:
                return name
            if sym_rva > rva:
                break
        return None

    def nearest_symbol(self, rva: int) -> tuple[str, int] | None:
        try:
            rva = int(rva)
        except (TypeError, ValueError):
            return None
        best: tuple[str, int] | None = None
        for sym_rva, name in self._rva_symbols:
            if sym_rva <= rva:
                best = (name, rva - sym_rva)
            else:
                break
        return best


# ---------------------------------------------------------------------------
# Micro-decoder helpers
# ---------------------------------------------------------------------------


def _find_disp(
    code: bytes | None,
    max_off: int | None,
    opcode: int,
    prefixes: tuple[int, ...],
    mods: tuple[int, ...],
    bases: set[int],
    regs: set[int] | None = None,
    start: int = 0,
) -> list[tuple[int, int, int]]:
    """Scan for [REX] opcode modrm [disp8|disp32] memory operands.

    Returns a list of ``(instruction_offset, displacement, instruction_len)``.
    Only low 3-bit base/reg values are matched (REX.B must be 0).
    """
    if not code:
        return []
    results: list[tuple[int, int, int]] = []
    limit = min(len(code), max_off if max_off is not None else len(code))
    i = max(0, int(start))
    while i + 2 < limit:
        if code[i] in prefixes and code[i + 1] == opcode:
            modrm = code[i + 2]
            mod = modrm >> 6
            reg = (modrm >> 3) & 7
            rm = modrm & 7
            if mod in mods and rm in bases and (regs is None or reg in regs):
                if mod == 1 and i + 4 <= limit:
                    disp = struct.unpack_from("<b", code, i + 3)[0]
                    results.append((i, int(disp), 4))
                elif mod == 2 and i + 7 <= limit:
                    disp = struct.unpack_from("<i", code, i + 3)[0]
                    results.append((i, int(disp), 7))
        i += 1
    return results


def _first_nonneg(hits: list[tuple[int, int, int]]) -> int | None:
    for _off, disp, _length in hits:
        if disp >= 0:
            return disp
    return None


def _func_code(pe: PeImage | None, symbol: str, max_len: int = 256) -> bytes | None:
    if pe is None:
        return None
    rva = pe.exports.get(symbol)
    if rva is None:
        return None
    data = pe.read_bytes_at_rva(rva, max_len)
    return data if data else None


def _decode_header_to_access(code: bytes | None) -> int | None:
    return _first_nonneg(
        _find_disp(code, 32, 0x8B, (0x48,), (1, 2), bases={1}, regs=None)
    )


def _decode_access_to_name(code: bytes | None) -> int | None:
    return _first_nonneg(
        _find_disp(code, 24, 0x8D, (0x48,), (1, 2), bases={1}, regs={0})
    )


def _decode_rep_to_dialog(code: bytes | None) -> int | None:
    return _first_nonneg(
        _find_disp(code, 64, 0x8D, (0x48,), (1, 2), bases={1}, regs={2})
    )


def _decode_rep_to_header(code: bytes | None, rep_to_dialog: int | None) -> int | None:
    if not code or rep_to_dialog is None:
        return None
    limit = min(len(code), 64)
    cmp_pos = None
    base_rm = None
    for i in range(0, max(0, limit - 5)):
        if code[i] == 0x48 and code[i + 1] == 0x83:
            modrm = code[i + 2]
            mod = modrm >> 6
            reg = (modrm >> 3) & 7
            rm = modrm & 7
            if mod == 1 and reg == 7:
                disp = struct.unpack_from("<b", code, i + 3)[0]
                imm = code[i + 4]
                if int(disp) == int(rep_to_dialog) and imm == 0:
                    cmp_pos = i + 5
                    base_rm = rm
                    break
    if cmp_pos is None or base_rm is None:
        return None
    hits = _find_disp(
        code, limit, 0x8B, (0x48,), (1, 2), bases={base_rm}, regs={1}, start=cmp_pos
    )
    return _first_nonneg(hits)


def _decode_lea_rax(code: bytes | None, max_off: int, bases: set[int]) -> int | None:
    return _first_nonneg(
        _find_disp(code, max_off, 0x8D, (0x48,), (1, 2), bases=bases, regs={0})
    )


def _decode_l_dialog_to_dialog(code: bytes | None) -> int | None:
    return _first_nonneg(
        _find_disp(code, 64, 0x8B, (0x48,), (1, 2), bases={1}, regs={1})
    )


def _find_pattern_disp32(
    code: bytes | None, patterns: tuple[bytes, ...], max_off: int = 256
) -> int | None:
    if not code:
        return None
    limit = min(len(code), max_off)
    best: tuple[int, int] | None = None
    for pattern in patterns:
        pos = code.find(pattern, 0, limit)
        if pos == -1 or pos + 7 > len(code):
            continue
        disp = struct.unpack_from("<i", code, pos + 3)[0]
        if best is None or pos < best[0]:
            best = (pos, int(disp))
    return best[1] if best is not None else None


def _decode_l_item_to_menu_title(code: bytes | None) -> int | None:
    return _find_pattern_disp32(
        code, (b"\x4c\x8d\xb3", b"\x48\x8d\x8b"), max_off=256
    )


def _decode_l_submenu_to_menu_title(code: bytes | None) -> int | None:
    return _find_pattern_disp32(
        code, (b"\x4c\x8d\xb6", b"\x48\x81\xc1"), max_off=256
    )


def _decode_ustr_rep_to_len(code: bytes | None) -> int | None:
    if not code:
        return None
    limit = min(len(code), 64)
    for i in range(0, max(0, limit - 2)):
        if code[i] != 0x8B:
            continue
        modrm = code[i + 1]
        mod = modrm >> 6
        reg = (modrm >> 3) & 7
        rm = modrm & 7
        if reg != 0 or rm != 0:
            continue
        if mod == 1 and i + 3 <= limit:
            disp = struct.unpack_from("<b", code, i + 2)[0]
            if disp >= 0:
                return int(disp)
        elif mod == 2 and i + 6 <= limit:
            disp = struct.unpack_from("<i", code, i + 2)[0]
            if disp >= 0:
                return int(disp)
    return None


def _decode_ustr_rep_to_wptr(code: bytes | None, len_off: int | None) -> int | None:
    if not code:
        return None
    limit = min(len(code), 128)
    search_start = 0
    if isinstance(len_off, int) and 0 <= len_off < 0x80:
        for i in range(0, max(0, limit - 3)):
            if (
                code[i] == 0x8B
                and code[i + 1] == 0x48
                and code[i + 2] == len_off
            ):
                search_start = i + 3
                break
            if (
                code[i] == 0x48
                and code[i + 1] == 0x8B
                and code[i + 2] == 0x48
                and code[i + 3] == len_off
            ):
                search_start = i + 4
                break
    hits = _find_disp(
        code, limit, 0x8B, (0x48,), (1, 2), bases={0}, regs={0}, start=search_start
    )
    value = _first_nonneg(hits)
    if value is None and search_start > 0:
        hits = _find_disp(code, limit, 0x8B, (0x48,), (1, 2), bases={0}, regs={0})
        value = _first_nonneg(hits)
    return value


def _decode_cbmgr_to_list(code: bytes | None) -> int | None:
    return _first_nonneg(
        _find_disp(code, 96, 0x8B, (0x48,), (1, 2), bases={1}, regs=None)
    )


def _decode_get_callback_manager(
    code: bytes | None,
) -> tuple[int | None, int | None]:
    if not code:
        return (None, None)
    hits1 = _find_disp(code, 64, 0x8B, (0x48,), (1, 2), bases={1}, regs={0})
    if not hits1:
        return (None, None)
    cmd_to_data = _first_nonneg(hits1)
    first_off, _disp, first_len = hits1[0]
    hits2 = _find_disp(
        code,
        64,
        0x8B,
        (0x48,),
        (1, 2),
        bases={0},
        regs={0},
        start=first_off + first_len,
    )
    data_to_cbmgr = _first_nonneg(hits2)
    return (cmd_to_data, data_to_cbmgr)


# ---------------------------------------------------------------------------
# Public offset decoder
# ---------------------------------------------------------------------------

_DECODED_FIELDS = (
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

_STRUCTURAL_FALLBACK_FIELDS = (
    "cblist_to_ptrs",
    "cblist_to_count",
    "cbentry_to_event",
    "cbentry_to_subscriber",
    "cbentry_to_client_data",
)


def decode_offsets_from_pe(
    di0_pe: PeImage | None,
    af_pe: PeImage | None,
    js0g_pe: PeImage | None,
    js0f_pe: PeImage | None,
) -> tuple[CatiaOffsets, list[str]]:
    offsets = CatiaOffsets()
    warnings: list[str] = []

    def code_for(
        pe: PeImage | None, dll_name: str, symbol: str, max_len: int = 256
    ) -> bytes | None:
        if pe is None:
            warnings.append(f"{dll_name}: PE image unavailable while decoding {symbol}")
            return None
        if symbol not in pe.exports:
            warnings.append(f"{dll_name}: exported symbol not found: {symbol}")
            return None
        data = _func_code(pe, symbol, max_len)
        if not data:
            warnings.append(
                f"{dll_name}: unable to read code for {symbol} at rva 0x{pe.exports[symbol]:x}"
            )
            return None
        return data

    def apply(field_name: str, value: int | None) -> None:
        if isinstance(value, int) and value >= 0:
            setattr(offsets, field_name, value)
            offsets.sources[field_name] = "decoded"
        else:
            offsets.sources[field_name] = "fallback_b27"
            warnings.append(
                f"{field_name}: could not decode from binary; "
                f"using CATIA V5R27 default 0x{getattr(offsets, field_name):x}"
            )

    # --- CATApplicationFrame.dll ------------------------------------------
    code = code_for(
        af_pe,
        "CATApplicationFrame.dll",
        "?GetID@CATCommandHeader@@QEAAPEBDXZ",
        32,
    )
    apply("header_to_access", _decode_header_to_access(code))

    code = code_for(
        af_pe,
        "CATApplicationFrame.dll",
        "?GetName@CATCmdAccess@@QEBAAEBVCATString@@XZ",
        24,
    )
    apply("access_to_name", _decode_access_to_name(code))

    code = code_for(
        af_pe,
        "CATApplicationFrame.dll",
        "?SetDialog@CATCmdStarterRepMenu@@UEAAXPEAVCATDialog@@@Z",
        64,
    )
    rep_dialog = _decode_rep_to_dialog(code)
    apply("rep_to_dialog", rep_dialog)
    apply("rep_to_header", _decode_rep_to_header(code, rep_dialog))

    # --- DI0PANV2.dll ------------------------------------------------------
    code = code_for(
        di0_pe,
        "DI0PANV2.dll",
        "?GetName@l_CATDialog@@QEAAAEAVCATString@@XZ",
        24,
    )
    apply("l_dialog_to_name", _decode_lea_rax(code, 24, {1}))

    code = code_for(
        di0_pe,
        "DI0PANV2.dll",
        "?GetTitle@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ",
        64,
    )
    apply("l_dialog_to_title", _decode_lea_rax(code, 64, {1, 3}))

    code = code_for(
        di0_pe,
        "DI0PANV2.dll",
        "?GetHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ",
        64,
    )
    apply("l_dialog_to_help", _decode_lea_rax(code, 64, {1, 3}))

    code = code_for(
        di0_pe,
        "DI0PANV2.dll",
        "?GetShortHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ",
        64,
    )
    apply("l_dialog_to_short_help", _decode_lea_rax(code, 64, {1, 3}))

    code = code_for(
        di0_pe,
        "DI0PANV2.dll",
        "?GetLongHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ",
        64,
    )
    apply("l_dialog_to_long_help", _decode_lea_rax(code, 64, {1, 3}))

    code = code_for(
        di0_pe,
        "DI0PANV2.dll",
        "?SendNotification@l_CATDialog@@AEAAXPEAVCATNotification@@@Z",
        64,
    )
    apply("l_dialog_to_dialog", _decode_l_dialog_to_dialog(code))

    code = code_for(
        di0_pe,
        "DI0PANV2.dll",
        "?update@l_CATDlgMenuItem@@MEAAXK@Z",
        256,
    )
    apply("l_item_to_menu_title", _decode_l_item_to_menu_title(code))

    code = code_for(
        di0_pe,
        "DI0PANV2.dll",
        "?update@l_CATDlgSubMenu@@MEAAXK@Z",
        256,
    )
    apply("l_submenu_to_menu_title", _decode_l_submenu_to_menu_title(code))

    # --- JS0GROUP.dll ------------------------------------------------------
    code = code_for(
        js0g_pe,
        "JS0GROUP.dll",
        "?GetLengthInChar@CATUnicodeString@@QEBAHXZ",
        64,
    )
    ustr_len = _decode_ustr_rep_to_len(code)
    apply("ustr_rep_to_len", ustr_len)

    code = code_for(
        js0g_pe,
        "JS0GROUP.dll",
        "?ConvertToWChar@CATUnicodeString@@QEBAXPEAG@Z",
        128,
    )
    apply("ustr_rep_to_wptr", _decode_ustr_rep_to_wptr(code, ustr_len))

    code = code_for(
        js0g_pe,
        "JS0GROUP.dll",
        "?DispatchCallbacks@CATCallbackManager@@QEAAXPEBDPEAVCATNotification@@PEAX@Z",
        96,
    )
    apply("cbmgr_to_list", _decode_cbmgr_to_list(code))

    # --- JS0FM.dll ---------------------------------------------------------
    code = code_for(
        js0f_pe,
        "JS0FM.dll",
        "?GetCallbackManager@CATCommand@@UEAAPEAVCATCallbackManager@@XZ",
        64,
    )
    cmd_to_data, data_to_cbmgr = _decode_get_callback_manager(code)
    apply("cmd_to_data", cmd_to_data)
    apply("data_to_cbmgr", data_to_cbmgr)

    for field_name in _STRUCTURAL_FALLBACK_FIELDS:
        offsets.sources[field_name] = "fallback_b27"

    return offsets, warnings


# ---------------------------------------------------------------------------
# Resolver
# ---------------------------------------------------------------------------


class PeAbiResolver:
    """Caches parsed PE images and per-pid ABI profiles."""

    def __init__(self) -> None:
        self._pe_cache: dict[str, PeImage | None] = {}
        self._profile_cache: dict[int, AbiProfile] = {}

    @staticmethod
    def _norm_path(path: str) -> str:
        return os.path.normcase(os.path.abspath(path))

    @staticmethod
    def _find_dll(bin_dir: str, dll_name: str) -> str | None:
        if not bin_dir:
            return None
        direct = os.path.join(bin_dir, dll_name)
        if os.path.isfile(direct):
            return direct
        try:
            for entry in os.listdir(bin_dir):
                if entry.lower() == dll_name.lower():
                    candidate = os.path.join(bin_dir, entry)
                    if os.path.isfile(candidate):
                        return candidate
        except OSError:
            return None
        return None

    def load_pe(self, path: str, warnings: list[str] | None = None) -> PeImage | None:
        if not path:
            return None
        key = self._norm_path(path)
        if key in self._pe_cache:
            cached = self._pe_cache[key]
            if cached is None and warnings is not None:
                warnings.append(f"failed to parse PE image: {path}")
            return cached
        try:
            pe = PeImage.from_file(path)
        except Exception as exc:
            self._pe_cache[key] = None
            if warnings is not None:
                warnings.append(f"failed to parse PE image {path}: {exc}")
            return None
        self._pe_cache[key] = pe
        return pe

    def clear_cache(self) -> None:
        self._pe_cache.clear()
        self._profile_cache.clear()

    def build_profile_from_dir(self, bin_dir: str, pid: int = 0) -> AbiProfile:
        warnings: list[str] = []
        pes: dict[str, PeImage | None] = {}
        paths: dict[str, str] = {}
        for dll in DLL_NAMES:
            path = self._find_dll(bin_dir, dll)
            if path is None:
                warnings.append(f"{dll}: not found in {bin_dir}")
                pes[dll] = None
            else:
                paths[dll] = path
                pes[dll] = self.load_pe(path, warnings)

        offsets, decode_warnings = decode_offsets_from_pe(
            pes.get("DI0PANV2.dll"),
            pes.get("CATApplicationFrame.dll"),
            pes.get("JS0GROUP.dll"),
            pes.get("JS0FM.dll"),
        )
        warnings.extend(decode_warnings)

        modules: dict[str, ModuleSpan] = {}
        for dll, pe in pes.items():
            if pe is None:
                continue
            modules[dll.lower()] = ModuleSpan(
                name=dll,
                path=paths.get(dll, ""),
                base=pe.image_base,
                size=pe.size_of_image,
            )

        profile = AbiProfile(
            pid=pid,
            offsets=offsets,
            modules=modules,
            l_item_vtables={},
            l_submenu_vtables={},
            rep_vtables={},
            warnings=warnings,
        )

        di0 = pes.get("DI0PANV2.dll")
        if di0 is not None:
            base = di0.image_base
            for sym in DI0_ITEM_VTABLE_SYMBOLS:
                rva = di0.exports.get(sym)
                if rva is None:
                    warnings.append(f"DI0PANV2.dll: vtable export not found: {sym}")
                else:
                    profile.l_item_vtables[base + rva] = sym
            for sym in DI0_SUBMENU_VTABLE_SYMBOLS:
                rva = di0.exports.get(sym)
                if rva is None:
                    warnings.append(f"DI0PANV2.dll: vtable export not found: {sym}")
                else:
                    profile.l_submenu_vtables[base + rva] = sym

        af = pes.get("CATApplicationFrame.dll")
        if af is not None:
            base = af.image_base
            for sym in AF_REP_VTABLE_SYMBOLS:
                rva = af.exports.get(sym)
                if rva is None:
                    warnings.append(
                        f"CATApplicationFrame.dll: vtable export not found: {sym}"
                    )
                else:
                    profile.rep_vtables[base + rva] = sym

        return profile

    @staticmethod
    def _find_module(
        modules: dict[str, ModuleSpan], dll_name: str
    ) -> ModuleSpan | None:
        span = modules.get(dll_name.lower())
        if span is not None:
            return span
        target = dll_name.lower()
        for key, value in modules.items():
            if key.lower() == target:
                return value
            if value.name.lower() == target:
                return value
        return None

    def build_profile_for_pid(
        self, pid: int, modules: dict[str, ModuleSpan] | None = None
    ) -> AbiProfile:
        if pid in self._profile_cache:
            return self._profile_cache[pid]
        warnings: list[str] = []
        if modules is None:
            try:
                from .win32_mem import Win32MemoryReader

                modules = Win32MemoryReader.enumerate_modules(pid)
            except Exception as exc:
                warnings.append(f"module enumeration failed for pid {pid}: {exc}")
                modules = {}
        modules = dict(modules)

        pes: dict[str, PeImage | None] = {}
        for dll in DLL_NAMES:
            span = self._find_module(modules, dll)
            if span is None or not span.path:
                warnings.append(f"{dll}: module not found for pid {pid}")
                pes[dll] = None
                continue
            pes[dll] = self.load_pe(span.path, warnings)

        offsets, decode_warnings = decode_offsets_from_pe(
            pes.get("DI0PANV2.dll"),
            pes.get("CATApplicationFrame.dll"),
            pes.get("JS0GROUP.dll"),
            pes.get("JS0FM.dll"),
        )
        warnings.extend(decode_warnings)

        profile = AbiProfile(
            pid=pid,
            offsets=offsets,
            modules=modules,
            l_item_vtables={},
            l_submenu_vtables={},
            rep_vtables={},
            warnings=warnings,
        )

        def add_vtables(
            dll_name: str, symbols: tuple[str, ...], target: dict[int, str]
        ) -> None:
            pe = pes.get(dll_name)
            if pe is None:
                return
            span = self._find_module(modules, dll_name)
            base = span.base if span is not None else pe.image_base
            for sym in symbols:
                rva = pe.exports.get(sym)
                if rva is None:
                    warnings.append(f"{dll_name}: vtable export not found: {sym}")
                else:
                    target[base + rva] = sym

        add_vtables("DI0PANV2.dll", DI0_ITEM_VTABLE_SYMBOLS, profile.l_item_vtables)
        add_vtables(
            "DI0PANV2.dll", DI0_SUBMENU_VTABLE_SYMBOLS, profile.l_submenu_vtables
        )
        add_vtables(
            "CATApplicationFrame.dll", AF_REP_VTABLE_SYMBOLS, profile.rep_vtables
        )

        if pid > 0:
            self._profile_cache[pid] = profile
        return profile

    def resolve_runtime_symbol(self, profile: AbiProfile, addr: int) -> tuple[str, str]:
        try:
            addr = int(addr or 0)
        except (TypeError, ValueError):
            addr = 0
        for span in profile.modules.values():
            if span.contains(addr):
                rva = addr - span.base
                pe = self.load_pe(span.path) if span.path else None
                if pe is not None:
                    exact = pe.rva_to_symbol(rva)
                    if exact:
                        return (span.name, exact)
                    nearest = pe.nearest_symbol(rva)
                    if nearest is not None:
                        symbol, delta = nearest
                        return (span.name, f"{symbol}+0x{delta:x}")
                return (span.name, f"0x{rva:x}")
        return ("", f"0x{addr:x}")
