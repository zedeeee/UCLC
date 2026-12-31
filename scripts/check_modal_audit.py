#!/usr/bin/env python3
"""
UCLC AHK v2 模态控制静态审计脚本

检查两类规则：
1. 子窗口 Gui(...) 模态规范：
   - 排除明确声明的顶层独立窗口（如 AboutGUI / SettingsView / Updater 顶层窗口）
   - 每个二级弹窗必须包含 +Owner，且所在函数/方法内同时存在 Opt("+Disabled") 与 Opt("-Disabled")
2. GUI 上下文内的 MsgBox(...) 模态规范：
   - 在 SettingsController / SettingsModel 等拥有设置主窗口上下文的类方法内，
     禁止直接调用无 Owner 绑定的裸 MsgBox(...)；
     必须通过 ShowModalMsgBox(...) 或显式在 Options 参数中包含 Owner。

退出码：
  0 = 全部通过
  1 = 发现模态违规
"""

from __future__ import annotations

import pathlib
import re
import sys
from dataclasses import dataclass

ROOT = pathlib.Path(__file__).resolve().parent.parent
EXCLUDE_DIRS = {".git", ".vscode", "scratch", "test", "tests", "dist", ".agmux-worktrees", "__pycache__", "Bifrost"}

# 明确允许独立存在、不隶属于父配置窗口的顶层窗口特征（文件名 + 类名/函数名）
TOP_LEVEL_GUI_ALLOWLIST = {
    ("src/shell/TrayShell.ahk", "AboutGUI.__New"),
    ("src/ui/SettingsShell.ahk", "SettingsShellGui.__New"),
    ("Lib/UCLC_Updater.ahk", "UpdateManager"),
    ("Lib/UCLC_Updater.ahk", "ShowUpdateDialog"),
    ("Lib/UCLC_Updater.ahk", "DownloadAndInstall"),
}

# 处于这些类内部时，所有 MsgBox 必须绑定 Owner（或改用 ShowModalMsgBox）
MODAL_REQUIRED_CLASSES = {
    "SettingsController",
    "SettingsModel",
    "SettingsShell",
    "CmdImportModal",
    "CommandsPage",
    "IntegrationHostPage",
    "GeneralPage",
    "AdvancedPage",
    "CatiaMButtonPage",
    "AutoImePage",
    "EverythingSettingsPage",
    "SystemHotkeysSettingsPage",
    "CatiaEnginePage",
    "HudSettingsPage",
    "ActionsPage",
}


@dataclass
class Violation:
    file: str
    line: int
    scope: str
    rule: str
    detail: str


def strip_comment(line: str) -> str:
    """移除 AHK 行尾分号注释（保留引号内分号）。"""
    in_dq = False
    in_sq = False
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if ch == "`":
            escaped = True
            continue
        if ch == '"' and not in_sq:
            in_dq = not in_dq
        elif ch == "'" and not in_dq:
            in_sq = not in_sq
        elif ch == ";" and not in_dq and not in_sq:
            if idx == 0 or line[idx - 1].isspace():
                return line[:idx]
    return line


def iter_ahk_files(root: pathlib.Path | None = None) -> list[pathlib.Path]:
    base_root = ROOT if root is None else root.resolve()
    files: list[pathlib.Path] = []
    for p in base_root.rglob("*.ahk"):
        if any(part in EXCLUDE_DIRS for part in p.relative_to(base_root).parts):
            continue
        files.append(p)
    return sorted(files)


def find_matching_paren(text: str, start_idx: int) -> int:
    depth = 0
    in_dq = False
    in_sq = False
    escaped = False
    for idx in range(start_idx, len(text)):
        ch = text[idx]
        if escaped:
            escaped = False
            continue
        if ch == "`":
            escaped = True
            continue
        if ch == '"' and not in_sq:
            in_dq = not in_dq
        elif ch == "'" and not in_dq:
            in_sq = not in_sq
        elif not in_dq and not in_sq:
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    return idx
    return -1


def strip_strings(line: str) -> str:
    """将引号内字符串替换为等长空格，防止 Format("{}") 等字面量干扰花括号层级统计。"""
    out: list[str] = []
    in_dq = False
    in_sq = False
    escaped = False
    for ch in line:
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
            out.append('"')
        elif ch == "'" and not in_dq:
            in_sq = not in_sq
            out.append("'")
        elif in_dq or in_sq:
            out.append(" ")
        else:
            out.append(ch)
    return "".join(out)


