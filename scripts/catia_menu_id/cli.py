#!/usr/bin/env python3
"""CLI and GUI front-ends for the CATIA V5 menu direct-ID inspector."""

from __future__ import annotations

import argparse
import datetime
import json
import os
import platform
import queue
import struct
import sys
from pathlib import Path
from typing import Any

from . import AbiProfile, MenuInspectResult
from .catalog_fallback import CatalogFallbackResolver
from .hook_monitor import CatiaMenuMonitor
from .menu_chain import CatiaMenuChainInspector
from .pe_abi import PeAbiResolver
from .win32_mem import Win32MemoryReader, list_cnext_pids

DEFAULT_OUT = "scratch/catia_menu_direct_id_report.json"
TOOL_NAME = "catia_menu_direct_id"

_CATIA_ROOTS = (
    r"C:\Program Files\Dassault Systemes",
    r"C:\Program Files (x86)\Dassault Systemes",
)


# ---------------------------------------------------------------------------
# Generic helpers
# ---------------------------------------------------------------------------


def _configure_stdio() -> None:
    for stream in (sys.stdout, sys.stderr):
        try:
            if hasattr(stream, "reconfigure"):
                stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass


def _now_iso() -> str:
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def _now_timestamp() -> str:
    now = datetime.datetime.now()
    return now.strftime("%Y-%m-%dT%H:%M:%S.") + f"{now.microsecond // 1000:03d}"


def _now_clock() -> str:
    return datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3]


def _lower(value: Any) -> str:
    if value is None:
        return ""
    return str(value).strip().lower()


def _pick(data: dict, names: tuple[str, ...], default: Any = None) -> Any:
    for name in names:
        if name in data and data[name] is not None:
            return data[name]
    return default


def _snippet(value: Any, limit: int = 48) -> str:
    text = "" if value is None else str(value)
    text = " ".join(text.split())
    if len(text) > limit:
        return text[: max(0, limit - 3)] + "..."
    return text


def _count_like(value: Any) -> int:
    if value is None:
        return 0
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, (int, float)):
        return int(value)
    if isinstance(value, (str, bytes)):
        return 0
    try:
        return len(value)
    except TypeError:
        return 0


def _object_to_dict(obj: Any) -> dict:
    if obj is None:
        return {}
    if isinstance(obj, dict):
        return dict(obj)
    to_dict = getattr(obj, "to_dict", None)
    if callable(to_dict):
        try:
            data = to_dict()
            if isinstance(data, dict):
                return data
        except Exception:
            pass
    try:
        return {
            key: value
            for key, value in vars(obj).items()
            if not key.startswith("_")
        }
    except TypeError:
        return {}


def _merge_abi_profiles_with_resolver(
    abi_profiles: Any, resolver: Any
) -> list[dict]:
    profiles: list[dict] = []
    for entry in abi_profiles or []:
        if isinstance(entry, dict):
            profiles.append(entry)
        else:
            converted = _object_to_dict(entry)
            if converted:
                profiles.append(converted)
    try:
        cache = getattr(resolver, "_profile_cache", None)
    except Exception:
        cache = None
    if not isinstance(cache, dict):
        return profiles
    seen_pids: set[int] = set()
    for entry in profiles:
        if not isinstance(entry, dict) or "pid" not in entry:
            continue
        try:
            seen_pids.add(int(entry.get("pid")))
        except (TypeError, ValueError):
            continue
    for pid, cached in list(cache.items()):
        try:
            pid_int = int(pid)
        except (TypeError, ValueError):
            continue
        if pid_int in seen_pids:
            continue
        data: dict = {}
        to_dict = getattr(cached, "to_dict", None)
        if callable(to_dict):
            try:
                converted = to_dict()
                if isinstance(converted, dict):
                    data = converted
            except Exception:
                data = {}
        if not data:
            data = _object_to_dict(cached)
        if not isinstance(data, dict) or not data:
            continue
        if "pid" not in data:
            data["pid"] = pid_int
        profiles.append(data)
        seen_pids.add(pid_int)
    return profiles


def _safe_cnext_pids() -> list[int]:
    try:
        pids = list_cnext_pids()
    except Exception:
        return []
    result: list[int] = []
    for pid in pids or []:
        try:
            result.append(int(pid))
        except Exception:
            continue
    return result


# ---------------------------------------------------------------------------
# CATIA bin directory discovery
# ---------------------------------------------------------------------------


def _has_di0panv2(directory: Path) -> bool:
    try:
        if not directory.is_dir():
            return False
        for entry in directory.iterdir():
            try:
                if entry.is_file() and entry.name.lower() == "di0panv2.dll":
                    return True
            except OSError:
                continue
    except OSError:
        return False
    return False


def _module_path(span: Any) -> str | None:
    if isinstance(span, (str, os.PathLike)):
        text = os.fspath(span)
        return text or None
    if isinstance(span, dict):
        for key in ("path", "full_path", "file_path", "filename", "image_path", "name"):
            value = span.get(key)
            if isinstance(value, (str, os.PathLike)) and str(value):
                text = os.fspath(value)
                if key == "name" and not any(sep in text for sep in ("/", "\\")):
                    continue
                return text
        return None
    for attr in ("path", "full_path", "file_path", "filename", "image_path"):
        try:
            value = getattr(span, attr, None)
        except Exception:
            value = None
        if isinstance(value, (str, os.PathLike)) and str(value):
            return os.fspath(value)
    try:
        name = getattr(span, "name", None)
    except Exception:
        name = None
    if isinstance(name, (str, os.PathLike)):
        text = os.fspath(name)
        if any(sep in text for sep in ("/", "\\")):
            return text
    return None


