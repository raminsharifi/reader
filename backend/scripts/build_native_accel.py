"""Compile the GIL-released C99 / Apple Accelerate WSOLA extension (`app._wsola_accel`).

Uses standard CPython headers from `sysconfig` with zero NumPy header dependencies
and installs the resulting shared library atomically via a temporary file.
"""

from __future__ import annotations

import os
import shlex
import shutil
import subprocess
import sys
import sysconfig
import tempfile
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parents[1]
SOURCE_PATH = BACKEND_DIR / "app" / "_wsola_accel.c"


def _resolve_compiler() -> list[str]:
    cc_env = os.environ.get("CC", "").strip()
    if cc_env:
        parts = shlex.split(cc_env)
        if parts and shutil.which(parts[0]):
            return parts

    sysconfig_cc = (sysconfig.get_config_var("CC") or "").strip()
    if sysconfig_cc:
        parts = shlex.split(sysconfig_cc)
        if parts and shutil.which(parts[0]):
            return parts

    for candidate in ("clang", "cc", "gcc"):
        found = shutil.which(candidate)
        if found:
            return [found]

    raise RuntimeError("No C compiler (clang, cc, or gcc) found on PATH.")


def build_native_accel(*, source_path: Path = SOURCE_PATH) -> Path:
    """Build `app/_wsola_accel<EXT_SUFFIX>` atomically and return its output path."""
    if not source_path.is_file():
        raise FileNotFoundError(f"Missing C extension source: {source_path}")

    ext_suffix = sysconfig.get_config_var("EXT_SUFFIX") or ".so"
    include_dir = sysconfig.get_path("include")
    if not include_dir or not Path(include_dir).is_dir():
        raise RuntimeError(f"CPython include directory not found: {include_dir!r}")

    target_path = source_path.parent / f"_wsola_accel{ext_suffix}"
    compiler = _resolve_compiler()

    flags: list[str] = [
        "-std=c99",
        "-O3",
        "-shared",
        "-fPIC",
        f"-I{include_dir}",
    ]

    if sys.platform == "darwin":
        plat = sysconfig.get_platform()
        if plat.endswith("-arm64"):
            flags.extend(["-arch", "arm64"])
        elif plat.endswith("-x86_64"):
            flags.extend(["-arch", "x86_64"])
        flags.extend([
            "-DACCELERATE_NEW_LAPACK=1",
            "-undefined",
            "dynamic_lookup",
            "-framework",
            "Accelerate",
        ])

    fd, tmp_str = tempfile.mkstemp(
        prefix="._wsola_accel.",
        suffix=ext_suffix,
        dir=str(target_path.parent),
    )
    os.close(fd)
    tmp_path = Path(tmp_str)

    try:
        cmd = [*compiler, *flags, str(source_path), "-o", str(tmp_path)]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            details = (proc.stderr or proc.stdout or "").strip()
            raise RuntimeError(
                f"Failed to compile {source_path.name} (exit {proc.returncode}): {details}"
            )
        if proc.stderr:
            sys.stderr.write(proc.stderr)
        os.replace(tmp_path, target_path)
    finally:
        tmp_path.unlink(missing_ok=True)

    return target_path


def main() -> None:
    built = build_native_accel()
    print(f"Built native WSOLA C accelerator: {built}")


if __name__ == "__main__":
    main()
