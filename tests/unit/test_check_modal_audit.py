from __future__ import annotations

import importlib.util
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT_PATH = pathlib.Path(__file__).resolve().parents[2] / "scripts" / "check_modal_audit.py"
VALID_AHK = "#Requires AutoHotkey v2.0\nSampleFunc() {\n    return 1\n}\n"


def load_audit_module():
    spec = importlib.util.spec_from_file_location("check_modal_audit_under_test", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def populate_repo(repo_root: pathlib.Path) -> None:
    for rel in (
        "UCLC.ahk",
        "Lib/Sample.ahk",
        "tests/foo.ahk",
        "dist/bar.ahk",
        ".agmux-worktrees/nested.ahk",
        "Lib/Bifrost/Bifrost.ahk",
    ):
        target = repo_root / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(VALID_AHK, encoding="utf-8", newline="\n")


class IterAhkFilesTests(unittest.TestCase):
    def test_ancestor_agmux_worktrees_does_not_exclude_repo(self) -> None:
        module = load_audit_module()
        with tempfile.TemporaryDirectory() as tmp:
            repo_root = pathlib.Path(tmp) / ".agmux-worktrees" / "repo"
            populate_repo(repo_root)

            files = module.iter_ahk_files(repo_root)

            rels = [p.relative_to(repo_root).as_posix() for p in files]
            self.assertEqual(rels, ["Lib/Sample.ahk", "UCLC.ahk"])
            self.assertEqual(files, sorted(files))

    def test_ancestor_test_and_dist_do_not_exclude_repo(self) -> None:
        module = load_audit_module()
        with tempfile.TemporaryDirectory() as tmp:
            repo_root = pathlib.Path(tmp) / "test" / "dist" / "repo"
            populate_repo(repo_root)

            files = module.iter_ahk_files(repo_root)

            rels = [p.relative_to(repo_root).as_posix() for p in files]
            self.assertEqual(rels, ["Lib/Sample.ahk", "UCLC.ahk"])
            self.assertEqual(files, sorted(files))


class CliSubprocessTests(unittest.TestCase):
    def test_cli_scans_repo_under_agmux_worktrees_ancestor(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo_root = pathlib.Path(tmp) / ".agmux-worktrees" / "repo"
            populate_repo(repo_root)
            copied_script = repo_root / "scripts" / "check_modal_audit.py"
            copied_script.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(SCRIPT_PATH, copied_script)

            proc = subprocess.run(
                [sys.executable, str(copied_script)],
                cwd=str(repo_root),
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
            )

            self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)
            self.assertIn("共扫描 2 个 AHK 文件", proc.stdout)


if __name__ == "__main__":
    unittest.main()