def discover_catia_bin_dir(explicit_dir: str | None = None) -> str | None:
    """Locate the CATIA ``win_b64/code/bin`` directory containing DI0PANV2.dll."""
    if explicit_dir:
        candidate = Path(explicit_dir)
        if _has_di0panv2(candidate):
            return str(candidate)

    for pid in _safe_cnext_pids():
        try:
            modules = Win32MemoryReader.enumerate_modules(pid)
        except Exception:
            continue
        if not modules:
            continue
        try:
            items = modules.items()
        except Exception:
            continue
        for key, span in items:
            key_text = key if isinstance(key, str) else ""
            path_text = _module_path(span)
            if not path_text and key_text and any(sep in key_text for sep in ("/", "\\")):
                path_text = key_text
            if not path_text:
                try:
                    name = getattr(span, "name", None)
                except Exception:
                    name = None
                if isinstance(name, str) and name.lower() == "di0panv2.dll":
                    path_text = name
            if not path_text:
                continue
            candidate_path = Path(path_text)
            if candidate_path.name.lower() != "di0panv2.dll":
                continue
            parent = candidate_path.parent
            if parent.is_dir():
                return str(parent)

    for root in _CATIA_ROOTS:
        root_path = Path(root)
        if not root_path.is_dir():
            continue
        try:
            candidates = sorted(root_path.glob(r"B*\win_b64\code\bin"))
        except Exception:
            continue
        for candidate in candidates:
            if _has_di0panv2(candidate):
                return str(candidate)
    return None


# ---------------------------------------------------------------------------
# Report building and saving
# ---------------------------------------------------------------------------


def _event_direct_ids(ev: dict) -> list[Any]:
    found: list[Any] = []

    def add(value: Any) -> None:
        if value is None or isinstance(value, bool):
            return
        if isinstance(value, str) and not value.strip():
            return
        if isinstance(value, (dict, list, tuple, set)):
            return
        if value not in found:
            found.append(value)

    add(ev.get("header_id"))
    add(ev.get("direct_id"))
    for key in ("rep", "header"):
        nested = ev.get(key)
        if isinstance(nested, dict):
            add(nested.get("header_id"))
            add(nested.get("direct_id"))
    return found


def _event_tier(ev: dict) -> int:
    raw = ev.get("tier")
    if isinstance(raw, int) and not isinstance(raw, bool):
        return raw if raw in (0, 1, 2) else -1
    if isinstance(raw, str):
        text = raw.strip().lower()
        if text.isdigit():
            number = int(text)
            return number if number in (0, 1, 2) else -1

    parts: list[str] = []
    for key in ("tier", "tier_name", "source", "resolver", "via", "method", "strategy"):
        value = ev.get(key)
        if value is not None:
            parts.append(str(value).lower())
    text = " ".join(parts)
    if not text:
        return -1

    if (
        "tier0" in text
        or "tier_0" in text
        or "tier 0" in text
        or "tier-zero" in text
        or "tier_zero" in text
        or "direct_id" in text
        or "direct-id" in text
        or "directid" in text
        or "direct id" in text
    ):
        return 0
    if (
        "tier1" in text
        or "tier_1" in text
        or "tier 1" in text
        or "mem_meta" in text
        or "mem-meta" in text
        or "memmeta" in text
    ):
        return 1
    if (
        "tier2" in text
        or "tier_2" in text
        or "tier 2" in text
        or text.strip() == "ui"
        or "_ui" in text
        or " ui" in text
    ):
        return 2
    return -1


def _event_menu_scope(ev: dict) -> str | None:
    if ev.get("is_menubar") or ev.get("menubar"):
        return "menubar"
    if ev.get("is_context_menu") or ev.get("context_menu"):
        return "context"
    for key in (
        "menu_type",
        "menu_kind",
        "menu_scope",
        "scope",
        "root",
        "root_menu",
        "origin",
        "kind",
        "type",
        "surface",
        "entry_point",
        "source",
    ):
        text = _lower(ev.get(key))
        if not text:
            continue
        if "context" in text:
            return "context"
        if (
            "menubar" in text
            or "menu_bar" in text
            or "menu bar" in text
            or "main_menu" in text
            or "mainmenu" in text
        ):
            return "menubar"
    return None


def _nested_values(ev: dict, keys: tuple[str, ...]) -> list[Any]:
    values: list[Any] = []
    for key in keys:
        if key in ev and ev.get(key) is not None:
            values.append(ev.get(key))
    for container in ("l_item", "dialog", "rep", "header"):
        nested = ev.get(container)
        if isinstance(nested, dict):
            for key in keys:
                if nested.get(key) is not None:
                    values.append(nested.get(key))
    return values


def _event_is_submenu(ev: dict) -> bool:
    for key in ("is_submenu", "submenu", "has_submenu"):
        if ev.get(key):
            return True
    for value in _nested_values(
        ev,
        (
            "is_submenu",
            "submenu",
            "has_submenu",
            "kind",
            "item_kind",
            "menu_kind",
            "l_item_kind",
            "class",
            "l_item_class",
            "type",
        ),
    ):
        text = _lower(value)
        if "submenu" in text or "sub_menu" in text:
            return True
    return False


def _event_is_separator(ev: dict) -> bool:
    for key in ("is_separator", "separator"):
        if ev.get(key):
            return True
    for value in _nested_values(
        ev,
        (
            "is_separator",
            "separator",
            "kind",
            "item_kind",
            "menu_kind",
            "l_item_kind",
            "class",
            "l_item_class",
            "type",
        ),
    ):
        text = _lower(value)
        if "separator" in text or text in ("sep", "divider"):
            return True
    return False


