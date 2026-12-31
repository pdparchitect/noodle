"""Release packaging owns just its temporary source, even if the compiler fails."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("release_stamp", ROOT / "scripts/with-release-stamp.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleaseStampTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.source = Path(folder.name) / "ReleaseStamp.swift"
        source = patch.object(release, "SOURCE", self.source)
        source.start()
        self.addCleanup(source.stop)

    def test_swift_and_xcode_builds_remove_the_stamp_on_success_and_failure(self):
        def compile(command):
            self.assertIn("NOODLE_RELEASE_STAMP", " ".join(command))
            self.assertIn("release, commit ", self.source.read_text())
            return subprocess.CompletedProcess(command, status)

        for driver, status in [("swift", 0), ("xcodebuild", 7)]:
            with self.subTest(driver=driver), patch.object(release, "stamp", return_value=b"release, commit abc"), \
                    patch.object(release.subprocess, "run", side_effect=compile):
                self.assertEqual(release.main([driver, "build"]), status)
                self.assertFalse(self.source.exists())

    def test_a_missing_build_tool_leaves_no_stamp(self):
        with patch.object(release, "stamp", return_value=b"stamp"), \
                patch.object(release.subprocess, "run", side_effect=FileNotFoundError):
            with self.assertRaises(FileNotFoundError):
                release.main(["swift", "build"])
        self.assertFalse(self.source.exists())

    def test_an_existing_file_is_never_replaced(self):
        self.source.write_bytes(b"other build")
        with patch.object(release, "stamp", return_value=b"new stamp"):
            with self.assertRaises(FileExistsError):
                release.main(["swift", "build"])
        self.assertEqual(self.source.read_bytes(), b"other build")
