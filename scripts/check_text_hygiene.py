#!/usr/bin/env python3
"""
UCLC 文本卫生静态检查脚本

递归扫描工作区文本文件，检查：
  a) 无 NUL 字节
  b) 无裸 CR（\r 后未紧跟 \n，同时覆盖 \r\r\n）
  c) 合法 UTF-8 解码（解码时忽略可选 UTF-8 BOM）
  d) 同一文件内不混用 CRLF 与裸 LF

可选 --strict-catch 扫描 .ahk 中的裸 catch 块（无错误变量），仅信息提示；
搭配 --fail-on-bare-catch 时裸 catch 计数 > 0 返回非零退出码。

退出码：
  0 = 全部通过
  1 = 发现文本卫生违规或启用 --fail-on-bare-catch 且存在裸 catch
"""

from __future__ import annotations

import argparse
import os
import pathlib
import re
import sys

DEFAULT_ROOT = pathlib.Path(__file__).resolve().parent.parent

SCAN_EXTENSIONS = {
    ".ahk",
    ".vbs",
    ".ps1",
    ".py",
    ".yml",
    ".yaml",
    ".json",
    ".md",
    ".txt",
}

SKIP_DIRS = {
    ".git",
    "dist",
    "cache",
    "node_modules",
    "scratch",
    ".deps-cache",
    ".agmux-worktrees",
    "licenses",
    "test",
    "__pycache__",
    ".agents",
    ".claude",
    ".vscode",
    "log",
}

SKIP_REL_DIRS = {
    "native/third_party",
    "native/core/build",
    "bin",
}

BARE_CR_RE = re.compile(rb"\r(?!\n)")
BARE_LF_RE = re.compile(rb"(?<!\r)\n")
# catch [ErrorType] [as OutputVar] { ... }
# 仅匹配没有输出变量（as <var>）的 catch 块，例如 `catch {` 或 `catch Error {`
BARE_CATCH_RE = re.compile(r"\bcatch\b(?:\s+[A-Za-z_]\w*)?\s*(?:\r?\n\s*)?\{")


def _configure_stdio() -> None:
    for stream in (sys.stdout, sys.stderr):
        try:
            if hasattr(stream, "reconfigure"):
                stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass


def iter_files(root: pathlib.Path, extensions: set[str]) -> list[pathlib.Path]:
    found: list[pathlib.Path] = []
    for dirpath, dirnames, filenames in os.walk(root):
        rel_dir = pathlib.Path(dirpath).relative_to(root).as_posix()
        dirnames[:] = sorted(
            d
            for d in dirnames
            if d not in SKIP_DIRS
            and (d if rel_dir == "." else f"{rel_dir}/{d}") not in SKIP_REL_DIRS
        )
        for name in sorted(filenames):
            path = pathlib.Path(dirpath) / name
            if path.suffix.lower() in extensions:
                found.append(path)
    return found


def check_file(path: pathlib.Path, root: pathlib.Path) -> list[str]:
    rel = path.relative_to(root).as_posix()
    try:
        data = path.read_bytes()
    except OSError as exc:
        return [f"{rel}: cannot read file: {exc}"]

    problems: list[str] = []

    if b"\x00" in data:
        problems.append(f"{rel}: NUL byte found")

    bare_cr_positions = [m.start() for m in BARE_CR_RE.finditer(data)]
    if bare_cr_positions:
        first_line = data.count(b"\n", 0, bare_cr_positions[0]) + 1
        problems.append(
            f"{rel}: bare CR x{len(bare_cr_positions)} (first at line {first_line})"
        )

    try:
        data.decode("utf-8-sig")
    except UnicodeDecodeError as exc:
        problems.append(f"{rel}: invalid UTF-8: {exc}")

    has_crlf = b"\r\n" in data
    has_bare_lf = BARE_LF_RE.search(data) is not None
    if has_crlf and has_bare_lf:
        problems.append(f"{rel}: mixed CRLF and bare LF line endings")

    return problems


def _strip_ahk_noise(line: str) -> str:
    """移除 AHK 行尾注释并将字符串字面量替换为空格，避免误匹配。"""
    out: list[str] = []
    in_dq = False
    in_sq = False
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            out.append(" ")
            continue
        if ch == "`" and (in_dq or in_sq):
            escaped = True
            out.append(" ")
            continue
        if ch == '"' and not in_sq:
            in_dq = not in_dq
            out.append(" ")
        elif ch == "'" and not in_dq:
            in_sq = not in_sq
            out.append(" ")
        elif in_dq or in_sq:
            out.append(" ")
        elif ch == ";" and (idx == 0 or line[idx - 1].isspace()):
            break
        else:
            out.append(ch)
    return "".join(out)


def scan_bare_catches(root: pathlib.Path) -> tuple[dict[str, int], int]:
    counts: dict[str, int] = {}
    total = 0
    for path in iter_files(root, {".ahk"}):
        try:
            raw = path.read_bytes()
        except OSError:
            continue
        text = raw.decode("utf-8-sig", errors="replace")
        cleaned = "\n".join(_strip_ahk_noise(line) for line in text.splitlines())
        count = len(BARE_CATCH_RE.findall(cleaned))
        if count:
            rel = path.relative_to(root).as_posix()
            counts[rel] = count
            total += count
    return counts, total


def main(argv: list[str] | None = None) -> int:
    _configure_stdio()

    parser = argparse.ArgumentParser(
        description="UCLC 文本卫生检查（NUL/裸CR/UTF-8/换行混用）"
    )
    parser.add_argument(
        "--root",
        default=str(DEFAULT_ROOT),
        help="扫描根目录（默认：仓库根目录）",
    )
    parser.add_argument(
        "--strict-catch",
        action="store_true",
        help="扫描 .ahk 裸 catch 块并输出每文件计数与总数（仅信息提示）",
    )
    parser.add_argument(
        "--fail-on-bare-catch",
        action="store_true",
        help="裸 catch 计数 > 0 时返回退出码 1",
    )
    args = parser.parse_args(argv)

    root = pathlib.Path(args.root).resolve()
    if not root.is_dir():
        print(f"[FAIL] text hygiene: root directory not found: {root}")
        return 1

    files = iter_files(root, SCAN_EXTENSIONS)
    problems: list[str] = []
    for path in files:
        problems.extend(check_file(path, root))

    failed = False
    if problems:
        failed = True
        affected = len({p.split(":", 1)[0] for p in problems})
        print(
            f"[FAIL] text hygiene: {len(problems)} issue(s) in {affected} file(s) "
            f"out of {len(files)} scanned"
        )
        for problem in problems:
            print(f"  - {problem}")
    else:
        print(f"[PASS] text hygiene: {len(files)} file(s) scanned, 0 issues")

    if args.strict_catch or args.fail_on_bare_catch:
        counts, total = scan_bare_catches(root)
        if args.strict_catch:
            print(f"[INFO] bare catch scan: {total} block(s) in {len(counts)} file(s)")
        for rel in sorted(counts):
            print(f"  - {rel}: {counts[rel]}")
        if total > 0 and args.fail_on_bare_catch:
            failed = True
            print(f"[FAIL] bare catch check: {total} bare catch block(s) found")
        elif total > 0:
            print(
                f"[WARN] bare catch check: {total} bare catch block(s) found "
                "(informational; pass --fail-on-bare-catch to fail)"
            )
        else:
            print("[PASS] bare catch check: 0 bare catch blocks")

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