def _event_is_ownerdraw(ev: dict) -> bool:
    for key in ("is_ownerdraw", "ownerdraw", "ownerdraw_count", "owner_draw"):
        if ev.get(key):
            return True
    for value in _nested_values(
        ev,
        (
            "is_ownerdraw",
            "ownerdraw",
            "owner_draw",
            "l_item_class",
            "rep_class",
            "class",
            "style",
            "l_item_style",
        ),
    ):
        text = _lower(value)
        if "ownerdraw" in text or "owner_draw" in text or "owner-draw" in text:
            return True
    return False


def _event_failed(ev: dict) -> bool:
    for key in ("failed", "is_failed", "error", "exception"):
        if ev.get(key):
            return True
    if ev.get("ok") is False:
        return True
    status = _lower(ev.get("status"))
    if status in ("failed", "fail", "error", "exception", "timeout"):
        return True
    return False


def _subscriber_key(sub: Any) -> str | None:
    if isinstance(sub, str):
        text = sub.strip()
        return text or None
    if isinstance(sub, dict):
        module = _pick(sub, ("module", "module_name", "mod", "dll"), "")
        symbol = _pick(sub, ("symbol", "symbol_name", "name", "function"), "")
        module_text = str(module or "").strip()
        symbol_text = str(symbol or "").strip()
        if module_text and symbol_text:
            return f"{module_text}!{symbol_text}"
        return symbol_text or module_text or None
    module_text = ""
    symbol_text = ""
    for attr in ("module", "module_name", "mod", "dll"):
        try:
            value = getattr(sub, attr, None)
        except Exception:
            value = None
        if value:
            module_text = str(value).strip()
            break
    for attr in ("symbol", "symbol_name", "name", "function"):
        try:
            value = getattr(sub, attr, None)
        except Exception:
            value = None
        if value:
            symbol_text = str(value).strip()
            break
    if module_text and symbol_text:
        return f"{module_text}!{symbol_text}"
    return symbol_text or module_text or None


def _subscriber_keys(ev: dict) -> list[str]:
    subs = ev.get("subscribers")
    keys: list[str] = []
    if isinstance(subs, dict):
        for key, value in subs.items():
            key_text = str(key)
            if isinstance(value, str) and value.strip():
                keys.append(f"{key_text}!{value.strip()}")
            else:
                keys.append(key_text)
        return keys
    if not isinstance(subs, (list, tuple, set)):
        return keys
    for sub in subs:
        key = _subscriber_key(sub)
        if key:
            keys.append(key)
    return keys


def _non_matched_subscriber_keys(ev: dict) -> list[str]:
    subs = ev.get("subscribers")
    keys: list[str] = []
    if isinstance(subs, dict):
        for key, value in subs.items():
            if isinstance(value, dict):
                if value.get("matched_rep") is True:
                    continue
            else:
                try:
                    if getattr(value, "matched_rep", False) is True:
                        continue
                except Exception:
                    pass
            key_text = str(key)
            if isinstance(value, str) and value.strip():
                keys.append(f"{key_text}!{value.strip()}")
            else:
                keys.append(key_text)
        return keys
    if not isinstance(subs, (list, tuple, set)):
        return keys
    for sub in subs:
        if isinstance(sub, dict):
            if sub.get("matched_rep") is True:
                continue
        else:
            try:
                if getattr(sub, "matched_rep", False) is True:
                    continue
            except Exception:
                pass
        key = _subscriber_key(sub)
        if key:
            keys.append(key)
    return keys


def _sorted_ids(ids: list[Any]) -> list[Any]:
    unique: list[Any] = []
    for value in ids:
        if value not in unique:
            unique.append(value)
    try:
        return sorted(unique)
    except TypeError:
        return sorted(unique, key=str)


def build_report(
    events: list[dict],
    *,
    started_at: str,
    abi_profiles: list[dict],
    catalog_info: dict,
) -> dict:
    click_events = 0
    hover_events = 0
    context_menu_events = 0
    menubar_events = 0
    tier0_hits = 0
    tier1_hits = 0
    tier2_hits = 0
    submenu_events = 0
    separator_events = 0
    failed_events = 0
    ownerdraw_count = 0
    direct_ids: list[Any] = []
    subscribers: dict[str, int] = {}

    normalized_events: list[dict] = []
    for raw_event in events or []:
        if not isinstance(raw_event, dict):
            continue
        ev = dict(raw_event)
        action = _lower(ev.get("action"))
        if action == "click":
            click_events += 1
        elif action == "hover":
            hover_events += 1

        scope = _event_menu_scope(ev)
        if scope == "context":
            context_menu_events += 1
        elif scope == "menubar":
            menubar_events += 1

        tier = _event_tier(ev)
        if tier == 0:
            tier0_hits += 1
        elif tier == 1:
            tier1_hits += 1
        elif tier == 2:
            tier2_hits += 1

        if _event_is_submenu(ev):
            submenu_events += 1
        if _event_is_separator(ev):
            separator_events += 1
        if _event_failed(ev):
            failed_events += 1
        if _event_is_ownerdraw(ev):
            ownerdraw_count += 1

        for value in _event_direct_ids(ev):
            if value not in direct_ids:
                direct_ids.append(value)

        for key in _non_matched_subscriber_keys(ev):
            subscribers[key] = subscribers.get(key, 0) + 1

        normalized_events.append(ev)

    summary = {
        "total_events": len(normalized_events),
        "click_events": click_events,
        "hover_events": hover_events,
        "context_menu_events": context_menu_events,
        "menubar_events": menubar_events,
        "tier0_direct_id_hits": tier0_hits,
        "tier1_mem_meta_hits": tier1_hits,
        "tier2_ui_hits": tier2_hits,
        "submenu_events": submenu_events,
        "separator_events": separator_events,
        "failed_events": failed_events,
        "ownerdraw_count": ownerdraw_count,
        "unique_direct_ids": _sorted_ids(direct_ids),
        "non_header_subscribers": dict(sorted(subscribers.items())),
    }

    meta = {
        "tool": TOOL_NAME,
        "started_at": started_at,
        "exported_at": _now_iso(),
        "python_version": platform.python_version(),
        "ptr_size": struct.calcsize("P"),
        "os": platform.platform(),
    }

    return {
        "meta": meta,
        "abi_profiles": list(abi_profiles or []),
        "catalog": dict(catalog_info or {}),
        "summary": summary,
        "events": normalized_events,
    }


