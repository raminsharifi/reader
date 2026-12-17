#!/usr/bin/env python3
"""Summarize one build's complete device or simulator smoke logs. Use separate invocations per build."""
import argparse
import math
import re
import statistics
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--device", action="store_true", help="require physical iPad logs without the simulator loopback")
parser.add_argument("logs", nargs="+", type=Path)
args = parser.parse_args()
pattern = re.compile(
    r"^TIMING (Local Battery Saver|Local Studio) play-to-playing ms "
    r"\[fresh session, 5 warm\] \[([0-9, ]+)\], unpaced seconds ([0-9.]+), "
    r"audio seconds ([0-9.]+), RTF ([0-9.]+)$", re.MULTILINE)
samples = {"Local Battery Saver": [], "Local Studio": []}
for path in args.logs:
    text = path.read_text()
    entries = pattern.findall(text)
    complete = ("Checking iPad" in text and "PROFILE Local Studio" in text) if args.device else "PASS Homelab" in text
    if ("FAIL " in text or not complete or
            sorted(row[0] for row in entries) != sorted(samples)):
        parser.error(f"{path} failed or is incomplete")
    for profile, starts, elapsed, audio, rtf in entries:
        values = [int(item) for item in starts.split(",")]
        if len(values) != 6 or not math.isclose(float(elapsed) / float(audio), float(rtf)):
            parser.error(f"{path} malformed timing sample")
        samples[profile].append((values, float(rtf)))

for profile, runs in samples.items():
    fresh = [values[0] for values, _ in runs]
    warm = sorted(v for values, _ in runs for v in values[1:])
    p95 = warm[math.ceil(len(warm) * .95) - 1]
    factors = [round(rtf, 4) for _, rtf in runs]
    print(f"{profile}: fresh session ms {fresh}, warm n={len(warm)} "
          f"median/p95 ms {statistics.median(warm):g}/{p95}, RTF {factors}")
