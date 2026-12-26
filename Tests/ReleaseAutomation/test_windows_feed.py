import base64
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("windows_feed", ROOT / "scripts/prepare-windows-feed.py")
feed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(feed)
S = "{" + feed.SPARKLE + "}"


def openssl_signs_ed25519():
    try:
        subprocess.run(["openssl", "genpkey", "-algorithm", "ed25519"], capture_output=True, check=True)
        return True
    except (OSError, subprocess.CalledProcessError):
        return False


def test_key():
    """A throwaway key: the base64 seed, as Sparkle exports one, and its public half."""
    pem = subprocess.run(["openssl", "genpkey", "-algorithm", "ed25519"], capture_output=True, check=True).stdout
    der = subprocess.run(["openssl", "pkey", "-outform", "DER"], input=pem, capture_output=True, check=True).stdout
    public = subprocess.run(["openssl", "pkey", "-pubout", "-outform", "DER"], input=pem, capture_output=True, check=True).stdout
    return base64.b64encode(der[-32:]).decode(), base64.b64encode(public[-32:]).decode()


@unittest.skipUnless(openssl_signs_ed25519(), "needs OpenSSL with Ed25519, as on the Ubuntu runners")
class WindowsFeedTests(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp())
        self.installers = {}
        for os_name, arch in feed.PROCESSORS.items():
            path = self.folder / f"Noodle-windows-{arch}.msi"
            path.write_bytes(f"installer for {arch}".encode())
            self.installers[os_name] = path

    def test_one_item_carries_a_signed_msi_for_each_processor(self):
        private, public = test_key()
        signatures = feed.sign_and_check(self.installers.values(), private, public)
        root = ET.fromstring(feed.feed("0.114.0", self.installers, signatures, f"{feed.RELEASES}/v0.114.0"))
        items = root.findall("channel/item")
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0].findtext(S + "version"), "0.114.0")
        enclosures = {e.get(S + "os"): e for e in items[0].findall("enclosure")}
        # Never an enclosure without sparkle:os, which WinSparkle takes for any processor.
        self.assertEqual(set(enclosures), {"windows-arm64", "windows-x64"})
        arm = enclosures["windows-arm64"]
        self.assertEqual(arm.get("url"), f"{feed.RELEASES}/v0.114.0/Noodle-windows-arm64.msi")
        self.assertEqual(arm.get("length"), str(self.installers["windows-arm64"].stat().st_size))
        self.assertEqual(arm.get(S + "installerArguments"), "/passive")
        self.assertEqual(len(base64.b64decode(arm.get(S + "edSignature"))), 64)
        self.assertNotEqual(arm.get(S + "edSignature"), enclosures["windows-x64"].get(S + "edSignature"))

    def test_a_key_that_does_not_match_the_apps_is_refused(self):
        private, _ = test_key()
        _, other = test_key()
        with self.assertRaises(ValueError):
            feed.sign_and_check(self.installers.values(), private, other)

    def test_without_the_apps_public_key_nothing_is_signed(self):
        private, _ = test_key()
        with self.assertRaises(ValueError):
            feed.sign_and_check(self.installers.values(), private, "")


class WindowsFeedKeyTests(unittest.TestCase):
    def test_only_a_32_byte_seed_or_seed_and_public_key_is_a_key(self):
        self.assertEqual(feed.seed(base64.b64encode(bytes(range(32))).decode()), bytes(range(32)))
        self.assertEqual(feed.seed(base64.b64encode(bytes(range(64))).decode()), bytes(range(32)))
        with self.assertRaises(ValueError):
            feed.seed(base64.b64encode(bytes(96)).decode())

    def test_the_public_key_is_read_from_the_app(self):
        source = Path(tempfile.mkdtemp()) / "Updater.swift"
        source.write_text('    static let publicKey = "abc="\n')
        self.assertEqual(feed.app_public_key(source), "abc=")
        # The app ships an Ed25519 public key, the one the feed is checked against before it is written.
        self.assertEqual(len(base64.b64decode(feed.app_public_key(), validate=True)), 32)


if __name__ == "__main__":
    unittest.main()