def save_report(report: dict, out_path: str) -> str:
    path = Path(out_path)
    parent = path.parent
    if str(parent) not in ("", "."):
        parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.with_name(f"{path.name}.tmp.{os.getpid()}")
    try:
        with open(tmp_path, "w", encoding="utf-8", newline="\n") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=2, default=str)
            handle.write("\n")
            handle.flush()
            try:
                os.fsync(handle.fileno())
            except OSError:
                pass
        os.replace(tmp_path, path)
    finally:
        try:
            if tmp_path.exists():
                tmp_path.unlink()
        except OSError:
            pass
    return str(path)


# ---------------------------------------------------------------------------
# Terminal formatting
# ---------------------------------------------------------------------------


def _header_id_text(data: dict) -> str:
    header_id = _pick(data, ("header_id", "direct_id"), None)
    return str(header_id or "").strip()


def _top1_text(data: dict) -> str | None:
    candidates = data.get("candidates")
    if isinstance(candidates, (list, tuple)) and candidates:
        first = candidates[0]
        if isinstance(first, dict):
            value = first.get("header_id")
        else:
            try:
                value = getattr(first, "header_id", None)
            except Exception:
                value = None
        text = str(value or "").strip()
        if text:
            return text
    top1 = _pick(
        data, ("top1", "top1_id", "top1_title", "top1_header_id"), None
    )
    if top1 is not None:
        text = str(top1).strip()
        if text:
            return text
    return None


def format_event_line(action: str, result: MenuInspectResult) -> str:
    try:
        data = result.to_dict()
    except Exception:
        data = {}
    if not isinstance(data, dict):
        data = {}

    header_id = _header_id_text(data)
    if header_id:
        id_text = f"header={header_id}"
    else:
        top1 = _top1_text(data)
        id_text = f"~top1={top1}" if top1 is not None else "~top1=?"

    source = _pick(data, ("source", "resolver", "via", "strategy"), "-")
    tier = _pick(data, ("tier", "tier_name"), "-")
    title = _snippet(_pick(data, ("title", "text", "menu_title", "item_title"), ""))
    help_snippet = _snippet(
        _pick(data, ("help", "help_text", "status_help", "tooltip"), "")
    )
    l_item_class = _pick(data, ("l_item_class", "starter_class", "starter"), "-")
    rep_class = _pick(data, ("rep_class",), "-")
    elapsed = _pick(data, ("elapsed_ms", "elapsed", "duration_ms"), None)
    if isinstance(elapsed, bool):
        elapsed_text = "--"
    elif isinstance(elapsed, (int, float)):
        elapsed_text = f"{float(elapsed):.1f}ms"
    elif elapsed is not None and str(elapsed).strip():
        elapsed_text = str(elapsed)
    else:
        elapsed_text = "--"

    return (
        f"{_now_clock()} {action:<5} src={source} tier={tier} {id_text} "
        f"title={title!r} help={help_snippet!r} l_item_class={l_item_class} "
        f"rep_class={rep_class} {elapsed_text}"
    )


# ---------------------------------------------------------------------------
# --check diagnostics
# ---------------------------------------------------------------------------


def _lookup_profile(pdict: dict, profile: Any, names: tuple[str, ...]) -> Any:
    for name in names:
        if name in pdict and pdict[name] is not None:
            return pdict[name]
    for name in names:
        try:
            value = getattr(profile, name, None)
        except Exception:
            value = None
        if value is not None:
            return value
    return None


def _find_profile_key(pdict: dict, exact: tuple[str, ...], tokens: tuple[str, ...]) -> Any:
    for name in exact:
        if name in pdict and pdict[name] is not None:
            return pdict[name]
    for key, value in pdict.items():
        key_lower = str(key).lower()
        if any(token in key_lower for token in tokens):
            if value is not None:
                return value
    return None


def _print_decoded_offsets(label: str, value: Any) -> None:
    if isinstance(value, dict):
        if not value:
            print(f"  {label}: (none)")
            return
        for key in sorted(value, key=str):
            print(f"  {label}: {key} = {value[key]}")
        return
    if isinstance(value, (list, tuple, set)):
        items = sorted(value, key=str)
        if not items:
            print(f"  {label}: (none)")
            return
        for item in items:
            print(f"  {label}: {item}")
        return
    if value is None:
        print(f"  {label}: (none)")
    else:
        print(f"  {label}: {value}")


