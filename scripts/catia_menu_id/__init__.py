"""Shared data contract for the CATIA V5 #32768 menu Command-ID extractor.

Pure standard-library module.  Defines the dataclasses exchanged between the
memory reader, PE/ABI resolver and the menu chain inspector.
"""

from __future__ import annotations

from dataclasses import dataclass, field

__all__ = [
    "CatiaOffsets",
    "ModuleSpan",
    "AbiProfile",
    "SubscriberDiag",
    "CandidateHit",
    "MenuInspectResult",
]


@dataclass
class CatiaOffsets:
    """Byte offsets inside CATIA V5 command/menu/dialog objects (V5R27 x64)."""

    header_to_access: int = 0xF0
    access_to_name: int = 0x30
    rep_to_dialog: int = 0x40
    rep_to_header: int = 0x60
    l_dialog_to_name: int = 0x38
    l_dialog_to_title: int = 0x70
    l_dialog_to_help: int = 0x158
    l_dialog_to_short_help: int = 0x160
    l_dialog_to_long_help: int = 0x168
    l_dialog_to_dialog: int = 0x1A8
    l_item_to_menu_title: int = 0x200
    l_submenu_to_menu_title: int = 0x220
    ustr_rep_to_wptr: int = 0x08
    ustr_rep_to_len: int = 0x3C
    cmd_to_data: int = 0x20
    data_to_cbmgr: int = 0x28
    cbmgr_to_list: int = 0x20
    cblist_to_ptrs: int = 0x00
    cblist_to_count: int = 0x08
    cbentry_to_event: int = 0x08
    cbentry_to_subscriber: int = 0x18
    cbentry_to_client_data: int = 0x28
    # field_name -> "decoded" | "anchored" | "fallback_b27"
    sources: dict[str, str] = field(default_factory=dict)

    def to_dict(self) -> dict:
        return {
            "header_to_access": hex(self.header_to_access),
            "access_to_name": hex(self.access_to_name),
            "rep_to_dialog": hex(self.rep_to_dialog),
            "rep_to_header": hex(self.rep_to_header),
            "l_dialog_to_name": hex(self.l_dialog_to_name),
            "l_dialog_to_title": hex(self.l_dialog_to_title),
            "l_dialog_to_help": hex(self.l_dialog_to_help),
            "l_dialog_to_short_help": hex(self.l_dialog_to_short_help),
            "l_dialog_to_long_help": hex(self.l_dialog_to_long_help),
            "l_dialog_to_dialog": hex(self.l_dialog_to_dialog),
            "l_item_to_menu_title": hex(self.l_item_to_menu_title),
            "l_submenu_to_menu_title": hex(self.l_submenu_to_menu_title),
            "ustr_rep_to_wptr": hex(self.ustr_rep_to_wptr),
            "ustr_rep_to_len": hex(self.ustr_rep_to_len),
            "cmd_to_data": hex(self.cmd_to_data),
            "data_to_cbmgr": hex(self.data_to_cbmgr),
            "cbmgr_to_list": hex(self.cbmgr_to_list),
            "cblist_to_ptrs": hex(self.cblist_to_ptrs),
            "cblist_to_count": hex(self.cblist_to_count),
            "cbentry_to_event": hex(self.cbentry_to_event),
            "cbentry_to_subscriber": hex(self.cbentry_to_subscriber),
            "cbentry_to_client_data": hex(self.cbentry_to_client_data),
            "sources": dict(self.sources),
        }


@dataclass
class ModuleSpan:
    """Loaded module in a target process."""

    name: str
    path: str
    base: int
    size: int

    def contains(self, addr: int) -> bool:
        try:
            return self.size > 0 and self.base <= int(addr) < self.base + self.size
        except (TypeError, ValueError):
            return False

    def to_dict(self) -> dict:
        return {
            "name": self.name,
            "path": self.path,
            "base": hex(self.base),
            "size": self.size,
        }


@dataclass
class AbiProfile:
    """Resolved ABI layout + runtime vtable map for one target process."""

    pid: int
    offsets: CatiaOffsets
    modules: dict[str, ModuleSpan]
    l_item_vtables: dict[int, str]
    l_submenu_vtables: dict[int, str]
    rep_vtables: dict[int, str]
    warnings: list[str] = field(default_factory=list)

    def to_dict(self) -> dict:
        return {
            "pid": self.pid,
            "offsets": self.offsets.to_dict(),
            "modules": {k: v.to_dict() for k, v in self.modules.items()},
            "l_item_vtables": {hex(k): v for k, v in self.l_item_vtables.items()},
            "l_submenu_vtables": {hex(k): v for k, v in self.l_submenu_vtables.items()},
            "rep_vtables": {hex(k): v for k, v in self.rep_vtables.items()},
            "warnings": list(self.warnings),
        }


