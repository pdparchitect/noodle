#!/usr/bin/env python3
"""VERSION files own versions; Git tags only record validated releases."""
import argparse
import datetime
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parent.parent
PRODUCTS = {
    "noodle": ("VERSION", "CHANGELOG.md", "v"),
    "computer": ("Computer/VERSION", "Computer/CHANGELOG.md", "computer-v"),
    "applet": ("Applet/VERSION", "Applet/CHANGELOG.md", "applet-v"),
    "browser": ("Browser/VERSION", "Browser/CHANGELOG.md", "browser-v"),
    "hub": ("Hub/VERSION", "Hub/CHANGELOG.md", "hub-v"),
    "mobile": ("Mobile/VERSION", "Mobile/CHANGELOG.md", "mobile-v"),
    "terminal": ("Terminal/VERSION", "Terminal/CHANGELOG.md", "terminal-v"),
    "server": ("Server/VERSION", "Server/CHANGELOG.md", "server-v"),
    "omarchy": ("Omarchy/VERSION", "Omarchy/CHANGELOG.md", "omarchy-v"),
    "images": ("Computer/Images/VERSION", "Computer/Images/CHANGELOG.md", "computer-images-v"),
}
# Incubating apps release on their own, from their own workflows: never planned or tagged with the products above.
INCUBATOR = {
    "pion": ("Incubator/Pion/VERSION", "Incubator/Pion/CHANGELOG.md", "pion-v"),
    "rook": ("Incubator/Rook/VERSION", "Incubator/Rook/CHANGELOG.md", "rook-v"),
    "pion-images": ("Incubator/Pion/Images/VERSION", "Incubator/Pion/Images/CHANGELOG.md", "pion-images-v"),
    "rook-images": ("Incubator/Rook/Images/VERSION", "Incubator/Rook/Images/CHANGELOG.md", "rook-images-v"),
}
ALL = PRODUCTS | INCUBATOR
SEMVER = r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def version(product):
    path, _, prefix = ALL[product]
    value = (ROOT / path).read_text().strip()
    if not re.fullmatch(SEMVER, value):
        raise ValueError(f"Invalid version in {path}: {value!r}")
    return value, prefix + value


def number(value):
    return tuple(map(int, value.split(".")))


def notes(product):
    value, _ = version(product)
    path = ALL[product][1]
    text = (ROOT / path).read_text()
    header = re.search(rf"^## \[{re.escape(value)}\] - (\d{{4}}-\d{{2}}-\d{{2}})$", text, re.M)
    if not header:
        raise ValueError(f"{path} needs a dated section for {value}")
    datetime.date.fromisoformat(header[1])
    body = re.split(r"^## ", text[header.end():], maxsplit=1, flags=re.M)[0].strip()
    if not body or not re.search(r"^[-*] \S", body, re.M):
        raise ValueError(f"{path} has no release notes for {value}")
    return body + "\n"


def release_notes(product):
    body = notes(product)
    # Container images and the phone app have no macOS installer to link to.
    if product in ('images', 'pion-images', 'rook-images', 'mobile'):
        return body
    _, tag = version(product)
    # The Omarchy plugin is one archive for every machine, unpacked into Omarchy's plugins folder.
    if product == 'omarchy':
        return f'[Download](https://github.com/pdparchitect/noodle/releases/download/{tag}/Noodle-Omarchy.tar.gz)\n\n' + body
    basename = 'Noodle' if product == 'noodle' else product.title() if product in INCUBATOR else f'Noodle-{product.title()}'
    download = f'https://github.com/pdparchitect/noodle/releases/download/{tag}/{basename}-arm64'
    # The server and the terminal app are each one command-line binary: a ZIP for the Mac, and an archive for each
    # Linux and Windows processor.
    if product in ('server', 'terminal'):
        base = f'https://github.com/pdparchitect/noodle/releases/download/{tag}/Noodle-{product.title()}'
        mac = f'{base}-macos-arm64.zip' if product == 'server' else f'{download}.zip'
        return (f'[Download ZIP for Apple silicon]({mac}) · '
                f'Linux on [arm64]({base}-linux-arm64.tar.gz) · [x86_64]({base}-linux-x86_64.tar.gz) · '
                f'Windows on [arm64]({base}-windows-arm64.zip) · [x86_64]({base}-windows-x86_64.zip)\n\n' + body)
    links = f'[Download DMG for Apple silicon]({download}.dmg) · [ZIP]({download}.zip)'
    if product == 'noodle':
        # Noodle for Windows has Noodle's version and ships in its release, a ZIP for each processor.
        windows = f'https://github.com/pdparchitect/noodle/releases/download/{tag}/Noodle-windows'
        links += f' · Windows on [arm64]({windows}-arm64.zip) · [x86_64]({windows}-x86_64.zip)'
    links += '\n\n'
    if product == 'noodle':
        links += ('[Download Suite (macOS 26+)](https://github.com/pdparchitect/noodle/releases/download/'
                  'suite-latest/Noodle-Suite-arm64.dmg)\n\n')
    return links + body