def run_check(bin_dir: str | None, catalog_db: str | None) -> int:
    _configure_stdio()
    resolved_dir = discover_catia_bin_dir(bin_dir)
    profile_ok = False

    print("== CATIA bin directory ==")
    if resolved_dir:
        print(f"bin_dir: {resolved_dir}")
    else:
        print("bin_dir: NOT FOUND")

    print("\n== PE ABI profile ==")
    if resolved_dir:
        resolver = PeAbiResolver()
        try:
            profile = resolver.build_profile_from_dir(resolved_dir)
        except Exception as exc:
            print(f"build_profile_from_dir failed: {exc}")
            profile = None
        if profile is not None:
            pdict = _object_to_dict(profile)
            offsets_obj = getattr(profile, "offsets", None)
            offset_values: dict[str, Any] = {}
            source_map: dict[str, str] = {}
            if offsets_obj is not None:
                raw_sources = getattr(offsets_obj, "sources", None)
                if isinstance(raw_sources, dict):
                    source_map = {
                        str(key): str(value)
                        for key, value in raw_sources.items()
                    }
                to_dict = getattr(offsets_obj, "to_dict", None)
                if callable(to_dict):
                    try:
                        od = to_dict()
                    except Exception:
                        od = {}
                else:
                    try:
                        od = dict(vars(offsets_obj))
                    except TypeError:
                        od = {}
                if isinstance(od, dict):
                    for name, value in od.items():
                        if str(name).lower() == "sources":
                            continue
                        offset_values[str(name)] = value
            if not offset_values:
                pd_offsets = pdict.get("offsets")
                if isinstance(pd_offsets, dict):
                    for name, value in pd_offsets.items():
                        if str(name).lower() == "sources":
                            continue
                        offset_values[str(name)] = value
                    if not source_map:
                        pd_sources = pd_offsets.get("sources")
                        if isinstance(pd_sources, dict):
                            source_map = {
                                str(key): str(value)
                                for key, value in pd_sources.items()
                            }

            decoded_count = sum(
                1 for value in source_map.values() if value == "decoded"
            )
            anchored_count = sum(
                1 for value in source_map.values() if value == "anchored"
            )
            fallback_count = sum(
                1 for value in source_map.values() if value == "fallback_b27"
            )
            print(f"decoded_count: {decoded_count}")
            print(f"anchored_count: {anchored_count}")
            print(f"fallback_b27_count: {fallback_count}")

            print("decoded_offsets:")
            if offset_values:
                for name in sorted(offset_values, key=str):
                    value = offset_values[name]
                    if isinstance(value, int) and not isinstance(value, bool):
                        value_text = hex(value)
                    else:
                        value_text = str(value)
                    source = source_map.get(name, "unknown")
                    print(f"  {name} = {value_text} [{source}]")
            else:
                print("  (none)")

            l_item_vtables = _lookup_profile(pdict, profile, ("l_item_vtables",))
            l_submenu_vtables = _lookup_profile(
                pdict, profile, ("l_submenu_vtables",)
            )
            rep_vtables = _lookup_profile(pdict, profile, ("rep_vtables",))
            l_item_count = _count_like(l_item_vtables)
            l_submenu_count = _count_like(l_submenu_vtables)
            rep_count = _count_like(rep_vtables)
            print("vtable_counts:")
            print(f"  l_item_vtables: {l_item_count}")
            print(f"  l_submenu_vtables: {l_submenu_count}")
            print(f"  rep_vtables: {rep_count}")

            warnings = _lookup_profile(pdict, profile, ("warnings", "warning", "notes"))
            print("warnings:")
            if isinstance(warnings, (list, tuple, set)):
                if warnings:
                    for item in warnings:
                        print(f"  - {item}")
                else:
                    print("  (none)")
            elif warnings:
                print(f"  - {warnings}")
            else:
                print("  (none)")

            profile_ok = l_item_count > 0 and rep_count > 0
    else:
        print("skipped: no CATIA bin directory discovered")

    print("\n== CNEXT processes ==")
    pids = _safe_cnext_pids()
    if not pids:
        print("CNEXT PIDs: (none)")
    else:
        print(f"CNEXT PIDs: {', '.join(str(pid) for pid in pids)}")
        for pid in pids:
            reader = None
            try:
                reader = Win32MemoryReader(pid)
                denied = bool(getattr(reader, "access_denied", False))
                if denied:
                    last_error = getattr(reader, "last_error", None)
                    print(f"  pid {pid}: ACCESS_DENIED (last_error={last_error})")
                else:
                    print(f"  pid {pid}: OK")
            except Exception as exc:
                print(f"  pid {pid}: ACCESS_DENIED ({exc})")
            finally:
                if reader is not None:
                    try:
                        reader.close()
                    except Exception:
                        pass

    print("\n== Catalog fallback ==")
    catalog = None
    try:
        catalog = CatalogFallbackResolver(db_path=catalog_db)
        try:
            available = catalog.is_available()
        except Exception:
            available = None
        try:
            command_count = catalog.command_count()
        except Exception:
            command_count = None
        try:
            info = catalog.info()
        except Exception as exc:
            info = {"error": str(exc)}
        print(f"available: {available}")
        print(f"command_count: {command_count}")
        print(f"info: {json.dumps(info, ensure_ascii=False, default=str)}")
    except Exception as exc:
        print(f"catalog error: {exc}")
    finally:
        if catalog is not None:
            try:
                catalog.close()
            except Exception:
                pass

    print("\n== Result ==")
    print(f"PE ABI profile usable: {'YES' if profile_ok else 'NO'}")
    return 0 if profile_ok else 1


# ---------------------------------------------------------------------------
# Monitor runners
# ---------------------------------------------------------------------------