@dataclass
class SubscriberDiag:
    """One callback list entry attached to a CATIA menu item's dialog."""

    index: int
    entry_addr: int
    event_name: str
    subscriber_addr: int
    vtable_addr: int
    module_name: str
    symbol_name: str
    matched_rep: bool
    dialog_backref_ok: bool
    client_data: int

    def to_dict(self) -> dict:
        return {
            "index": self.index,
            "entry_addr": hex(self.entry_addr),
            "event_name": self.event_name,
            "subscriber_addr": hex(self.subscriber_addr),
            "vtable_addr": hex(self.vtable_addr),
            "module_name": self.module_name,
            "symbol_name": self.symbol_name,
            "matched_rep": self.matched_rep,
            "dialog_backref_ok": self.dialog_backref_ok,
            "client_data": hex(self.client_data),
        }


@dataclass
class CandidateHit:
    """Scored candidate produced by higher-level ID extraction strategies."""

    header_id: str
    title_zh: str = ""
    title_en: str = ""
    short_help_zh: str = ""
    short_help_en: str = ""
    workbench_id: str = ""
    score: float = 0.0
    match_reason: str = ""
    source_layer: str = ""

    def to_dict(self) -> dict:
        return {
            "header_id": self.header_id,
            "title_zh": self.title_zh,
            "title_en": self.title_en,
            "short_help_zh": self.short_help_zh,
            "short_help_en": self.short_help_en,
            "workbench_id": self.workbench_id,
            "score": self.score,
            "match_reason": self.match_reason,
            "source_layer": self.source_layer,
        }


@dataclass
class MenuInspectResult:
    """Complete extraction result for a single #32768 menu item."""

    ok: bool = False
    tier: str = "failed"
    method: str = "none"
    pid: int = 0
    menu_hwnd: int = 0
    hmenu: int = 0
    item_pos: int = -1
    wid: int = 0
    ftype: int = 0
    ftype_text: str = ""
    is_ownerdraw: bool = False
    is_submenu: bool = False
    is_separator: bool = False
    dw_item_data: int = 0
    header_id: str = ""
    starter_name: str = ""
    title: str = ""
    raw_menu_title: str = ""
    help_text: str = ""
    short_help: str = ""
    long_help: str = ""
    statusbar_text: str = ""
    source: str = "unknown"
    workbench_id: str = ""
    cso_type: str = ""
    l_item_addr: int = 0
    l_item_class: str = ""
    dialog_addr: int = 0
    rep_addr: int = 0
    rep_class: str = ""
    header_addr: int = 0
    subscribers: list[SubscriberDiag] = field(default_factory=list)
    candidates: list[CandidateHit] = field(default_factory=list)
    trace: list[str] = field(default_factory=list)
    error: str = ""
    elapsed_ms: float = 0.0

    def to_dict(self) -> dict:
        return {
            "ok": self.ok,
            "tier": self.tier,
            "method": self.method,
            "pid": self.pid,
            "menu_hwnd": self.menu_hwnd,
            "hmenu": self.hmenu,
            "item_pos": self.item_pos,
            "wid": self.wid,
            "ftype": self.ftype,
            "ftype_text": self.ftype_text,
            "is_ownerdraw": self.is_ownerdraw,
            "is_submenu": self.is_submenu,
            "is_separator": self.is_separator,
            "dw_item_data": self.dw_item_data,
            "header_id": self.header_id,
            "starter_name": self.starter_name,
            "title": self.title,
            "raw_menu_title": self.raw_menu_title,
            "help_text": self.help_text,
            "short_help": self.short_help,
            "long_help": self.long_help,
            "statusbar_text": self.statusbar_text,
            "source": self.source,
            "workbench_id": self.workbench_id,
            "cso_type": self.cso_type,
            "l_item_addr": self.l_item_addr,
            "l_item_class": self.l_item_class,
            "dialog_addr": self.dialog_addr,
            "rep_addr": self.rep_addr,
            "rep_class": self.rep_class,
            "header_addr": self.header_addr,
            "subscribers": [s.to_dict() for s in self.subscribers],
            "candidates": [c.to_dict() for c in self.candidates],
            "trace": list(self.trace),
            "error": self.error,
            "elapsed_ms": self.elapsed_ms,
        }
