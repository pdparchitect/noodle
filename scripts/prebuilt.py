#!/usr/bin/env python3
"""What takes hours to build is built once for what it is built from, published to GHCR, and fetched by releases.

Usage:
  prebuilt.py key NAME              what NAME is built from, as a short checksum
  prebuilt.py image NAME ARCH       where NAME for ARCH is published, as ghcr.io/...:KEY-ARCH
  prebuilt.py exists NAME ARCH      exits 0 when it is published, 1 when not
  prebuilt.py fetch NAME ARCH DEST  unpacks it into DEST, or fails saying which workflow publishes it

A build is published as an image of one layer from scratch, which holds its files. Anyone can fetch it: the
package is public, and the token asked for is anonymous and pull-only.
"""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parent.parent
OWNER = "pdparchitect"
# What each build is built from, and the workflow that builds and publishes it. A change to any file in these paths,
# the workflow among them, is a new build; bump a revision line in its script to rebuild it on Ubuntu's fixes since.
BUILDS = {
    "server-computer-runtime": {
        "paths": ["Server/Computer/Runtime", "Server/Computer/Firmware", "scripts/bundle-libraries.sh",
                  ".github/workflows/server-computer-runtime.yml"],
        "workflow": "Build Noodle Server Computer's runtime",
    },
    # One WebKit, built for each folder it installs into, as it works only there.
    "server-applet-webkit": {
        "paths": ["Server/WebKit", "scripts/bundle-libraries.sh", ".github/workflows/server-webkit.yml"],
        "workflow": "Build Noodle Server's WebKit",
    },
    "server-browser-webkit": {
        "paths": ["Server/WebKit", "scripts/bundle-libraries.sh", ".github/workflows/server-webkit.yml"],
        "workflow": "Build Noodle Server's WebKit",
    },
}
ARCHES = {"arm64", "x86_64"}
ACCEPT = ", ".join([
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.docker.distribution.manifest.v2+json",
])


def key(name):
    files = subprocess.run(["git", "-C", ROOT, "ls-files", "-z", "--", *BUILDS[name]["paths"]],
                           check=True, capture_output=True).stdout.split(b"\0")
    digest = hashlib.sha256()
    for file in sorted(f for f in files if f):
        digest.update(file + b"\0" + (ROOT / file.decode()).read_bytes() + b"\0")
    return digest.hexdigest()[:16]


class Registry:
    def __init__(self, name):
        self.repo = f"{OWNER}/noodle-{name}"
        query = urlencode({"service": "ghcr.io", "scope": f"repository:{self.repo}:pull"})
        try:
            with urlopen(f"https://ghcr.io/token?{query}", timeout=60) as response:
                self.token = json.load(response)["token"]
        except HTTPError as error:
            # GHCR refuses an anonymous token for a package that does not exist yet, or is not yet public.
            if error.code != 403:
                raise
            self.token = None

    def get(self, path):
        if self.token is None:
            return None
        request = Request(f"https://ghcr.io/v2/{self.repo}/{path}", headers={"Authorization": "Bearer " + self.token, "Accept": ACCEPT})
        try:
            with urlopen(request, timeout=60) as response:
                return response.read()
        except HTTPError as error:
            if error.code == 404:
                return None
            raise

    def manifest(self, reference):
        data = self.get("manifests/" + reference)
        if data is None:
            return None
        manifest = json.loads(data)
        if "manifests" in manifest:
            # Docker may add an attestation beside the build, which names no platform.
            builds = [m for m in manifest["manifests"] if m.get("platform", {}).get("os") == "linux"]
            if len(builds) != 1:
                raise ValueError(f"{self.repo}:{reference} should hold one build")
            manifest = json.loads(self.get("manifests/" + builds[0]["digest"]))
        return manifest

    def blob(self, digest, file):
        """Writes a layer to FILE as it arrives, checking it is the one named."""
        request = Request(f"https://ghcr.io/v2/{self.repo}/blobs/{digest}", headers={"Authorization": "Bearer " + self.token})
        checksum = hashlib.sha256()
        with urlopen(request, timeout=600) as response:
            while chunk := response.read(1 << 20):
                checksum.update(chunk)
                file.write(chunk)
        if "sha256:" + checksum.hexdigest() != digest:
            raise ValueError(f"{self.repo}: {digest} arrived damaged")
        file.seek(0)


def tag(name, arch):
    if arch not in ARCHES:
        raise SystemExit(f"prebuilt.py: ARCH is one of {', '.join(sorted(ARCHES))}")
    return f"{key(name)}-{arch}"


def main(args):
    if len(args) < 2 or args[1] not in BUILDS or args[0] not in {"key", "image", "exists", "fetch"}:
        raise SystemExit(__doc__)
    command, name = args[0], args[1]
    if command == "key":
        print(key(name))
        return 0
    if len(args) < 3:
        raise SystemExit(__doc__)
    reference = tag(name, args[2])
    registry = Registry(name)
    if command == "image":
        print(f"ghcr.io/{registry.repo}:{reference}")
        return 0
    manifest = registry.manifest(reference)
    if command == "exists":
        return 0 if manifest else 1
    if len(args) != 4:
        raise SystemExit(__doc__)
    if manifest is None:
        print(f"ghcr.io/{registry.repo}:{reference} is not published: run the \"{BUILDS[name]['workflow']}\" workflow "
              f"on main, which builds and publishes it.", file=sys.stderr)
        return 1
    destination = Path(args[3])
    destination.mkdir(parents=True, exist_ok=True)
    for layer in manifest["layers"]:
        with tempfile.TemporaryFile() as file:
            registry.blob(layer["digest"], file)
            with tarfile.open(fileobj=file, mode="r:*") as archive:
                archive.extractall(destination, filter="data")
    print(f"Fetched ghcr.io/{registry.repo}:{reference} into {destination}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
