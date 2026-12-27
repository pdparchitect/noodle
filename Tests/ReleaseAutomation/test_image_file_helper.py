from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ImageFileHelperTests(unittest.TestCase):
    def test_the_images_check_finds_the_production_installer(self):
        """The check reads the script out of the Swift source, and otherwise runs only when images are released."""
        subprocess.run([sys.executable, str(ROOT / 'Computer/Images/tests/file-user.py'), 'docker'], check=True)


if __name__ == '__main__':
    unittest.main()
