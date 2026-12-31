#!/usr/bin/env python3
"""Entry point for the CATIA V5 menu direct-ID monitor."""

from __future__ import annotations

import sys
from pathlib import Path

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from catia_menu_id.cli import main  # noqa: E402


if __name__ == "__main__":
    raise SystemExit(main())
