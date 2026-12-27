#!/usr/bin/env python3
"""自动清理 UCLC 手册中已被真实截图覆盖的 TODO 说明框。

用法：
  python docs/scripts/clean-img-todos.py            # 仅清理已替换的真实截图说明框
  python docs/scripts/clean-img-todos.py --status   # 查看每张占位图是否已被替换
  python docs/scripts/clean-img-todos.py --dry-run  # 预览将被清理的说明框，不改文件
  python docs/scripts/clean-img-todos.py --all      # 强制清除全部 TODO 说明框
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import sys

DOCS_DIR = pathlib.Path(__file__).resolve().parent.parent
REPO_ROOT = DOCS_DIR.parent
PIC_DIR = REPO_ROOT / "pic" / "manual"
MANIFEST_PATH = pathlib.Path(__file__).resolve().parent / "img-placeholders.json"

BLOCK_RE = re.compile(
    r"(?:\n)?<!-- uclc-img-todo:start ([^\s>]+) -->\n.*?\n<!-- uclc-img-todo:end \1 -->\n?",
    re.DOTALL,
)


def _configure_stdio() -> None:
    for stream in (sys.stdout, sys.stderr):
        try:
            if hasattr(stream, "reconfigure"):
                stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass


def load_manifest() -> dict[str, dict[str, str]]:
    if not MANIFEST_PATH.is_file():
        raise FileNotFoundError(f"manifest not found: {MANIFEST_PATH}")
    return json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))


def file_status(name: str, placeholder_sha: str) -> str:
    path = PIC_DIR / name
    if not path.is_file():
        return "MISSING"
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    return "TODO" if actual == placeholder_sha else "DONE"


def iter_doc_markdowns() -> list[pathlib.Path]:
    found: list[pathlib.Path] = []
    for path in sorted(DOCS_DIR.rglob("*.md")):
        parts = path.relative_to(DOCS_DIR).parts
        if "node_modules" in parts or ".vitepress" in parts or "releases" in parts:
            continue
        found.append(path)
    return found


def main(argv: list[str] | None = None) -> int:
    _configure_stdio()
    parser = argparse.ArgumentParser(description="清理已替换真实截图的 TODO 说明框")
    parser.add_argument("--status", action="store_true", help="仅列出每张图片状态")
    parser.add_argument("--dry-run", action="store_true", help="仅预览改动，不写入文件")
    parser.add_argument("--all", action="store_true", help="强制清除全部说明框")
    args = parser.parse_args(argv)

    manifest = load_manifest()
    statuses: dict[str, str] = {}
    for name, meta in manifest.items():
        st = file_status(name, meta["placeholder_sha256"])
        statuses[name] = st
        if args.status:
            print(f"[{st:<7}] {meta['id']}  pic/manual/{name}  ({meta['page']})")

    if args.status:
        done = sum(1 for v in statuses.values() if v == "DONE")
        todo = sum(1 for v in statuses.values() if v == "TODO")
        missing = sum(1 for v in statuses.values() if v == "MISSING")
        print(f"[SUMMARY] DONE={done}, TODO={todo}, MISSING={missing}, TOTAL={len(statuses)}")
        return 0

    targets = set(manifest.keys()) if args.all else {k for k, v in statuses.items() if v == "DONE"}
    if not targets:
        print("[INFO] 没有已替换的真实截图，未修改任何文档。（可用 --status 查看明细，或 --all 强制全清）")
        return 0

    removed_count = 0
    touched_files = 0
    for md_path in iter_doc_markdowns():
        raw = md_path.read_text(encoding="utf-8")
        file_removed = 0

        def _replace(match: re.Match[str]) -> str:
            nonlocal file_removed
            img_name = match.group(1)
            if img_name in targets:
                file_removed += 1
                return "\n"
            return match.group(0)

        updated = BLOCK_RE.sub(_replace, raw)
        if file_removed > 0:
            updated = re.sub(r"\n{3,}", "\n\n", updated)
            removed_count += file_removed
            touched_files += 1
            rel = md_path.relative_to(REPO_ROOT).as_posix()
            mode = "WOULD REMOVE" if args.dry_run else "REMOVED"
            print(f"[{mode}] {rel}: {file_removed} block(s)")
            if not args.dry_run:
                md_path.write_text(updated, encoding="utf-8", newline="\n")

    print(
        f"[OK] {'dry-run ' if args.dry_run else ''}removed {removed_count} TODO block(s) "
        f"across {touched_files} file(s)."
    )
    remaining = sum(1 for v in statuses.values() if v != "DONE")
    if not args.all and remaining > 0:
        print(f"[INFO] 仍有 {remaining} 张图片处于待替换状态（运行 --status 查看）。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
