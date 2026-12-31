#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Rehearse the Terminal channel locally with fake archives, git and gh."""

import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class TerminalReleaseTests(unittest.TestCase):
    def test_channel_publishes_manifest_only_after_archives(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "scripts"
            scripts.mkdir()
            publish = scripts / "publish-terminal-release.sh"
            shutil.copyfile(ROOT / "scripts" / publish.name, publish)
            version = root / "Terminal/VERSION"
            version.parent.mkdir()
            notes = root / "notes.md"
            notes.write_text("Test release")
            assets = root / "dist/terminal-1.10.0"
            assets.mkdir(parents=True)
            for suffix in ["arm64.zip", "linux-arm64.tar.gz", "linux-x86_64.tar.gz", "windows-arm64.zip", "windows-x86_64.zip"]:
                archive = assets / ("Noodle-Terminal-" + suffix)
                archive.write_bytes(b"fixture")
                digest = hashlib.sha256(archive.read_bytes()).hexdigest()
                (assets / (archive.name + ".sha256")).write_text(f"{digest}  {archive.name}\n")

            # Only these stand-ins receive the release commands. No credentials or repository are needed.
            fake = scripts / "gh"
            fake.write_text(r'''#!/bin/sh
echo "$*" >> "$LOG"
case "$1 $2 $3" in
  "api repos/pdparchitect/noodle --jq") echo false ;;
  "release view terminal-latest") echo "$PREVIOUS" ;;
  "release view "*) exit 1 ;;
  "release upload terminal-latest") if [ "$FAIL" = 1 ]; then exit 1; fi ;;
esac
''')
            fake.chmod(0o755)
            git = scripts / "git"
            git.write_text("#!/bin/sh\necho fixture\n")
            git.chmod(0o755)
            manifest = assets / "manifest.json"
            log = root / "commands"
            env = dict(PATH=f"{scripts}:/usr/bin:/bin", HOME=directory, LOG=str(log))

            def run(previous="", value="1.10.0", fail=False, success=True):
                version.write_text(value + "\n")
                log.write_text("")
                manifest.unlink(missing_ok=True)
                result = subprocess.run(["zsh", "-f", publish, value, notes], capture_output=True, cwd=root,
                                        env=dict(env, PREVIOUS=previous, FAIL=str(int(fail))))
                self.assertEqual(result.returncode == 0, success, result.stderr)
                return log.read_text().splitlines()

            for previous in ("", "Noodle Terminal 1.9.9"):
                commands = run(previous)
                self.assertEqual(json.loads(manifest.read_bytes()), {"version": "1.10.0"})
                advertised = [cmd for cmd in commands if "manifest.json" in cmd]
                self.assertEqual(len(advertised), 1)
                if previous:
                    self.assertTrue(advertised[0].startswith("release upload terminal-latest "))
                    self.assertIn("--clobber", advertised[0])
                    self.assertIn("linux-arm64.tar.gz", commands[commands.index(advertised[0]) - 1])
                else:
                    self.assertTrue(advertised[0].startswith("release create terminal-latest "))
                    self.assertIn("--draft", advertised[0])
            failed = run("Noodle Terminal 1.9.9", fail=True, success=False)
            self.assertFalse(any("manifest.json" in cmd for cmd in failed))
            run("Noodle Terminal 2.0.0", success=False)
            self.assertFalse(manifest.exists())
            for invalid in ["1.10.0-beta", "01.10.0", "1.10.0\n", "1234567890.0.0"]:
                self.assertFalse(run(value=invalid, success=False))


if __name__ == "__main__":
    unittest.main()