def _build_monitor_stack(
    bin_dir: str | None,
    catalog_db: str | None,
    on_event: Any,
    capture_hover: bool,
) -> tuple[
    PeAbiResolver,
    Any,
    list[dict],
    dict,
    CatalogFallbackResolver,
    CatiaMenuChainInspector,
    CatiaMenuMonitor,
]:
    resolved_dir = discover_catia_bin_dir(bin_dir)
    resolver = PeAbiResolver()
    abi_profile = None
    if resolved_dir:
        try:
            abi_profile = resolver.build_profile_from_dir(resolved_dir)
        except Exception as exc:
            print(f"[WARN] build_profile_from_dir failed: {exc}")
    else:
        pids = _safe_cnext_pids()
        if pids:
            try:
                abi_profile = resolver.build_profile_for_pid(pids[0])
            except Exception as exc:
                print(f"[WARN] build_profile_for_pid failed: {exc}")
        else:
            print("[WARN] CATIA bin directory not found")

    abi_profiles: list[dict] = []
    if abi_profile is not None:
        abi_profiles.append(_object_to_dict(abi_profile))

    catalog = CatalogFallbackResolver(db_path=catalog_db)
    try:
        catalog_info = catalog.info()
    except Exception as exc:
        catalog_info = {"error": str(exc)}
    if not isinstance(catalog_info, dict):
        catalog_info = {"info": catalog_info}

    inspector = CatiaMenuChainInspector(abi_resolver=resolver)
    monitor = CatiaMenuMonitor(
        inspector,
        catalog,
        on_event=on_event,
        capture_hover=capture_hover,
    )
    return (
        resolver,
        abi_profile,
        abi_profiles,
        catalog_info,
        catalog,
        inspector,
        monitor,
    )


def run_cli_monitor(args: argparse.Namespace) -> int:
    _configure_stdio()
    started_at = _now_iso()
    events: list[dict] = []

    def on_event(action: str, result: MenuInspectResult) -> None:
        try:
            payload = result.to_dict()
        except Exception:
            payload = {}
        if not isinstance(payload, dict):
            payload = {}
        event = {"action": action, "timestamp": _now_timestamp()}
        event.update(payload)
        events.append(event)
        if args.json_lines:
            try:
                print(
                    json.dumps(event, ensure_ascii=False, default=str),
                    flush=True,
                )
            except Exception:
                pass
        else:
            try:
                print(format_event_line(action, result), flush=True)
            except Exception as exc:
                print(f"{_now_clock()} {action}: <format error: {exc}>", flush=True)

    catalog = None
    monitor = None
    resolver = None
    abi_profiles: list[dict] = []
    catalog_info: dict = {}
    try:
        (
            _resolver,
            _abi_profile,
            abi_profiles,
            catalog_info,
            catalog,
            _inspector,
            monitor,
        ) = _build_monitor_stack(
            args.bin_dir,
            args.catalog_db,
            on_event,
            not args.no_hover,
        )
        resolver = _resolver
        print(
            f"[INFO] monitoring CATIA menus (duration={args.duration}, "
            f"hover={'off' if args.no_hover else 'on'}); Ctrl+C to stop",
            flush=True,
        )
        try:
            monitor.run_blocking(duration_sec=args.duration)
        except KeyboardInterrupt:
            print("[INFO] interrupted by user", flush=True)
        except Exception as exc:
            print(f"[ERROR] monitor stopped: {exc}")
    except Exception as exc:
        print(f"[ERROR] failed to start monitor: {exc}")
    finally:
        if monitor is not None:
            try:
                monitor.stop()
            except Exception:
                pass
            try:
                monitor.dispose()
            except Exception:
                pass
        if catalog is not None:
            try:
                catalog.close()
            except Exception:
                pass

    abi_profiles = _merge_abi_profiles_with_resolver(abi_profiles, resolver)
    report = build_report(
        events,
        started_at=started_at,
        abi_profiles=abi_profiles,
        catalog_info=catalog_info,
    )
    try:
        out_file = save_report(report, args.out)
        print(f"[INFO] report saved: {out_file}")
    except Exception as exc:
        print(f"[ERROR] failed to save report: {exc}")

    summary = report["summary"]
    print(
        f"[SUMMARY] events={summary['total_events']} "
        f"clicks={summary['click_events']} hovers={summary['hover_events']} "
        f"tier0={summary['tier0_direct_id_hits']} "
        f"tier1={summary['tier1_mem_meta_hits']} "
        f"tier2={summary['tier2_ui_hits']} "
        f"failed={summary['failed_events']} "
        f"unique_ids={len(summary['unique_direct_ids'])}"
    )
    return 0


def _event_row_values(ev: dict) -> tuple[str, ...]:
    timestamp = str(ev.get("timestamp") or "")
    clock = timestamp.split("T", 1)[1] if "T" in timestamp else timestamp
    if "." in clock:
        clock = clock[:12]
    action = str(ev.get("action") or "")
    source = _pick(ev, ("source", "resolver", "via", "strategy"), "-")
    tier = _pick(ev, ("tier", "tier_name"), "-")
    header_id = _header_id_text(ev)
    if header_id:
        id_text = header_id
    else:
        top1 = _top1_text(ev)
        id_text = f"~top1={top1}" if top1 is not None else "~top1=?"
    title = _snippet(_pick(ev, ("title", "text", "menu_title", "item_title"), ""), 80)
    starter = _pick(
        ev, ("starter_name", "starter", "l_item_class", "starter_class"), "-"
    )
    rep = _pick(ev, ("rep_class",), "-")
    elapsed = _pick(ev, ("elapsed_ms", "elapsed", "duration_ms"), None)
    if isinstance(elapsed, bool):
        ms_text = "--"
    elif isinstance(elapsed, (int, float)):
        ms_text = f"{float(elapsed):.1f}"
    elif elapsed is not None and str(elapsed).strip():
        ms_text = str(elapsed)
    else:
        ms_text = "--"
    return (
        str(clock),
        action,
        str(source),
        str(tier),
        id_text,
        str(title),
        str(starter),
        str(rep),
        ms_text,
    )


