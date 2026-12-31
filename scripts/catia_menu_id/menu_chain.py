"""CATIA V5 #32768 menu item inspection pipeline (Tier 0 -> Tier 1 -> Tier 2)."""

from __future__ import annotations

import time

from . import (
    AbiProfile,
    CatiaOffsets,
    MenuInspectResult,
    SubscriberDiag,
)
from .pe_abi import PeAbiResolver
from .win32_mem import (
    BufferMemoryReader,
    MemoryReader,
    Win32MemoryReader,
    format_menu_item_type,
    get_cursor_pos,
    get_popup_hmenu,
    menu_item_from_point,
    normalize_menu_label,
    read_menu_item_info,
    read_menu_string,
    read_msaa_at_point,
    read_statusbar_text,
)

__all__ = ["CatiaMenuChainInspector"]


class CatiaMenuChainInspector:
    """Read-only extraction of CATIA V5 menu Command-IDs and metadata."""

    def __init__(
        self,
        abi_resolver: PeAbiResolver | None = None,
        reader_factory=None,
    ) -> None:
        self.abi_resolver = abi_resolver or PeAbiResolver()
        self.reader_factory = reader_factory

    # ------------------------------------------------------------------
    # CATIA string helpers
    # ------------------------------------------------------------------

    @staticmethod
    def read_cat_unicode_string(
        reader: MemoryReader, offsets: CatiaOffsets, ustr_addr: int
    ) -> str:
        if not reader.is_valid_ptr(ustr_addr):
            return ""
        rep = reader.read_u64(ustr_addr)
        if not reader.is_valid_ptr(rep):
            return ""
        length = reader.read_i32(rep + offsets.ustr_rep_to_len)
        if not (0 < length <= 512):
            return ""
        wptr = reader.read_u64(rep + offsets.ustr_rep_to_wptr)
        if not reader.is_valid_ptr(wptr):
            return ""
        return reader.read_utf16(wptr, length)

    @staticmethod
    def read_cat_string(reader: MemoryReader, cstr_addr: int) -> str:
        if not reader.is_valid_ptr(cstr_addr):
            return ""
        ptr = reader.read_u64(cstr_addr)
        if not reader.is_valid_ptr(ptr):
            return ""
        return reader.read_cstr(ptr, 256)

    @staticmethod
    def _valid_header_id(cid: str) -> bool:
        if not isinstance(cid, str) or len(cid) < 2:
            return False
        if not cid.isascii():
            return False
        return all(0x20 <= ord(ch) < 0x7F for ch in cid)

    @staticmethod
    def _module_name_for_addr(profile: AbiProfile, addr: int, default: str = "") -> str:
        for span in profile.modules.values():
            if span.contains(addr):
                return span.name
        return default

    # ------------------------------------------------------------------
    # Reverse vtable anchoring of l_CATDialog
    # ------------------------------------------------------------------

    def _anchor_l_item(
        self,
        reader: MemoryReader,
        profile: AbiProfile,
        dw_item_data: int,
        is_submenu: bool,
    ) -> tuple[int, str, bool]:
        offsets = profile.offsets
        if not reader.is_valid_ptr(dw_item_data):
            return (0, "", False)
        primary = (
            offsets.l_submenu_to_menu_title
            if is_submenu
            else offsets.l_item_to_menu_title
        )
        if isinstance(primary, int) and primary > 0:
            candidate = dw_item_data - primary
            if reader.is_valid_ptr(candidate):
                vt = reader.read_u64(candidate)
                if vt in profile.l_submenu_vtables:
                    return (candidate, profile.l_submenu_vtables[vt], True)
                if vt in profile.l_item_vtables:
                    return (candidate, profile.l_item_vtables[vt], False)

        for off in range(0x180, 0x288, 8):
            if off == primary:
                continue
            candidate = dw_item_data - off
            if not reader.is_valid_ptr(candidate):
                continue
            vt = reader.read_u64(candidate)
            if not vt:
                continue
            if vt in profile.l_submenu_vtables:
                offsets.l_submenu_to_menu_title = off
                offsets.sources["l_submenu_to_menu_title"] = "anchored"
                return (candidate, profile.l_submenu_vtables[vt], True)
            if vt in profile.l_item_vtables:
                offsets.l_item_to_menu_title = off
                offsets.sources["l_item_to_menu_title"] = "anchored"
                return (candidate, profile.l_item_vtables[vt], False)
        return (0, "", False)

    # ------------------------------------------------------------------
    # Pure memory pipeline
    # ------------------------------------------------------------------

    def inspect_from_memory(
        self,
        reader: MemoryReader,
        profile: AbiProfile,
        dw_item_data: int,
        is_separator: bool = False,
        is_submenu: bool = False,
        win32_text: str = "",
        msaa_text: str = "",
        statusbar_text: str = "",
        pid: int = 0,
        menu_hwnd: int = 0,
        hmenu: int = 0,
        item_pos: int = -1,
        wid: int = 0,
        ftype: int = 0,
        header_id: str = "",
        ftype_text: str | None = None,
        source: str = "unknown",
        workbench_id: str = "",
        cso_type: str = "",
        is_ownerdraw: bool = False,
    ) -> MenuInspectResult:
        started = time.perf_counter()
        try:
            dw_item_data = int(dw_item_data or 0)
        except (TypeError, ValueError):
            dw_item_data = 0
        result = MenuInspectResult(
            pid=int(pid or 0),
            menu_hwnd=int(menu_hwnd or 0),
            hmenu=int(hmenu or 0),
            item_pos=int(item_pos),
            wid=int(wid or 0),
            ftype=int(ftype or 0),
            ftype_text=(
                ftype_text if ftype_text is not None else format_menu_item_type(ftype)
            ),
            is_separator=bool(is_separator),
            is_submenu=bool(is_submenu),
            dw_item_data=dw_item_data,
            header_id=header_id or "",
        )
        result.source = source
        result.workbench_id = workbench_id
        result.cso_type = cso_type
        result.is_ownerdraw = bool(is_ownerdraw)
        result.statusbar_text = statusbar_text
        offsets = profile.offsets
        provided_header = bool(header_id)

        if is_separator:
            result.ok = True
            result.tier = "separator"
            result.method = "direct_mem"
            result.trace.append("separator item: no Command-ID lookup required")
            result.elapsed_ms = (time.perf_counter() - started) * 1000.0
            return result

        data_valid = reader.is_valid_ptr(dw_item_data)
        if data_valid:
            raw_title = self.read_cat_unicode_string(reader, offsets, dw_item_data)
            result.raw_menu_title = raw_title
            if raw_title:
                result.trace.append(f"raw_menu_title={raw_title!r}")
        else:
            result.trace.append(
                f"dw_item_data 0x{dw_item_data:x} is not a readable pointer"
            )

        l_item_addr = 0
        l_item_class = ""
        matched_submenu = False
        submenu_done = False

        if data_valid:
            l_item_addr, l_item_class, matched_submenu = self._anchor_l_item(
                reader, profile, dw_item_data, result.is_submenu
            )

        if l_item_addr:
            result.l_item_addr = l_item_addr
            result.l_item_class = l_item_class
            result.trace.append(
                f"anchored l_item @0x{l_item_addr:x} class={l_item_class} "
                f"(is_submenu={matched_submenu})"
            )
            result.starter_name = self.read_cat_string(
                reader, l_item_addr + offsets.l_dialog_to_name
            )
            title = self.read_cat_unicode_string(
                reader, offsets, l_item_addr + offsets.l_dialog_to_title
            )
            result.title = title or result.raw_menu_title
            result.help_text = self.read_cat_unicode_string(
                reader, offsets, l_item_addr + offsets.l_dialog_to_help
            )
            result.short_help = self.read_cat_unicode_string(
                reader, offsets, l_item_addr + offsets.l_dialog_to_short_help
            )
            result.long_help = self.read_cat_unicode_string(
                reader, offsets, l_item_addr + offsets.l_dialog_to_long_help
            )
            if result.is_submenu or matched_submenu:
                result.is_submenu = True
                result.ok = True
                result.tier = "submenu"
                result.method = "direct_mem"
                result.trace.append(
                    "submenu item: returning title/starter_name/help_text"
                )
                submenu_done = True
        else:
            result.trace.append("l_item anchoring failed (vtable not found)")

        if not submenu_done:
            if result.l_item_addr:
                dialog = reader.read_u64(
                    result.l_item_addr + offsets.l_dialog_to_dialog
                )
                result.dialog_addr = dialog
                if reader.is_valid_ptr(dialog):
                    cmd_data = reader.read_u64(dialog + offsets.cmd_to_data)
                    cb_mgr = 0
                    if reader.is_valid_ptr(cmd_data):
                        cb_mgr = reader.read_u64(cmd_data + offsets.data_to_cbmgr)
                    cb_list = 0
                    if reader.is_valid_ptr(cb_mgr):
                        cb_list = reader.read_u64(cb_mgr + offsets.cbmgr_to_list)
                    if reader.is_valid_ptr(cb_list):
                        ptrs = reader.read_u64(cb_list + offsets.cblist_to_ptrs)
                        count = reader.read_i32(cb_list + offsets.cblist_to_count)
                        if count < 0:
                            count = 0
                        if count > 32:
                            count = 32
                            result.trace.append(
                                "callback list count clamped to 32"
                            )
                        result.trace.append(
                            f"callback list @0x{cb_list:x} ptrs=0x{ptrs:x} count={count}"
                        )
                        if reader.is_valid_ptr(ptrs):
                            for i in range(count):
                                entry = reader.read_u64(ptrs + i * 8)
                                if not reader.is_valid_ptr(entry):
                                    result.trace.append(
                                        f"subscriber[{i}]: invalid entry 0x{entry:x}"
                                    )
                                    continue
                                event_ptr = reader.read_u64(
                                    entry + offsets.cbentry_to_event
                                )
                                event_name = (
                                    reader.read_cstr(event_ptr, 256)
                                    if reader.is_valid_ptr(event_ptr)
                                    else ""
                                )
                                subscriber = reader.read_u64(
                                    entry + offsets.cbentry_to_subscriber
                                )
                                client_data = reader.read_u64(
                                    entry + offsets.cbentry_to_client_data
                                )
                                vt = (
                                    reader.read_u64(subscriber)
                                    if reader.is_valid_ptr(subscriber)
                                    else 0
                                )
                                matched_rep = vt in profile.rep_vtables
                                if matched_rep:
                                    sym_name = profile.rep_vtables[vt]
                                    mod_name = self._module_name_for_addr(
                                        profile, vt, default="CATApplicationFrame.dll"
                                    )
                                elif vt:
                                    mod_name, sym_name = (
                                        self.abi_resolver.resolve_runtime_symbol(
                                            profile, vt
                                        )
                                    )
                                else:
                                    mod_name, sym_name = ("", "")
                                dialog_backref_ok = False
                                if matched_rep and reader.is_valid_ptr(subscriber):
                                    dialog_backref_ok = (
                                        reader.read_u64(
                                            subscriber + offsets.rep_to_dialog
                                        )
                                        == dialog
                                    )
                                result.subscribers.append(
                                    SubscriberDiag(
                                        index=i,
                                        entry_addr=entry,
                                        event_name=event_name,
                                        subscriber_addr=subscriber,
                                        vtable_addr=vt,
                                        module_name=mod_name,
                                        symbol_name=sym_name,
                                        matched_rep=matched_rep,
                                        dialog_backref_ok=dialog_backref_ok,
                                        client_data=client_data,
                                    )
                                )
                                result.trace.append(
                                    f"subscriber[{i}] event={event_name!r} "
                                    f"vt=0x{vt:x} {mod_name}!{sym_name} "
                                    f"matched_rep={matched_rep} "
                                    f"backref={dialog_backref_ok}"
                                )
                                if (
                                    matched_rep
                                    and dialog_backref_ok
                                    and result.header_id == ""
                                ):
                                    header = reader.read_u64(
                                        subscriber + offsets.rep_to_header
                                    )
                                    access = 0
                                    if reader.is_valid_ptr(header):
                                        access = reader.read_u64(
                                            header + offsets.header_to_access
                                        )
                                    cid = ""
                                    if reader.is_valid_ptr(access):
                                        cid = self.read_cat_string(
                                            reader, access + offsets.access_to_name
                                        ).strip()
                                    if self._valid_header_id(cid):
                                        result.header_id = cid
                                        result.rep_addr = subscriber
                                        result.rep_class = sym_name
                                        result.header_addr = header
                                        result.tier = "tier0_direct_id"
                                        result.method = "direct_mem"
                                        result.ok = True
                                        result.trace.append(
                                            f"tier0 header_id={cid!r} "
                                            f"rep={sym_name} header@0x{header:x}"
                                        )
                                    else:
                                        result.trace.append(
                                            f"tier0 candidate header id invalid: {cid!r}"
                                        )
                        else:
                            result.trace.append(
                                f"invalid callback entries ptr 0x{ptrs:x}"
                            )
                    else:
                        result.trace.append(
                            "callback list pointer invalid; skipping subscriber walk"
                        )
                elif dialog:
                    result.trace.append(
                        f"dialog pointer 0x{dialog:x} invalid; skipping subscriber walk"
                    )
                else:
                    result.trace.append(
                        "no dialog pointer anchored; skipping subscriber walk"
                    )

            if provided_header and result.tier != "tier0_direct_id":
                result.ok = True
                result.tier = "tier0_direct_id"
                result.method = "direct_mem"
                result.trace.append("using caller-supplied header_id")

            is_tier0 = result.tier == "tier0_direct_id" and result.ok
            if not is_tier0:
                if not result.title:
                    result.title = result.raw_menu_title
                if any(
                    (
                        result.title,
                        result.raw_menu_title,
                        result.help_text,
                        result.short_help,
                        result.starter_name,
                    )
                ):
                    result.ok = True
                    result.tier = "tier1_mem_meta"
                    result.method = "mem_meta_fallback"
                    result.trace.append("tier1 mem_meta_fallback")
                elif win32_text:
                    result.ok = True
                    result.tier = "tier2_ui"
                    result.method = "win32_text"
                    result.title = win32_text
                    result.trace.append("tier2 win32_text")
                elif msaa_text:
                    result.ok = True
                    result.tier = "tier2_ui"
                    result.method = "msaa"
                    result.title = msaa_text
                    result.trace.append("tier2 msaa")
                elif statusbar_text:
                    result.ok = True
                    result.tier = "tier2_ui"
                    result.method = "statusbar_help"
                    result.help_text = statusbar_text
                    result.trace.append("tier2 statusbar_help")
                else:
                    result.ok = False
                    result.tier = "failed"
                    result.method = "none"
                    result.trace.append("all extraction tiers failed")

        result.elapsed_ms = (time.perf_counter() - started) * 1000.0
        return result

    # ------------------------------------------------------------------
    # Live pipeline
    # ------------------------------------------------------------------

    def inspect_live_menu_item(
        self,
        pid: int,
        menu_hwnd: int = 0,
        item_pos: int = -1,
        hmenu: int = 0,
        root_hwnd: int = 0,
        hwnd: int = 0,
        x: int | None = None,
        y: int | None = None,
        screen_x: int | None = None,
        screen_y: int | None = None,
        source: str = "unknown",
        workbench_id: str = "",
        cso_type: str = "",
        id_child: int = 0,
        timeout_ms: int = 50,
    ) -> MenuInspectResult:
        started = time.perf_counter()
        notes: list[str] = []

        explicit_x = screen_x if screen_x is not None else x
        explicit_y = screen_y if screen_y is not None else y

        if not menu_hwnd and hwnd:
            menu_hwnd = int(hwnd)
        if not hmenu and menu_hwnd:
            hmenu = get_popup_hmenu(int(menu_hwnd), timeout_ms)
            if not hmenu:
                notes.append(
                    f"MN_GETHMENU failed for menu hwnd 0x{int(menu_hwnd):x}"
                )
        if item_pos < 0:
            if (
                explicit_x is not None
                and explicit_y is not None
                and menu_hwnd
                and hmenu
            ):
                item_pos = menu_item_from_point(
                    int(menu_hwnd), int(hmenu), int(explicit_x), int(explicit_y)
                )
                if item_pos < 0:
                    notes.append(
                        f"MenuItemFromPoint({explicit_x},{explicit_y}) returned -1"
                    )
            if item_pos < 0 and id_child > 0:
                item_pos = int(id_child) - 1
            if item_pos < 0 and menu_hwnd and hmenu:
                cx, cy = get_cursor_pos()
                item_pos = menu_item_from_point(
                    int(menu_hwnd), int(hmenu), int(cx), int(cy)
                )
                if item_pos < 0:
                    notes.append(f"MenuItemFromPoint({cx},{cy}) returned -1")

        px = explicit_x
        py = explicit_y
        if px is None or py is None:
            cx, cy = get_cursor_pos()
            if px is None:
                px = cx
            if py is None:
                py = cy

        info = None
        if hmenu and item_pos >= 0:
            info = read_menu_item_info(int(hmenu), int(item_pos))
            if info is None:
                notes.append(
                    f"GetMenuItemInfoW failed hmenu=0x{int(hmenu):x} pos={item_pos}"
                )

        raw_text = ""
        if hmenu and item_pos >= 0:
            raw_text = read_menu_string(int(hmenu), int(item_pos))
        win32_text = normalize_menu_label(raw_text) if raw_text else ""
        if not win32_text and info is not None:
            win32_text = normalize_menu_label(info.get("text", ""))

        dw_item_data = int(info.get("dw_item_data", 0) or 0) if info else 0
        wid = int(info.get("wid", 0) or 0) if info else 0
        ftype = int(info.get("ftype", 0) or 0) if info else 0
        is_ownerdraw = bool(info.get("is_ownerdraw", False)) if info else False
        is_separator = bool(info.get("is_separator", False)) if info else False
        is_submenu = bool(info.get("is_submenu", False)) if info else False

        statusbar_text = (
            read_statusbar_text(int(root_hwnd), timeout_ms) if root_hwnd else ""
        )

        reader: MemoryReader | None = None
        access_denied = False
        profile: AbiProfile | None = None
        if pid and int(pid) > 0:
            try:
                if self.reader_factory is not None:
                    reader = self.reader_factory(int(pid))
                else:
                    reader = Win32MemoryReader(int(pid))
                access_denied = bool(getattr(reader, "access_denied", False))
            except Exception as exc:
                notes.append(f"memory reader init failed: {exc}")
                reader = None
            try:
                profile = self.abi_resolver.build_profile_for_pid(int(pid))
            except Exception as exc:
                notes.append(f"ABI profile build failed: {exc}")
                profile = None
        else:
            notes.append(f"invalid pid {pid}; skipping memory extraction")

        if access_denied:
            notes.append("PROCESS_VM_READ access denied (target elevated?)")

        if reader is None:
            reader = BufferMemoryReader()
        if profile is None:
            profile = AbiProfile(
                pid=int(pid or 0),
                offsets=CatiaOffsets(),
                modules={},
                l_item_vtables={},
                l_submenu_vtables={},
                rep_vtables={},
            )

        try:
            result = self.inspect_from_memory(
                reader,
                profile,
                dw_item_data,
                is_separator=is_separator,
                is_submenu=is_submenu,
                win32_text=win32_text,
                msaa_text="",
                statusbar_text=statusbar_text,
                pid=int(pid or 0),
                menu_hwnd=int(menu_hwnd or 0),
                hmenu=int(hmenu or 0),
                item_pos=int(item_pos),
                wid=wid,
                ftype=ftype,
                source=source,
                workbench_id=workbench_id,
                cso_type=cso_type,
                is_ownerdraw=is_ownerdraw,
            )
        finally:
            try:
                reader.close()
            except Exception:
                pass

        lazy_msaa = result.tier == "failed" or (
            result.tier == "tier2_ui"
            and result.method == "statusbar_help"
            and not result.title
        )
        if lazy_msaa and px is not None and py is not None:
            msaa_name, msaa_desc = read_msaa_at_point(int(px), int(py))
            if msaa_name or msaa_desc:
                result.ok = True
                result.tier = "tier2_ui"
                result.method = "msaa"
                result.title = msaa_name or msaa_desc
                if msaa_desc and not result.help_text:
                    result.help_text = msaa_desc
                result.trace.append(
                    f"lazy tier2 msaa name={msaa_name!r} desc={msaa_desc!r}"
                )

        if notes:
            result.trace = notes + result.trace
        if access_denied and not result.ok:
            result.error = "PROCESS_VM_READ access denied (target elevated?)"
        result.elapsed_ms = (time.perf_counter() - started) * 1000.0
        return result