def audit_file(path: pathlib.Path) -> list[Violation]:
    rel = path.relative_to(ROOT).as_posix()
    raw_lines = path.read_text(encoding="utf-8-sig", errors="replace").splitlines()
    code_lines = [strip_comment(l) for l in raw_lines]

    violations: list[Violation] = []

    # 简易花括号作用域跟踪：识别 class 名与 method/function 块
    brace_depth = 0
    current_class: str | None = None
    class_depth: int | None = None
    current_func: str | None = None
    func_depth: int | None = None
    func_start_line = 0
    func_body_lines: list[tuple[int, str]] = []

    class_re = re.compile(r"^\s*class\s+([A-Za-z0-9_]+)\b")
    func_re = re.compile(r"^\s*(?:static\s+)?([A-Za-z0-9_]+)\s*\([^;]*\)\s*\{")

    def flush_func(scope_name: str, body: list[tuple[int, str]]) -> None:
        if not body:
            return
        full_text = "\n".join(txt for _, txt in body)

        # 规则 1：检查子窗口 Gui(...) 创建
        for lineno, line in body:
            for m in re.finditer(r"(?<![A-Za-z0-9_])Gui\s*\(", line):
                # 排除 super.__New / extends Gui / 注释
                prefix = line[: m.start()].rstrip()
                if prefix.endswith("extends"):
                    continue
                if any(
                    rel == f and (scope_name == sc or scope_name.startswith(sc + "."))
                    for f, sc in TOP_LEVEL_GUI_ALLOWLIST
                ):
                    continue
                end_idx = find_matching_paren(line, m.end() - 1)
                call_args = line[m.end() : end_idx] if end_idx != -1 else line[m.end() :]
                missing: list[str] = []
                if "+Owner" not in call_args and "Owner" not in call_args:
                    missing.append("+Owner")
                if '+Disabled' not in full_text:
                    missing.append('Opt("+Disabled")')
                if '-Disabled' not in full_text:
                    missing.append('Opt("-Disabled")')
                if missing:
                    violations.append(
                        Violation(
                            file=rel,
                            line=lineno,
                            scope=scope_name,
                            rule="SUB_GUI_MODAL",
                            detail="二级 Gui 缺少模态要素: " + ", ".join(missing),
                        )
                    )

        # 规则 2：检查 GUI 类内部的 MsgBox(...) 调用
        cls_name = scope_name.split(".")[0] if "." in scope_name else ""
        if cls_name in MODAL_REQUIRED_CLASSES and not scope_name.endswith(".ShowModalMsgBox"):
            for lineno, line in body:
                for m in re.finditer(r"(?<![A-Za-z0-9_])MsgBox\s*\(", line):
                    # 允许 ShowModalMsgBox 封装
                    prefix = line[: m.start()]
                    if prefix.endswith("ShowModal"):
                        continue
                    end_idx = find_matching_paren(line, m.end() - 1)
                    call_args = line[m.end() : end_idx] if end_idx != -1 else line[m.end() :]
                    # 检查参数中是否包含 Owner 或 owner_opt
                    if "Owner" not in call_args and "owner_opt" not in call_args:
                        violations.append(
                            Violation(
                                file=rel,
                                line=lineno,
                                scope=scope_name,
                                rule="MSGBOX_MODAL",
                                detail="MsgBox 未绑定 Owner（应使用 ShowModalMsgBox 或传入 Owner<hwnd>）",
                            )
                        )

    for idx, line in enumerate(code_lines, start=1):
        structural = strip_strings(line)
        open_braces = structural.count("{")
        close_braces = structural.count("}")

        cm = class_re.match(structural)
        if cm and open_braces > 0:
            current_class = cm.group(1)
            class_depth = brace_depth + 1
        else:
            fm = func_re.match(structural)
            if fm and current_func is None:
                # 仅捕获顶层函数或类一级方法（嵌套闭包并入外层方法一起审计）
                if (current_class is None and brace_depth == 0) or (
                    current_class is not None and brace_depth == class_depth
                ):
                    fname = fm.group(1)
                    if fname not in {"if", "for", "while", "loop", "switch", "catch", "try"}:
                        current_func = f"{current_class}.{fname}" if current_class else fname
                        func_depth = brace_depth + 1
                        func_start_line = idx
                        func_body_lines = []

        if current_func is not None:
            func_body_lines.append((idx, line))

        brace_depth += open_braces - close_braces

        if current_func is not None and brace_depth < (func_depth or 0):
            flush_func(current_func, func_body_lines)
            current_func = None
            func_depth = None
            func_body_lines = []

        if current_class is not None and brace_depth < (class_depth or 0):
            current_class = None
            class_depth = None

    return violations


def main() -> int:
    for _stream in (sys.stdout, sys.stderr):
        if hasattr(_stream, "reconfigure"):
            _stream.reconfigure(encoding="utf-8", errors="replace")

    all_violations: list[Violation] = []
    files = iter_ahk_files()
    for f in files:
        all_violations.extend(audit_file(f))

    if not all_violations:
        print(f"[PASS] 模态审计通过：共扫描 {len(files)} 个 AHK 文件，0 项违规。")
        return 0

    print(f"[FAIL] 模态审计发现 {len(all_violations)} 项违规：")
    for v in all_violations:
        print(f"  - {v.file}:{v.line} [{v.rule}] ({v.scope}) {v.detail}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
