"""Read-only SQLite catalog fallback for CATIA command identification.

The resolver looks up a local command catalog (``%APPDATA%\\UCLC\\catalog.db``)
and exposes both exact lookups and lightweight candidate search used when live
menu inspection cannot resolve a stable header id.
"""

from __future__ import annotations

import os
import sqlite3
import threading
from pathlib import Path

from . import CandidateHit, MenuInspectResult
from .win32_mem import normalize_menu_label


def _normalize_title(text: object) -> str:
    """Normalize a menu label for case-insensitive title matching."""
    raw = str(text or "")
    try:
        normalized = normalize_menu_label(raw)
    except Exception:
        normalized = raw
    return " ".join(str(normalized or "").split()).casefold().strip()


def _normalize_help(text: object) -> str:
    """Normalize help/statusbar text for exact comparisons."""
    return " ".join(str(text or "").split()).casefold().strip()


def _to_float(value: object) -> float:
    try:
        return float(value)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return 0.0


class CatalogFallbackResolver:
    """Query the read-only UCLC command catalog for fallback candidates."""

    def __init__(self, db_path: str | None = None) -> None:
        if db_path is None:
            appdata = os.environ.get("APPDATA", "")
            db_path = os.path.join(appdata, "UCLC", "catalog.db")
        self.db_path = str(db_path)
        self.last_error = ""
        self._conn: sqlite3.Connection | None = None
        self._lock = threading.RLock()

        if not self.db_path or not os.path.isfile(self.db_path):
            self.last_error = f"catalog database not found: {self.db_path}"
            return

        try:
            uri = Path(self.db_path).resolve().as_uri() + "?mode=ro"
            conn = sqlite3.connect(uri, uri=True, check_same_thread=False)
            # Force a read so a corrupt/unreadable file is reported eagerly.
            conn.execute("SELECT 1 FROM sqlite_master LIMIT 1").fetchone()
            self._conn = conn
            self.last_error = ""
        except Exception as exc:  # pragma: no cover - depends on FS state
            self._conn = None
            self.last_error = str(exc)

    @classmethod
    def from_connection(
        cls, conn: sqlite3.Connection, db_path: str = ":memory:"
    ) -> "CatalogFallbackResolver":
        obj = cls.__new__(cls)
        obj.db_path = str(db_path)
        obj.last_error = ""
        obj._conn = conn
        obj._lock = threading.RLock()
        return obj

    def is_available(self) -> bool:
        return self._conn is not None

    def close(self) -> None:
        with self._lock:
            conn = self._conn
            self._conn = None
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass

    def command_count(self) -> int:
        with self._lock:
            if self._conn is None:
                return 0
            try:
                rows = self._query("SELECT COUNT(*) AS n FROM commands")
                if not rows:
                    return 0
                return int(rows[0].get("n") or 0)
            except sqlite3.Error as exc:
                self.last_error = str(exc)
                return 0

    def info(self) -> dict:
        with self._lock:
            available = self._conn is not None
            count = self.command_count() if available else 0
            return {
                "db_path": self.db_path,
                "available": available,
                "command_count": count,
                "error": self.last_error,
            }

    def _query(
        self, sql: str, params: tuple[object, ...] = ()
    ) -> list[dict[str, object]]:
        conn = self._conn
        if conn is None:
            return []
        cur = conn.execute(sql, params)
        try:
            columns = [d[0] for d in (cur.description or [])]
            rows = cur.fetchall()
            return [dict(zip(columns, row)) for row in rows]
        finally:
            cur.close()

    @staticmethod
    def _row_to_hit(
        row: dict[str, object],
        *,
        score: float,
        match_reason: str,
    ) -> CandidateHit:
        header_id = str(row.get("header_id") or "").strip()
        source_layer = str(row.get("source_layer") or "").strip() or "catalog"
        return CandidateHit(
            header_id=header_id,
            title_zh=str(row.get("title_zh") or ""),
            title_en=str(row.get("title_en") or ""),
            short_help_zh=str(row.get("short_help_zh") or ""),
            short_help_en=str(row.get("short_help_en") or ""),
            workbench_id=str(row.get("workbench_id") or ""),
            score=float(score),
            match_reason=match_reason,
            source_layer=source_layer,
        )

    def lookup_by_header_id(self, header_id: str) -> CandidateHit | None:
        key = str(header_id or "").strip()
        if not key:
            return None
        with self._lock:
            if self._conn is None:
                return None
            try:
                rows = self._query(
                    "SELECT * FROM commands WHERE header_id = ? COLLATE NOCASE LIMIT 1",
                    (key,),
                )
                if rows:
                    return self._row_to_hit(
                        rows[0], score=1000.0, match_reason="header_id_exact"
                    )
                try:
                    alias_rows = self._query(
                        "SELECT c.* FROM commands c "
                        "JOIN command_aliases a "
                        "ON c.header_id = a.header_id COLLATE NOCASE "
                        "WHERE a.alias = ? COLLATE NOCASE LIMIT 1",
                        (key,),
                    )
                except sqlite3.Error:
                    alias_rows = []
                if alias_rows:
                    return self._row_to_hit(
                        alias_rows[0], score=950.0, match_reason="alias_exact"
                    )
            except sqlite3.Error as exc:
                self.last_error = str(exc)
                return None
        return None

    def search_candidates(
        self,
        *,
        starter_name: str = "",
        title: str = "",
        help_text: str = "",
        short_help: str = "",
        statusbar_text: str = "",
        workbench_id: str = "",
        cso_type: str = "",
        limit: int = 5,
    ) -> list[CandidateHit]:
        # ``cso_type`` is reserved for a future CSO-specific weighting table.
        # It is accepted (and may be non-empty) without raising an error.
        _ = cso_type
        if limit <= 0:
            return []

        starter_key = str(starter_name or "").strip().casefold()
        title_key = _normalize_title(title)
        help_queries: list[str] = []
        for raw in (help_text, short_help, statusbar_text):
            norm = _normalize_help(raw)
            if norm and norm not in help_queries:
                help_queries.append(norm)
        wb_key = str(workbench_id or "").strip().casefold()

        with self._lock:
            if self._conn is None:
                return []
            try:
                command_rows = self._query("SELECT * FROM commands")
            except sqlite3.Error as exc:
                self.last_error = str(exc)
                return []
            try:
                alias_rows = self._query("SELECT header_id, alias FROM command_aliases")
            except sqlite3.Error:
                alias_rows = []

        entries: list[dict[str, object]] = []
        by_header_cf: dict[str, dict[str, object]] = {}
        for row in command_rows:
            header_id = str(row.get("header_id") or "").strip()
            if not header_id:
                continue
            entry: dict[str, object] = {
                "row": row,
                "header_id": header_id,
                "header_cf": header_id.casefold(),
                "aliases": [],
                "confidence": _to_float(row.get("confidence")),
                "workbench_cf": str(row.get("workbench_id") or "").strip().casefold(),
            }
            entries.append(entry)
            by_header_cf[entry["header_cf"]] = entry  # type: ignore[index]

        for alias_row in alias_rows:
            alias = str(alias_row.get("alias") or "").strip()
            hid = str(alias_row.get("header_id") or "").strip().casefold()
            entry = by_header_cf.get(hid)
            if entry is not None and alias:
                entry["aliases"].append(alias)  # type: ignore[union-attr]

        for entry in entries:
            row = entry["row"]
            aliases: list[str] = entry["aliases"]  # type: ignore[assignment]
            header_cf = str(entry["header_cf"])
            id_keys = {header_cf}
            for alias in aliases:
                id_keys.add(alias.strip().casefold())
            title_keys = set()
            for candidate_text in (
                row.get("title_zh"),  # type: ignore[union-attr]
                row.get("title_en"),  # type: ignore[union-attr]
            ):
                key = _normalize_title(candidate_text)
                if key:
                    title_keys.add(key)
            for alias in aliases:
                key = _normalize_title(alias)
                if key:
                    title_keys.add(key)
            help_keys = set()
            for candidate_text in (
                row.get("short_help_zh"),  # type: ignore[union-attr]
                row.get("short_help_en"),  # type: ignore[union-attr]
            ):
                key = _normalize_help(candidate_text)
                if key:
                    help_keys.add(key)
            entry["id_keys"] = id_keys
            entry["title_keys"] = title_keys
            entry["help_keys"] = help_keys

        def base_bonus(entry: dict[str, object]) -> float:
            bonus = 0.0
            row_wb = str(entry["workbench_cf"])
            if wb_key and row_wb == wb_key:
                bonus += 150.0
            elif row_wb.startswith("catafrgeneral"):
                bonus += 75.0
            bonus += _to_float(entry["confidence"]) * 10.0
            return bonus

        results: dict[str, dict[str, object]] = {}

        # Exact matching pass.
        for entry in entries:
            reasons: list[str] = []
            exact_score = 0.0
            id_keys = entry["id_keys"]  # type: ignore[assignment]
            title_keys = entry["title_keys"]  # type: ignore[assignment]
            help_keys = entry["help_keys"]  # type: ignore[assignment]

            if starter_key and starter_key in id_keys:
                exact_score += 900.0
                reasons.append("starter_exact")
            if title_key and title_key in title_keys:
                exact_score += 800.0
                reasons.append("title_exact")
            if help_queries and any(q in help_keys for q in help_queries):
                exact_score += 450.0
                reasons.append("help_exact")

            if not reasons:
                continue
            key = str(entry["header_cf"])
            total = exact_score + base_bonus(entry)
            existing = results.get(key)
            if existing is None:
                results[key] = {
                    "entry": entry,
                    "score": total,
                    "reasons": reasons,
                    "exact": True,
                }
            else:
                # A single command appears once, but keep combining defensively.
                existing["score"] = float(existing["score"]) + total
                merged = list(existing["reasons"])  # type: ignore[arg-type]
                for reason in reasons:
                    if reason not in merged:
                        merged.append(reason)
                existing["reasons"] = merged

        exact_count = sum(1 for item in results.values() if item["exact"])

        # Prefix/substring fallback only when exact hits do not fill the limit.
        if exact_count < limit:
            for entry in entries:
                key = str(entry["header_cf"])
                if key in results:
                    continue
                best_fallback = 0.0
                fallback_reason = ""
                id_keys = entry["id_keys"]  # type: ignore[assignment]
                title_keys = entry["title_keys"]  # type: ignore[assignment]
                help_keys = entry["help_keys"]  # type: ignore[assignment]

                def _match_field(query: str, values: set[str]) -> str:
                    if not query:
                        return ""
                    for value in values:
                        if not value:
                            continue
                        if value.startswith(query):
                            return "prefix"
                    for value in values:
                        if not value:
                            continue
                        if query in value:
                            return "substring"
                    return ""

                matches: list[str] = []
                if starter_key:
                    match = _match_field(starter_key, id_keys)
                    if match:
                        matches.append(match)
                if title_key:
                    match = _match_field(title_key, title_keys)
                    if match:
                        matches.append(match)
                for query in help_queries:
                    match = _match_field(query, help_keys)
                    if match:
                        matches.append(match)

                if "prefix" in matches:
                    best_fallback = 300.0
                    fallback_reason = "prefix"
                elif "substring" in matches:
                    best_fallback = 200.0
                    fallback_reason = "substring"

                if not fallback_reason:
                    continue
                results[key] = {
                    "entry": entry,
                    "score": best_fallback + base_bonus(entry),
                    "reasons": [fallback_reason],
                    "exact": False,
                }

        ordered = sorted(
            results.values(),
            key=lambda item: (
                -float(item["score"]),
                str(item["entry"]["header_id"]).casefold(),  # type: ignore[index]
            ),
        )

        hits: list[CandidateHit] = []
        for item in ordered[:limit]:
            entry = item["entry"]
            row = entry["row"]  # type: ignore[index]
            reasons = item["reasons"]
            hits.append(
                self._row_to_hit(
                    row,  # type: ignore[arg-type]
                    score=float(item["score"]),
                    match_reason="+".join(str(r) for r in reasons),  # type: ignore[union-attr]
                )
            )
        return hits

    def enrich_or_resolve(
        self, result: MenuInspectResult, limit: int = 5
    ) -> MenuInspectResult:
        if result is None:
            return result

        kind = self._result_kind(result)
        if kind in ("submenu", "separator"):
            return result

        header_id = str(getattr(result, "header_id", "") or "").strip()
        if header_id:
            hit = self.lookup_by_header_id(header_id)
            if hit is not None:
                try:
                    result.candidates = [hit]
                except Exception:
                    pass
            # On a miss, keep result.header_id and any existing candidates.
            return result

        candidates = self.search_candidates(
            starter_name=str(getattr(result, "starter_name", "") or ""),
            title=str(
                getattr(result, "title_zh", "")
                or getattr(result, "title", "")
                or getattr(result, "raw_menu_title", "")
                or getattr(result, "title_en", "")
                or ""
            ),
            help_text=str(getattr(result, "help_text", "") or ""),
            short_help=str(
                getattr(result, "short_help", "")
                or getattr(result, "short_help_zh", "")
                or getattr(result, "short_help_en", "")
                or ""
            ),
            statusbar_text=str(
                getattr(result, "statusbar_text", "")
                or getattr(result, "statusbar", "")
                or ""
            ),
            workbench_id=str(getattr(result, "workbench_id", "") or ""),
            cso_type=str(getattr(result, "cso_type", "") or ""),
            limit=limit,
        )
        try:
            result.candidates = candidates
        except Exception:
            pass
        # header_id remains "" and result.tier is intentionally preserved.
        return result

    @staticmethod
    def _result_kind(result: object) -> str:
        for attr in (
            "kind",
            "item_kind",
            "item_type",
            "menu_kind",
            "menu_item_type",
            "node_kind",
            "node_type",
            "type",
        ):
            value = getattr(result, attr, None)
            if value:
                return str(value).strip().lower()
        if bool(getattr(result, "is_separator", False)):
            return "separator"
        if bool(getattr(result, "is_submenu", False)):
            return "submenu"
        return ""