def run_gui_monitor(args: argparse.Namespace) -> int:
    import tkinter as tk
    from tkinter import ttk

    root = tk.Tk()
    root.title("CATIA V5 Menu Direct-ID Monitor")
    root.geometry("1180x720")

    event_queue: queue.Queue = queue.Queue()
    state: dict[str, Any] = {
        "events": [],
        "started_at": _now_iso(),
        "abi_profiles": [],
        "catalog_info": {},
        "monitor": None,
        "resolver": None,
        "catalog": None,
        "catalog_count": 0,
        "pids": [],
        "tree_index": {},
        "poll_ticks": 0,
        "poll_id": None,
    }

    capture_hover_var = tk.BooleanVar(value=not args.no_hover)
    status_var = tk.StringVar(value="Idle")

    toolbar = ttk.Frame(root, padding=(8, 6))
    toolbar.pack(side=tk.TOP, fill=tk.X)

    start_button = ttk.Button(toolbar, text="Start")
    stop_button = ttk.Button(toolbar, text="Stop", state=tk.DISABLED)
    hover_check = ttk.Checkbutton(
        toolbar,
        text="Capture Hover",
        variable=capture_hover_var,
    )
    export_button = ttk.Button(toolbar, text="Export JSON")
    clear_button = ttk.Button(toolbar, text="Clear")

    start_button.pack(side=tk.LEFT, padx=(0, 4))
    stop_button.pack(side=tk.LEFT, padx=(0, 8))
    hover_check.pack(side=tk.LEFT, padx=(0, 8))
    export_button.pack(side=tk.LEFT, padx=(0, 4))
    clear_button.pack(side=tk.LEFT, padx=(0, 8))

    status_label = ttk.Label(toolbar, textvariable=status_var, anchor="e")
    status_label.pack(side=tk.RIGHT, fill=tk.X, expand=True)

    paned = tk.PanedWindow(root, orient=tk.VERTICAL, sashrelief=tk.RAISED)
    paned.pack(side=tk.TOP, fill=tk.BOTH, expand=True)

    tree_frame = ttk.Frame(paned)
    detail_frame = ttk.Frame(paned)

    columns = ("time", "act", "source", "tier", "id", "title", "starter", "rep", "ms")
    tree = ttk.Treeview(tree_frame, columns=columns, show="headings")
    headings = {
        "time": "Time",
        "act": "Act",
        "source": "Source",
        "tier": "Tier",
        "id": "ID / Top1",
        "title": "Title",
        "starter": "Starter",
        "rep": "Rep",
        "ms": "ms",
    }
    widths = {
        "time": 100,
        "act": 55,
        "source": 110,
        "tier": 60,
        "id": 110,
        "title": 300,
        "starter": 130,
        "rep": 130,
        "ms": 60,
    }
    for column in columns:
        tree.heading(column, text=headings[column])
        tree.column(column, width=widths[column], anchor=tk.W, stretch=True)

    tree_y = ttk.Scrollbar(tree_frame, orient=tk.VERTICAL, command=tree.yview)
    tree_x = ttk.Scrollbar(tree_frame, orient=tk.HORIZONTAL, command=tree.xview)
    tree.configure(yscrollcommand=tree_y.set, xscrollcommand=tree_x.set)
    tree.grid(row=0, column=0, sticky="nsew")
    tree_y.grid(row=0, column=1, sticky="ns")
    tree_x.grid(row=1, column=0, sticky="ew")
    tree_frame.rowconfigure(0, weight=1)
    tree_frame.columnconfigure(0, weight=1)

    detail_text = tk.Text(detail_frame, wrap=tk.NONE, font=("Consolas", 9))
    detail_y = ttk.Scrollbar(detail_frame, orient=tk.VERTICAL, command=detail_text.yview)
    detail_x = ttk.Scrollbar(detail_frame, orient=tk.HORIZONTAL, command=detail_text.xview)
    detail_text.configure(yscrollcommand=detail_y.set, xscrollcommand=detail_x.set)
    detail_text.grid(row=0, column=0, sticky="nsew")
    detail_y.grid(row=0, column=1, sticky="ns")
    detail_x.grid(row=1, column=0, sticky="ew")
    detail_frame.rowconfigure(0, weight=1)
    detail_frame.columnconfigure(0, weight=1)

    paned.add(tree_frame, minsize=220)
    paned.add(detail_frame, minsize=160)

    def _set_status(message: str) -> None:
        status_var.set(message)

    def _refresh_status() -> None:
        pids = state["pids"]
        pid_text = ",".join(str(pid) for pid in pids) if pids else "none"
        _set_status(
            f"CNEXT PIDs: {pid_text} | Catalog: {state['catalog_count']} commands | "
            f"Events: {len(state['events'])}"
        )

    def _show_detail(event: dict) -> None:
        detail_text.configure(state=tk.NORMAL)
        detail_text.delete("1.0", tk.END)
        detail_text.insert("1.0", json.dumps(event, ensure_ascii=False, indent=2, default=str))
        detail_text.configure(state=tk.DISABLED)

    def _on_select(_event: Any = None) -> None:
        selection = tree.selection()
        if not selection:
            return
        item_id = selection[0]
        ev = state["tree_index"].get(item_id)
        if ev is not None:
            _show_detail(ev)

    tree.bind("<<TreeviewSelect>>", _on_select)

    def _poll_queue() -> None:
        changed = False
        try:
            while True:
                item = event_queue.get_nowait()
                kind = item[0]
                if kind == "event":
                    ev = item[1]
                    state["events"].append(ev)
                    row = _event_row_values(ev)
                    item_id = tree.insert("", tk.END, values=row)
                    state["tree_index"][item_id] = ev
                    if len(state["events"]) == 1:
                        tree.selection_set(item_id)
                        tree.focus(item_id)
                    changed = True
                elif kind == "status":
                    _set_status(str(item[1]))
        except queue.Empty:
            pass

        if changed:
            _refresh_status()

        state["poll_ticks"] += 1
        if state["poll_ticks"] % 40 == 0:
            pids = _safe_cnext_pids()
            if pids != state["pids"]:
                state["pids"] = pids
                _refresh_status()

        state["poll_id"] = root.after(60, _poll_queue)

    def _start() -> None:
        if state["monitor"] is not None:
            return
        state["started_at"] = _now_iso()

        def on_event(action: str, result: MenuInspectResult) -> None:
            try:
                payload = result.to_dict()
            except Exception:
                payload = {}
            if not isinstance(payload, dict):
                payload = {}
            event = {"action": action, "timestamp": _now_timestamp()}
            event.update(payload)
            event_queue.put(("event", event))

        try:
            (
                _resolver,
                _abi_profile,
                abi_profiles,
                catalog_info,
                catalog,
                _inspector,
                monitor,
            ) = _build_monitor_stack(
                args.bin_dir,
                args.catalog_db,
                on_event,
                bool(capture_hover_var.get()),
            )
            monitor.start_async()
        except Exception as exc:
            _set_status(f"Start failed: {exc}")
            return

        state["abi_profiles"] = abi_profiles
        state["catalog_info"] = catalog_info
        state["resolver"] = _resolver
        state["catalog"] = catalog
        state["monitor"] = monitor
        state["pids"] = _safe_cnext_pids()
        try:
            state["catalog_count"] = int(catalog.command_count())
        except Exception:
            state["catalog_count"] = 0
        start_button.configure(state=tk.DISABLED)
        stop_button.configure(state=tk.NORMAL)
        _refresh_status()

    def _stop() -> None:
        monitor = state["monitor"]
        if monitor is not None:
            state["monitor"] = None
            try:
                monitor.stop()
            except Exception:
                pass
            try:
                monitor.dispose()
            except Exception:
                pass
        catalog = state["catalog"]
        if catalog is not None:
            state["catalog"] = None
            try:
                catalog.close()
            except Exception:
                pass
        try:
            start_button.configure(state=tk.NORMAL)
            stop_button.configure(state=tk.DISABLED)
        except Exception:
            pass
        try:
            _refresh_status()
        except Exception:
            pass

    def _export() -> None:
        abi_profiles = _merge_abi_profiles_with_resolver(
            state["abi_profiles"], state.get("resolver")
        )
        report = build_report(
            state["events"],
            started_at=state["started_at"],
            abi_profiles=abi_profiles,
            catalog_info=state["catalog_info"],
        )
        try:
            out_file = save_report(report, args.out)
            _set_status(f"Exported {len(state['events'])} event(s) -> {out_file}")
        except Exception as exc:
            _set_status(f"Export failed: {exc}")

    def _clear() -> None:
        state["events"] = []
        state["tree_index"] = {}
        for item_id in tree.get_children():
            tree.delete(item_id)
        detail_text.configure(state=tk.NORMAL)
        detail_text.delete("1.0", tk.END)
        detail_text.configure(state=tk.DISABLED)
        state["started_at"] = _now_iso()
        _refresh_status()

    def _on_close() -> None:
        _stop()
        poll_id = state.get("poll_id")
        if poll_id is not None:
            try:
                root.after_cancel(poll_id)
            except Exception:
                pass
            state["poll_id"] = None
        try:
            root.destroy()
        except Exception:
            pass

    start_button.configure(command=_start)
    stop_button.configure(command=_stop)
    export_button.configure(command=_export)
    clear_button.configure(command=_clear)
    root.protocol("WM_DELETE_WINDOW", _on_close)

    detail_text.configure(state=tk.DISABLED)

    state["pids"] = _safe_cnext_pids()
    _refresh_status()
    state["poll_id"] = root.after(60, _poll_queue)
    try:
        root.mainloop()
    finally:
        _stop()
    return 0


