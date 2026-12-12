"""Measure local worker round trips, including pipes and JSON, without touching the user library.

Run from backend with .venv/bin/python scripts/benchmark_reader.py.
Requires the bundled model to be cached locally. No network or sound output.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from statistics import median
from time import perf_counter

from pypdf import PdfWriter
from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

ROOT = Path(__file__).resolve().parents[1]


def fixture(path: Path, count: int) -> None:
    writer = PdfWriter()
    font = writer._add_object(DictionaryObject({
        NameObject("/Type"): NameObject("/Font"),
        NameObject("/Subtype"): NameObject("/Type1"),
        NameObject("/BaseFont"): NameObject("/Helvetica"),
    }))
    for day in range(1, count + 1):
        page = writer.add_blank_page(width=612, height=792)
        page[NameObject("/Resources")] = DictionaryObject({
            NameObject("/Font"): DictionaryObject({NameObject("/F1"): font}),
        })
        lines = " ".join(
            f"(On day {day} the crew recorded the weather at station {j}. The wind came from the east.) Tj T*"
            for j in range(42)
        )
        stream = DecodedStreamObject()
        stream.set_data(f"BT /F1 11 Tf 50 742 Td 16 TL {lines} ET".encode())
        page[NameObject("/Contents")] = writer._add_object(stream)
    writer.write(path)


def measure(process: subprocess.Popen, folder: Path) -> None:
    def call(op: str, **args) -> tuple[float, dict]:
        start = perf_counter()
        packet = json.dumps({"id": 1, "op": op, "args": args}) + "\n"
        process.stdin.write(packet.encode())
        process.stdin.flush()
        reply = json.loads(process.stdout.readline())
        elapsed = (perf_counter() - start) * 1000
        if "error" in reply:
            raise RuntimeError(reply["error"])
        return elapsed, reply["result"]

    call("init")
    opens = []
    for i in range(4):
        elapsed, book = call("open", document=i * 2 + 1, path=str(folder / "book.pdf"))
        if len(book["sections"]) != 120 or not all(s["chunks"] for s in book["sections"]):
            raise RuntimeError("Incomplete PDF extraction")
        opens.append(elapsed)
        call("open", document=i * 2 + 2, path=str(folder / "other.pdf"))
    print(f"First PDF open {opens[0]:.2f} ms, median of three reopens {median(opens[1:]):.2f} ms")

    timings = []
    for speed in (1, 1.25, 1.5, 1.75, 2, 1):
        elapsed, reply = call(
            "synthesize", voice="Easton", lang="en", speed=speed,
            text="A great reader lets you move from page to page and change the pace without missing a word.",
        )
        if not reply["wav"]:
            raise RuntimeError("No audio returned")
        timings.append(elapsed)
        print(f"Speech {speed:g}x {elapsed:.2f} ms")
    print(f"Median of four new speeds {median(timings[1:-1]):.2f} ms")


def main() -> None:
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        fixture(folder / "book.pdf", 120)
        fixture(folder / "other.pdf", 1)
        with subprocess.Popen(
            [sys.executable, "-m", "desktop_reader.worker"], cwd=ROOT,
            env=dict(os.environ, PHONON_LIBRARY_PATH=str(folder / "library.json")),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        ) as process:
            measure(process, folder)


if __name__ == "__main__":
    main()
