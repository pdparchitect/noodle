# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"


@unittest.skipUnless(os.name == "nt", "Windows job objects")
class WindowsBuildTimeoutTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.log = Path(folder.name) / "attempt log"
        self.build = runpy.run_path(str(SCRIPTS / "windows-swift-build.py"))["build"]

    def run_build(self, mode):
        return self.build([sys.executable, __file__, "--fake", str(self.log), mode], 3)

    def test_failure_is_not_retried(self):
        self.assertEqual(self.run_build("fail"), 7)
        self.assertEqual(self.log.read_text(), "start\n")

    def test_timeout_kills_descendants_before_retry(self):
        self.assertEqual(self.run_build("recover"), 0)
        first, pid, second = self.log.read_text().splitlines()
        self.assertEqual((first, second), ("start", "start"))
        self.assertFalse(running(int(pid)))

    def test_two_timeouts_stop_and_remove_stamp(self):
        import unittest.mock as mock
        stamp = runpy.run_path(str(SCRIPTS / "with-release-stamp.py"))["main"]
        source = self.log.with_name("ReleaseStamp.swift")
        with mock.patch.dict(stamp.__globals__, SOURCE=source, stamp=lambda: b"test"):
            def run(command):
                self.assertIn("-DNOODLE_RELEASE_STAMP", command)
                self.assertTrue(source.exists())
                return self.run_build("freeze")
            self.assertEqual(stamp(["swift", "build"], run), 124)
        self.assertFalse(source.exists())
        lines = self.log.read_text().splitlines()
        self.assertEqual(lines[::2], ["start", "start"])
        self.assertEqual(len(lines), 4)
        for pid in lines[1::2]:
            self.assertFalse(running(int(pid)))


def running(pid):
    import ctypes
    handle = ctypes.windll.kernel32.OpenProcess(0x100000, False, pid)
    if not handle:
        return False
    try:
        return ctypes.windll.kernel32.WaitForSingleObject(handle, 0) == 258
    finally:
        ctypes.windll.kernel32.CloseHandle(handle)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--fake"]:
        log = Path(sys.argv[2])
        mode = sys.argv[3]
        previous = log.read_text().splitlines() if log.exists() else []
        with log.open("a") as file:
            print("start", file=file, flush=True)
            if mode == "fail":
                sys.exit(7)
            if previous and mode == "recover":
                sys.exit(1 if running(int(previous[1])) else 0)
            child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
            print(child.pid, file=file, flush=True)
            child.wait()
        sys.exit(8)
    unittest.main()