def released_versions(product):
    prefix = ALL[product][2]
    return [tag[len(prefix):] for tag in git("tag", "--list", prefix + "*").splitlines()
            if re.fullmatch(re.escape(prefix) + SEMVER, tag)]


def plan():
    selected = []
    for product in PRODUCTS:
        value, _ = version(product)
        previous = released_versions(product)
        if previous and number(value) < max(map(number, previous)):
            raise ValueError(f"{product}: VERSION would roll back a released version")
        if value not in previous:
            # A new product with only Unreleased notes is still in development.
            # Its first dated version section opts into the normal release flow.
            if not previous and not re.search(r"^## \[.*\] - ", (ROOT / PRODUCTS[product][1]).read_text(), re.M):
                continue
            notes(product)
            selected.append(product)
    return selected


def mint(selected):
    if not selected or len(set(selected)) != len(selected) or any(p not in ALL for p in selected):
        raise ValueError("Expected a nonempty list of distinct products")
    if git("status", "--porcelain", "--untracked-files=no"):
        raise ValueError("Refusing to tag modified tracked files")
    head = git("rev-parse", "HEAD")
    tags = []
    # Validate every product before creating any tag. A retry may find this same
    # commit already tagged, but may never move an existing release tag.
    for product in selected:
        value, tag = version(product)
        notes(product)
        previous = released_versions(product)
        if previous and number(value) < max(map(number, previous)):
            raise ValueError(f"{product}: refusing release rollback")
        if value in previous and git("rev-parse", f"refs/tags/{tag}^{{commit}}") != head:
            raise ValueError(f"{tag} already identifies another commit")
        tags.append((tag, value in previous))
    for tag, exists in tags:
        if not exists:
            git("-c", "user.name=github-actions[bot]", "-c",
                "user.email=41898282+github-actions[bot]@users.noreply.github.com",
                "tag", "-a", tag, "-m", tag, head)
    # A rejected ref prevents all tags from being pushed, including races.
    git("push", "--atomic", "origin", *[f"refs/tags/{tag}" for tag, _ in tags])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["plan", "pending", "tag", "notes"])
    parser.add_argument("product", nargs="?", choices=ALL)
    args = parser.parse_args()
    if args.command == "plan":
        selected = plan()
        outputs = {p: str(p in selected).lower() for p in PRODUCTS}
        outputs.update(any=str(bool(selected)).lower(), products=json.dumps(selected))
        output = "".join(f"{key}={value}\n" for key, value in outputs.items())
        print(output, end="")
        if os.environ.get("GITHUB_OUTPUT"):
            with open(os.environ["GITHUB_OUTPUT"], "a") as file:
                file.write(output)
    elif args.command == "pending":
        # Whether an incubating app's VERSION is dated and not yet released, for its own workflow.
        if args.product not in INCUBATOR:
            parser.error("pending takes an incubating app")
        value, _ = version(args.product)
        pending = value not in released_versions(args.product) and bool(
            re.search(rf"^## \[{re.escape(value)}\] - ", (ROOT / ALL[args.product][1]).read_text(), re.M))
        if pending:
            notes(args.product)
        output = f"release={str(pending).lower()}\nversion={value}\n"
        print(output, end="")
        if os.environ.get("GITHUB_OUTPUT"):
            with open(os.environ["GITHUB_OUTPUT"], "a") as file:
                file.write(output)
    elif args.command == "tag":
        mint(json.loads(os.environ["RELEASE_PRODUCTS"]))
    else:
        if not args.product:
            parser.error("notes requires a product")
        print(release_notes(args.product), end="")


if __name__ == "__main__":
    main()