# ---------------------------------------------------------------------------
# Argument parsing / entry point
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="catia_menu_direct_id",
        description="CATIA V5 menu direct-ID monitor (CLI / GUI)",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Run PE ABI / process / catalog diagnostics and exit",
    )
    parser.add_argument(
        "--gui",
        action="store_true",
        help="Launch the Tkinter GUI monitor",
    )
    parser.add_argument(
        "--out",
        default=DEFAULT_OUT,
        help=f"JSON report output path (default: {DEFAULT_OUT})",
    )
    parser.add_argument(
        "--catalog-db",
        default=None,
        help="Path to the catalog fallback database",
    )
    parser.add_argument(
        "--bin-dir",
        default=None,
        help="Explicit CATIA win_b64/code/bin directory",
    )
    parser.add_argument(
        "--no-hover",
        action="store_true",
        help="Disable hover event capture",
    )
    parser.add_argument(
        "--json-lines",
        action="store_true",
        help="Emit events as NDJSON lines instead of human-readable lines",
    )
    parser.add_argument(
        "--duration",
        type=float,
        default=0.0,
        help="Stop after N seconds (0 = run until Ctrl+C)",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    _configure_stdio()
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.check:
        return run_check(args.bin_dir, args.catalog_db)
    if args.gui:
        return run_gui_monitor(args)
    return run_cli_monitor(args)


if __name__ == "__main__":
    raise SystemExit(main())
