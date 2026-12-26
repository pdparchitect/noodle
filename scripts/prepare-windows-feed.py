#!/usr/bin/env python3
"""Writes appcast-windows.xml, Noodle for Windows' update feed, for WinSparkle.

One item for the release, with an MSI for each processor, each signed with Ed25519 by the Windows key
(WINSPARKLE_PRIVATE_KEY: base64 of the 32-byte seed, as Sparkle's generate_keys -x exports it), never the Mac's.
Each signature is checked against the public key the app carries, in Updater.swift, before the feed is written, so a
feed the app would refuse is never published. Signing uses OpenSSL 3, as on GitHub's Ubuntu runners.
"""
import argparse
import base64
import email.utils
import os
from pathlib import Path
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
RELEASES = "https://github.com/pdparchitect/noodle/releases/download"
UPDATER = ROOT / "Windows/Sources/NoodleWindows/Updater.swift"
# WinSparkle's names for the processors, and the release's.
PROCESSORS = {"windows-arm64": "arm64", "windows-x64": "x86_64"}
# For WinSparkle's own handling; Noodle runs msiexec with fixed arguments itself, as the feed is not signed.
INSTALLER_ARGUMENTS = "/passive"
# PKCS#8 for an Ed25519 key, before its 32-byte seed.
PKCS8_PREFIX = bytes.fromhex("302e020100300506032b657004220420")


def app_public_key(source=UPDATER):
    match = re.search(r'static let publicKey = "([^"]*)"', source.read_text())
    if not match:
        raise ValueError(f"{source} has no publicKey")
    return match.group(1)


def seed(private_key):
    """The 32-byte seed from Sparkle's export: the seed, or the seed and public key together."""
    raw = base64.b64decode(private_key.strip(), validate=True)
    if len(raw) not in (32, 64):
        raise ValueError("The Windows update key must be base64 of a 32-byte Ed25519 seed.")
    return raw[:32]


def openssl(*arguments, data=None):
    return subprocess.run(["openssl", *arguments], input=data, capture_output=True, check=True).stdout


def sign_and_check(files, private_key, public_key):
    """Each file's base64 signature, after checking it with `public_key`, the one the app carries."""
    if not public_key:
        raise ValueError("Updater.swift has no public key yet, so the app would refuse every update.")
    with tempfile.TemporaryDirectory() as folder:
        key = Path(folder, "key.der")
        descriptor = os.open(key, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(PKCS8_PREFIX + seed(private_key))
        derived = openssl("pkey", "-inform", "DER", "-in", str(key), "-pubout", "-outform", "DER")[-32:]
        if base64.b64encode(derived).decode() != public_key:
            raise ValueError("The Windows update key does not match the public key in Updater.swift.")
        public = Path(folder, "public.der")
        public.write_bytes(openssl("pkey", "-inform", "DER", "-in", str(key), "-pubout", "-outform", "DER"))
        signatures = {}
        for path in files:
            signature = openssl("pkeyutl", "-sign", "-keyform", "DER", "-inkey", str(key), "-rawin", "-in", str(path))
            if len(signature) != 64:
                raise ValueError(f"OpenSSL did not sign {path.name} with Ed25519.")
            sigfile = Path(folder, "signature")
            sigfile.write_bytes(signature)
            openssl("pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(public), "-rawin",
                    "-in", str(path), "-sigfile", str(sigfile))
            signatures[path] = base64.b64encode(signature).decode()
        return signatures


def feed(version, installers, signatures, base_url, date=None):
    """The feed's XML: `installers` maps WinSparkle's processor names to the MSI files."""
    ET.register_namespace("sparkle", SPARKLE)
    s = "{" + SPARKLE + "}"
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Noodle for Windows"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Noodle {version}"
    ET.SubElement(item, "pubDate").text = date or email.utils.formatdate(usegmt=True)
    ET.SubElement(item, s + "version").text = version
    ET.SubElement(item, s + "shortVersionString").text = version
    for os_name, path in installers.items():
        ET.SubElement(item, "enclosure", {
            "url": f"{base_url}/{path.name}",
            s + "os": os_name,
            "length": str(path.stat().st_size),
            "type": "application/x-msi",
            s + "installerArguments": INSTALLER_ARGUMENTS,
            s + "edSignature": signatures[path],
        })
    ET.indent(rss)
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True) + b"\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--dist", required=True, type=Path, help="the folder with Noodle-windows-ARCH.msi for each processor")
    parser.add_argument("--key-file", required=True, type=Path, help="WINSPARKLE_PRIVATE_KEY, written to a file only its owner reads")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--base-url", help="where the MSIs are served; the release's downloads unless testing")
    parser.add_argument("--public-key", help="for a test feed only: the test key's public half instead of the app's")
    arguments = parser.parse_args()
    if not re.fullmatch(r"\d+\.\d+\.\d+", arguments.version):
        raise SystemExit(f"Invalid version: {arguments.version}")
    installers = {os_name: arguments.dist / f"Noodle-windows-{arch}.msi" for os_name, arch in PROCESSORS.items()}
    installers = {os_name: path for os_name, path in installers.items() if path.exists() or arguments.base_url is None}
    if not installers:
        raise SystemExit("No installers found.")
    signatures = sign_and_check(installers.values(), arguments.key_file.read_text(),
                                arguments.public_key if arguments.public_key is not None else app_public_key())
    base_url = arguments.base_url or f"{RELEASES}/v{arguments.version}"
    arguments.output.write_bytes(feed(arguments.version, installers, signatures, base_url))
    print(f"Wrote {arguments.output} with {', '.join(installers)}")


if __name__ == "__main__":
    main()
