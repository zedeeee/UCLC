#!/usr/bin/env python3
"""
UCLC 依赖绑定（binding）版本与哈希锁校验脚本

读取 deps.lock.json，对 dependencies 中每个带 `binding` 的依赖检查：
  a) binding 为对象，含非空字符串 target_path、version 与 64 位十六进制 sha256_lf
  b) binding.version 与依赖自身 version 一致
  c) target_path 为严格仓库相对路径（无前导 / 或 \\、无 :、无 .. 段、无 NUL）
  d) 目标文件按 CRLF -> LF 归一化后的 SHA-256 等于 binding.sha256_lf

未声明 `binding` 的依赖跳过，以保持锁文件可扩展。

退出码：
  0 = 全部通过
  1 = 校验失败（哈希不匹配、文件缺失或 schema 错误）
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import sys

DEFAULT_ROOT = pathlib.Path(__file__).resolve().parent.parent

SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")


def _configure_stdio() -> None:
    for stream in (sys.stdout, sys.stderr):
        try:
            if hasattr(stream, "reconfigure"):
                stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass


def _is_safe_rel_path(target_path: str) -> bool:
    if not target_path:
        return False
    if target_path.startswith("/") or target_path.startswith("\\"):
        return False
    if ":" in target_path:
        return False
    if "\x00" in target_path:
        return False
    parts = re.split(r"[\\/]+", target_path)
    if any(part == ".." for part in parts):
        return False
    return True


def check_dependency(root: pathlib.Path, dep: object) -> tuple[bool, str]:
    if not isinstance(dep, dict):
        return False, "dependency entry is not an object"
    name = dep.get("name")
    label = name if isinstance(name, str) and name else "<unnamed>"

    if "binding" not in dep:
        return True, f"{label}: no binding declared, skipped"

    binding = dep.get("binding")
    if not isinstance(binding, dict):
        return False, f"{label}: binding must be an object"

    target_path = binding.get("target_path")
    version = binding.get("version")
    sha256_lf = binding.get("sha256_lf")

    if not isinstance(target_path, str) or not target_path:
        return False, f"{label}: binding.target_path must be a non-empty string"
    if not isinstance(version, str) or not version:
        return False, f"{label}: binding.version must be a non-empty string"
    if not isinstance(sha256_lf, str) or not SHA256_RE.match(sha256_lf):
        return False, f"{label}: binding.sha256_lf must be a 64-char hex string"

    dep_version = dep.get("version")
    if version != dep_version:
        return (
            False,
            f"{label}: binding.version ({version!r}) != dependency version ({dep_version!r})",
        )

    if not _is_safe_rel_path(target_path):
        return False, f"{label}: unsafe binding.target_path: {target_path!r}"

    target_file = root / target_path
    if not target_file.is_file():
        return False, f"{label}: binding target file not found: {target_path}"

    try:
        data = target_file.read_bytes()
    except OSError as exc:
        return False, f"{label}: cannot read binding target {target_path}: {exc}"

    normalized = data.replace(b"\r\n", b"\n")
    actual = hashlib.sha256(normalized).hexdigest()
    expected = sha256_lf.lower()
    if actual != expected:
        return (
            False,
            f"{label}: binding hash mismatch for {target_path}: "
            f"expected {expected}, got {actual}",
        )

    return True, f"{label}: binding {target_path} @ {version} sha256_lf={actual}"


def main(argv: list[str] | None = None) -> int:
    _configure_stdio()

    parser = argparse.ArgumentParser(
        description="UCLC 依赖绑定版本与 LF 归一化 SHA-256 锁校验"
    )
    parser.add_argument(
        "--root",
        default=str(DEFAULT_ROOT),
        help="仓库根目录（默认：脚本上两级目录）",
    )
    parser.add_argument(
        "--lock",
        default=None,
        help="锁文件路径（默认：<root>/deps.lock.json）",
    )
    args = parser.parse_args(argv)

    root = pathlib.Path(args.root).resolve()
    if not root.is_dir():
        print(f"[FAIL] binding lock: root directory not found: {root}")
        return 1

    lock_path = (
        pathlib.Path(args.lock).resolve()
        if args.lock
        else (root / "deps.lock.json")
    )

    try:
        raw = lock_path.read_text(encoding="utf-8")
    except OSError as exc:
        print(f"[FAIL] binding lock: cannot read lockfile {lock_path}: {exc}")
        return 1
    except UnicodeDecodeError as exc:
        print(f"[FAIL] binding lock: invalid UTF-8 in {lock_path}: {exc}")
        return 1

    try:
        lock = json.loads(raw)
    except json.JSONDecodeError as exc:
        print(f"[FAIL] binding lock: invalid JSON in {lock_path}: {exc}")
        return 1

    if not isinstance(lock, dict):
        print(f"[FAIL] binding lock: lockfile root must be an object: {lock_path}")
        return 1

    deps = lock.get("dependencies")
    if not isinstance(deps, list):
        print("[FAIL] binding lock: 'dependencies' must be a list")
        return 1

    failed = False
    checked = 0
    for dep in deps:
        ok, message = check_dependency(root, dep)
        if ok:
            if "no binding declared" not in message:
                checked += 1
            print(f"[PASS] binding lock: {message}")
        else:
            failed = True
            print(f"[FAIL] binding lock: {message}")

    if failed:
        print("[FAIL] binding lock: one or more binding checks failed")
        return 1

    print(f"[PASS] binding lock: {checked} binding(s) verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
