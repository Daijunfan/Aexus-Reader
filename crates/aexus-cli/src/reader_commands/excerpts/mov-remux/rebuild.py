#!/usr/bin/env python3
"""Build the pinned Win64 MOV helper on arm64 macOS in a scratch directory."""

import argparse
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import urllib.request

FFMPEG = "ffmpeg-8.1.4.tar.xz"
FFMPEG_URL = f"https://ffmpeg.org/releases/{FFMPEG}"
FFMPEG_SHA = "8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac"
FFMPEG_KEY = "FCF986EA15E6E293A5644F10B4322F04D67658D8"
ZIG = "zig-aarch64-macos-0.15.2.tar.xz"
ZIG_URL = f"https://ziglang.org/download/0.15.2/{ZIG}"
ZIG_SHA = "3cc2bab367e185cdfb27501c4b30b1b0653c28d9f73df8dc91488e66ece5fa6b"

ZIG_WRAPPER = """#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
args=()
for arg in "$@"; do
    case "$arg" in
        -Wl,--pic-executable,-e,mainCRTStartup) ;; # GNU ld workaround, unnecessary in Zig's COFF linker.
        *) args+=("$arg") ;;
    esac
done
exec "$root/zig-aarch64-macos-0.15.2/zig" cc -target x86_64-windows-gnu "${args[@]}"
"""


def sha256(file):
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def fetch(url, file, expected=None):
    if not file.exists():
        with urllib.request.urlopen(url, timeout=30) as response, file.open("wb") as stream:
            shutil.copyfileobj(response, stream)
    if expected and sha256(file) != expected:
        raise SystemExit(f"Unexpected SHA-256 for {file}")


def verify_source(root):
    archive = root / FFMPEG
    signature = archive.with_suffix(".xz.asc")
    key = root / "ffmpeg-devel.asc"
    fetch(FFMPEG_URL, archive, FFMPEG_SHA)
    fetch(FFMPEG_URL + ".asc", signature)
    fetch("https://ffmpeg.org/ffmpeg-devel.asc", key)
    with tempfile.TemporaryDirectory(prefix="ffmpeg-signing-", dir=root) as home:
        gpg = ["gpg", "--batch", "--homedir", home]
        try:
            subprocess.run([*gpg, "--import", key], check=True)
            status = subprocess.check_output(
                [*gpg, "--status-fd", "1", "--verify", signature, archive],
                text=True,
            )
            if f"[GNUPG:] VALIDSIG {FFMPEG_KEY} " not in status:
                raise SystemExit("FFmpeg signer fingerprint does not match")
        finally:
            subprocess.run(["gpgconf", "--homedir", home, "--kill", "all"], check=True)
    fetch(ZIG_URL, root / ZIG, ZIG_SHA)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("workdir", type=Path)
    root = parser.parse_args().workdir.resolve()
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise SystemExit("This build recipe requires arm64 macOS")
    root.mkdir(parents=True, exist_ok=True)
    source = root / "ffmpeg-8.1.4"
    toolchain = root / "zig-aarch64-macos-0.15.2"
    build = root / "windows-cli"
    if any(directory.exists() for directory in (source, toolchain, build)):
        raise SystemExit("Use a scratch directory without an existing build")
    verify_source(root)
    for archive in (FFMPEG, ZIG):
        subprocess.run(["tar", "-xf", root / archive, "-C", root], check=True)

    wrapper = root / "zig-mingw-cc"
    wrapper.write_text(ZIG_WRAPPER, encoding="utf-8")
    wrapper.chmod(0o755)
    zig = toolchain / "zig"
    build.mkdir()
    env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(root / "zig-global-cache"),
               ZIG_LOCAL_CACHE_DIR=str(root / "zig-local-cache"))
    configure = [
        source / "configure",
        "--disable-everything", "--disable-autodetect", "--disable-gpl", "--disable-nonfree",
        "--disable-network", "--disable-avdevice", "--disable-debug", "--disable-doc",
        "--disable-ffprobe", "--disable-ffplay", "--disable-x86asm", "--enable-small",
        "--enable-ffmpeg", "--enable-demuxer=mov", "--enable-muxer=mov", "--enable-protocol=file",
        f"--prefix={build}/stage", "--arch=x86_64", "--target-os=mingw64", "--enable-cross-compile",
        f"--cc={wrapper}", f"--ld={wrapper}", f"--cxx={zig} c++ -target x86_64-windows-gnu",
        f"--ar={zig} ar", f"--ranlib={zig} ranlib", "--disable-stripping",
        "--extra-cflags=-ffunction-sections -fdata-sections", "--extra-ldflags=-Wl,--gc-sections -Wl,-s",
    ]
    subprocess.run(configure, cwd=build, env=env, check=True)
    subprocess.run(["make", "-j4", "ffmpeg.exe"], cwd=build, env=env, check=True)
    binary = build / "ffmpeg.exe"
    print(f"{sha256(binary)}  {binary}")


if __name__ == "__main__":
    main()
