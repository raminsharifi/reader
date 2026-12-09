"""Allow launching the standalone desktop reader via `python -m desktop_reader`."""

from __future__ import annotations

from desktop_reader.app import main

if __name__ == "__main__":
    raise SystemExit(main())
