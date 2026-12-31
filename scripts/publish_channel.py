#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Publish a prepared release and repair only its fixed-name download channel."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

REPO = 'pdparchitect/noodle'
ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def api(path):
    return json.loads(run('gh', 'api', f'repos/{REPO}/releases{path}'))


def find(*tags):
    # The list includes drafts when authenticated with the publisher's token. A failed read is never absence.
    found = {}
    for page in range(1, 1001):
        releases = api(f'?per_page=100&page={page}')
        if not isinstance(releases, list):
            raise ValueError('Invalid release list')
        for release in releases:
            tag = release['tag_name']
            if tag in tags:
                if tag in found:
                    raise ValueError(f'Ambiguous release: {tag}')
                found[tag] = release
        if len(releases) < 100 or len(found) == len(tags):
            return found
    raise ValueError('Too many releases to inspect safely')


def sha256(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        digest.update(chunk)
    return 'sha256:' + digest.hexdigest()


def prepared(files):
    expected = {}
    for file in files:
        with file.open('rb') as stream:
            expected[file.name] = sha256(stream)
    if not files or len(expected) != len(files):
        raise ValueError('Expected distinct release files')
    for file in files:
        if file.suffix == '.sha256':
            name = file.stem
            if name not in expected or not re.fullmatch(expected[name][7:] + r' [ *]' + re.escape(name) + r'\n?',
                                                        file.read_text()):
                raise ValueError(f'Wrong checksum or filename in {file.name}')
    return expected


def remote_digest(asset):
    if asset['state'] != 'uploaded':
        return None
    digest = asset.get('digest')
    if digest:
        if not re.fullmatch(r'sha256:[0-9a-f]{64}', digest):
            raise ValueError(f'Invalid digest for {asset["name"]}')
        return digest
    # Older assets predate GitHub's digest field. Hash their bytes, never just the checksum sidecars.
    with tempfile.TemporaryFile() as stream:
        subprocess.run(['gh', 'api', f'repos/{REPO}/releases/assets/{asset["id"]}',
                        '-H', 'Accept: application/octet-stream'], stdout=stream, check=True)
        stream.seek(0)
        return sha256(stream)


def inventory(release, expected):
    assets = {item['name']: item for item in release['assets']}
    if len(assets) != len(release['assets']) or assets.keys() - expected.keys():
        raise ValueError(f'Unexpected assets on {release["tag_name"]}; inspect before publishing')
    return assets


def differences(release, expected):
    assets = inventory(release, expected)
    return [name for name, digest in expected.items()
            if name not in assets or remote_digest(assets[name]) != digest]


def verify(release, expected):
    changed = differences(release, expected)
    if changed:
        raise ValueError(f'{release["tag_name"]} missing or mismatched: {", ".join(changed)}')


def release_command(action, tag, *args):
    run('gh', 'release', action, tag, *args, '--repo', REPO, '--latest=false')


def refresh(release):
    current = api(f'/{release["id"]}')
    if current['tag_name'] != release['tag_name'] or current['id'] != release['id'] or current['prerelease']:
        raise ValueError('Release changed during publication')
    return current


def publish_version(tag, title, notes, files, expected, existing, target=None):
    if existing:
        if existing['prerelease'] or (existing['draft'] and not target):
            raise ValueError(f'{tag} is not a published stable release; inspect it before retrying')
        verify(existing, expected)
        if not existing['draft']:
            return
        # Only Suite resumes a complete, checksum-verified draft snapshot pinned by its manifest.
    else:
        source = ['--target', target] if target else ['--verify-tag']
        release_command('create', tag, *files, *source, '--draft', '--title', title, '--notes-file', notes)
        existing = find(tag)[tag]
        if not existing['draft'] or existing['prerelease']:
            raise ValueError(f'Expected a new draft for {tag}')
        verify(existing, expected)
    release_command('edit', tag, '--draft=false')
    published = refresh(existing)
    if published['draft']:
        raise ValueError(f'{tag} is still a draft')
    verify(published, expected)


def check_channel(channel, title):
    if channel['prerelease']:
        raise ValueError('Expected a stable release channel')
    product, version = title.rsplit(' ', 1)
    name = channel['name']
    if channel['draft'] and name == 'Preparing ' + title:
        return
    previous = re.fullmatch(re.escape(product) + r' ([0-9]+\.[0-9]+\.[0-9]+)', name or '')
    if not previous:
        raise ValueError(f'Unrecognized channel title: {name!r}')
    if tuple(map(int, previous[1].split('.'))) > tuple(map(int, version.split('.'))):
        raise ValueError(f'Refusing to roll back {name}')


def promote(channel, tag, title, page, files, expected, marker, target, guard):
    if not channel:
        release_command('create', tag, '--target', target, '--draft', '--title', 'Preparing ' + title, '--notes', '')
        channel = find(tag)[tag]
        if not channel['draft']:
            raise ValueError(f'Expected a new draft for {tag}')

    paths = {file.name: file for file in files}
    # A failed batch can already have replaced some assets. Re-read after each attempt, even on a 500.
    # Never re-clobber good files or expose an update marker until the downloads match.
    def inspect():
        current = refresh(channel)
        guard(current)
        return differences(current, expected)

    changed = inspect()
    for group in [set(expected) - {marker}, {marker} if marker else set()]:
        for delay in [0, 2, 5, 10]:
            if not group.intersection(changed):
                break
            if delay:
                run('sleep', str(delay))
                changed = inspect()
            if marker in group and set(changed) - group:
                raise ValueError(f'{tag} downloads changed before marker upload')
            pending = [paths[name] for name in changed if name in group]
            if not pending:
                break
            try:
                run('gh', 'release', 'upload', tag, *pending, '--repo', REPO, '--clobber')
            except subprocess.CalledProcessError:
                print(f'Upload to {tag} failed; checking which files reached GitHub', file=sys.stderr)
            changed = inspect()
        if group.intersection(changed):
            raise ValueError(f'{tag} still incomplete after four upload attempts; rerun with the same assets')
    if changed:
        raise ValueError(f'{tag} downloads changed during promotion')
    release_command('edit', tag, '--draft=false', '--title', title, '--notes', page)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tag')
    parser.add_argument('channel')
    parser.add_argument('title')
    parser.add_argument('notes', type=Path)
    parser.add_argument('page')
    parser.add_argument('files', nargs='+', type=Path)
    parser.add_argument('--marker', type=Path, help='Upload last. Omit from files for a channel-only marker.')
    args = parser.parse_args()
    version = args.title.rsplit(' ', 1)[-1]
    if (not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version) or not args.channel.endswith('-latest')
            or args.tag != args.channel.removesuffix('-latest') + '-v' + version):
        raise ValueError('Expected matching version and download channel')
    if run('gh', 'api', f'repos/{REPO}', '--jq', '.private') != 'false':
        raise ValueError('Expected the public repository')
    files = list(args.files)
    if args.marker and args.marker not in files:
        files.append(args.marker)
    expected = prepared(files)
    found = find(args.tag, args.channel)
    channel = found.get(args.channel)
    if channel:
        check_channel(channel, args.title)
        inventory(channel, expected)
    immutable = {file.name: expected[file.name] for file in args.files}
    publish_version(args.tag, args.title, args.notes, args.files, immutable, found.get(args.tag))
    target = None if channel else run('git', '-C', ROOT, 'rev-parse', args.tag + '^{commit}')
    promote(channel, args.channel, args.title, args.page, files, expected,
            args.marker.name if args.marker else None, target, lambda item: check_channel(item, args.title))


if __name__ == '__main__':
    try:
        main()
    except (KeyError, OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f'Release failed: {error}')
