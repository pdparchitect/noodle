#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Give just one release build its product versions and checkout identity."""

import datetime
import re
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "Shared/Product/Sources/BuildInformation/ReleaseStamp.swift"


def stamp():
    def git(*args):
        return subprocess.check_output(["git", "-c", f"safe.directory={ROOT}", "-C", ROOT, *args], text=True).strip()

    commit = git("rev-parse", "--verify", "HEAD")
    changed = "modified" if git("status", "--porcelain") else "clean"
    date = datetime.datetime.now(datetime.timezone.utc).date()
    lines = [
        "#if NOODLE_RELEASE_STAMP",
        "enum Stamp {",
        f'    static let build = "release, commit {commit}, tree {changed}, built {date}"',
    ]
    for product, folder in (("noodle", ""), ("server", "Server"), ("terminal", "Terminal"),
                            ("computer", "Computer"), ("browser", "Browser")):
        file = ROOT / folder / "VERSION"
        version = file.read_text(encoding="utf-8").strip()
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
            raise ValueError(f"Invalid version in {file}")
        lines.append(f'    static let {product} = "{version}"')
    return "\n".join(lines + ["}", "#endif", ""]).encode()


def main(command, runner=None):
    if command[0] == "swift":
        command.extend(["-Xswiftc", "-DNOODLE_RELEASE_STAMP"])
    elif command[0] == "xcodebuild":
        command.insert(1, "OTHER_SWIFT_FLAGS=$(inherited) -DNOODLE_RELEASE_STAMP")
    else:
        raise ValueError("Expected swift or xcodebuild")
    content = stamp()
    # The checked-in development source stays untouched. An overlapping build or
    # a pre-existing file must never be overwritten or deleted by this one.
    output = SOURCE.open("xb")
    try:
        with output:
            output.write(content)
        return runner(command) if runner else subprocess.run(command).returncode
    finally:
        if SOURCE.exists() and SOURCE.read_bytes() == content:
            SOURCE.unlink()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
