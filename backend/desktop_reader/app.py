"""Compatibility launcher for the native desktop reader in a source checkout."""

from __future__ import annotations

import os
import sys
from pathlib import Path


def main(argv: list[str] | None = None) -> None:
    launcher = Path(__file__).resolve().parents[2] / "run_gui.sh"
    if not launcher.is_file():
        raise SystemExit("Launch the native reader with ./run_gui.sh from the source checkout.")
    os.execv(launcher, [str(launcher), *(sys.argv[1:] if argv is None else argv)])
