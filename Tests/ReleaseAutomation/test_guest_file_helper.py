import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(shutil.which('go'), 'Go is not installed')
class GuestFileHelperTests(unittest.TestCase):
    def test_the_helper_builds_for_every_computer(self):
        """Noodle Computer builds it for Arm alone; Noodle Server Computer's release for Intel too."""
        with tempfile.TemporaryDirectory() as directory:
            for arch in ('arm64', 'amd64'):
                subprocess.run(['go', 'build', '-o', str(Path(directory) / arch), str(ROOT / 'Computer/GuestFiles/main.go')],
                               env={**os.environ, 'CGO_ENABLED': '0', 'GOOS': 'linux', 'GOARCH': arch}, check=True)


if __name__ == '__main__':
    unittest.main()
