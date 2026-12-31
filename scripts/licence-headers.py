#!/usr/bin/env python3
"""Put the copyright and licence lines at the top of our source files.

--check changes nothing and fails when a header is missing. Files not committed yet count too. A file that already has a copyright or
SPDX line is left as it is, and other people's code in THIRD_PARTY is never given ours.
"""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

OWNER = "Copyright 2026 Petko D. Petkov (pdp)"
# The first folder a path is in decides; NOTICE says the same in words.
LICENCES = {
    "Enterprise/": "PolyForm-Small-Business-1.0.0",
    "Incubator/": "PolyForm-Noncommercial-1.0.0",
    "": "FSL-1.1-ALv2",
}
THIRD_PARTY = (
    "Shared/SurfaceEncoding/Sources/CSurfaceEncoding/openh264",
    "Shared/HubLink/Sources/CNoodleQUIC/msquic",
    "Sources/CPictures/stb",
    "Sources/CPictures/wuffs",
    "Sources/NoodleAppleRuntime/FoundationModelsUtilities",
    "Shared/Product/Sources/NoodleEmoji/Gemoji",
    "Sources/StableDiffusion",
)
# The languages whose comments start with //.
SUFFIXES = {".swift", ".c", ".h", ".m", ".mm", ".cpp", ".metal", ".cs", ".js", ".ts"}
# A notice in a comment near the top, not code or prose that says "copyright".
NOTICE = re.compile(rb"^\s*(//|/\*|\*).*(SPDX-License-Identifier:|Copyright\s+(\(c\)|\xc2\xa9|\d{4}))", re.I | re.M)
# Swift reads its tools version, and the shell its interpreter, from the first line only.
FIRST_LINE = re.compile(rb"(// ?swift-tools-version|#!)[^\n]*\n")


def covers(path):
    return Path(path).suffix in SUFFIXES and not any(path.startswith(folder + "/") for folder in THIRD_PARTY)


def with_header(path, data):
    if NOTICE.search(b"\n".join(data.split(b"\n")[:30])):
        return data
    licence = next(licence for folder, licence in LICENCES.items() if path.startswith(folder))
    header = f"// {OWNER}\n// SPDX-License-Identifier: {licence}\n\n".encode()
    if b"\r\n" in data:
        header = header.replace(b"\n", b"\r\n")
    first = FIRST_LINE.match(data)
    at = first.end() if first else 0
    return data[:at] + header + data[at:]


def git(*arguments):
    return subprocess.run(["git", *arguments], check=True, stdout=subprocess.PIPE).stdout.decode()


def files():
    paths = git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split("\0")
    return sorted(path for path in set(paths) if covers(path) and Path(path).is_file() and not Path(path).is_symlink())


def main():
    parser = argparse.ArgumentParser(description="Put the copyright and licence lines at the top of our source files.")
    parser.add_argument("--check", action="store_true", help="change nothing; fail when a header is missing")
    arguments = parser.parse_args()
    os.chdir(git("rev-parse", "--show-toplevel").strip())
    missing = []
    for path in files():
        data = Path(path).read_bytes()
        changed = with_header(path, data)
        if changed == data:
            continue
        missing.append(path)
        if not arguments.check:
            Path(path).write_bytes(changed)
        print(path)
    if arguments.check and missing:
        print(f"{len(missing)} without a licence header. Add them with: python3 scripts/licence-headers.py")
        sys.exit(1)
    print("Every file has its licence header." if not missing else f"Added {len(missing)} licence headers.")


if __name__ == "__main__":
    main()
