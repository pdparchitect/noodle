#!/usr/bin/env python3
"""Recover publication from a checked, tagged run; never build or move tags."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

REPO = 'pdparchitect/noodle'
ROOT = Path(__file__).resolve().parent.parent


def command(*args, capture=False):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip() if capture else subprocess.check_call(args, cwd=ROOT)


def api(path):
    return json.loads(command('gh', 'api', f'repos/{REPO}/{path}', capture=True))


def validate(run, jobs, artifacts):
    if (run['status'] != 'completed' or run['head_branch'] != 'main'
            or run['path'] != '.github/workflows/release.yml'
            or not re.fullmatch('[0-9a-f]{40}', run['head_sha'])):
        raise ValueError('Expected a completed main release workflow')
    results = {job['name']: job['conclusion'] for job in jobs}
    for required in ['workflow-lint', 'versions', 'checks', 'tag']:
        if results.get(required) != 'success':
            raise ValueError(f'Required original gate did not pass: {required}')
    products = []
    for product, artifact, job in [
        ('images', 'computer-image-builds', 'prepare-images / build'),
        ('computer', 'computer-release-assets', 'prepare-computer / release'),
        ('applet', 'applet-release-assets', 'prepare-applet / release'),
        ('browser', 'browser-release-assets', 'prepare-browser / release'),
        ('hub', 'hub-release-assets', 'prepare-hub / release'),
        ('noodle', 'noodle-release-assets', 'prepare-noodle / release'),
    ]:
        matches = [a for a in artifacts if a['name'] == artifact and not a['expired']]
        if results.get(job) == 'success':
            if len(matches) != 1:
                raise ValueError(f'Missing or ambiguous verified artifact: {artifact}')
            products.append((product, artifact))
    if not products:
        raise ValueError('No verified products to publish')
    return products


def checksum(directory, filename, expected_archive=None):
    entries = (directory / filename).read_text().splitlines()
    if not entries:
        raise ValueError('Empty checksum file')
    if expected_archive is not None and len(entries) != 1:
        raise ValueError('Expected exactly one archive checksum')
    for entry in entries:
        digest, name = entry.split(maxsplit=1)
        name = name.lstrip('*')
        if Path(name).name != name or not re.fullmatch('[0-9a-f]{64}', digest):
            raise ValueError('Invalid checksum entry')
        if expected_archive is not None and name != expected_archive:
            raise ValueError('Checksum does not identify the release archive')
        with (directory / name).open('rb') as file:
            hasher = hashlib.sha256()
            for chunk in iter(lambda: file.read(1024 * 1024), b''):
                hasher.update(chunk)
            actual = hasher.hexdigest()
        if actual != digest:
            raise ValueError(f'Archive checksum mismatch: {name}')


def release_archive(directory, product, version):
    # Recovery may inspect artifacts prepared before the fixed-name transition.
    prefix, legacy_platform = {
        'noodle': ('Noodle', 'macOS'),
        'computer': ('Noodle-Computer', 'arm64'),
        'applet': ('Noodle-Applet', 'arm64'),
        'browser': ('Noodle-Browser', 'arm64'),
        'hub': ('Noodle-Hub', 'arm64'),
    }[product]
    candidates = [f'{prefix}-arm64.zip', f'{prefix}-{version}-{legacy_platform}.zip']
    present = [name for name in candidates if (directory / name).exists()
               or (directory / (name + '.sha256')).exists()]
    if len(present) != 1:
        raise ValueError('Missing or ambiguous release archive')
    archive = present[0]
    checksum(directory, archive + '.sha256', expected_archive=archive)
    return archive


def disk_image_assets(directory, product, required=False):
    prefix = {'noodle': 'Noodle', 'computer': 'Noodle-Computer',
              'applet': 'Noodle-Applet', 'browser': 'Noodle-Browser', 'hub': 'Noodle-Hub'}[product]
    name = f'{prefix}-arm64.dmg'
    manifest = name + '.sha256'
    # Old prepared runs predate DMGs; a partial pair must still fail validation.
    if not required and not (directory / name).exists() and not (directory / manifest).exists():
        return []
    checksum(directory, manifest, expected_archive=name)
    return [str(directory / name), str(directory / manifest)]


# Noodle for Windows ships in Noodle's release, a ZIP for each processor.
WINDOWS_ARCHIVES = ['Noodle-windows-arm64.zip', 'Noodle-windows-x86_64.zip']


def windows_assets(directory, required=False):
    # Runs prepared before Noodle for Windows was released have no Windows archives; a partial set must still fail.
    present = [name for name in WINDOWS_ARCHIVES
               if (directory / name).exists() or (directory / (name + '.sha256')).exists()]
    if not required and not present:
        return []
    assets = []
    for name in WINDOWS_ARCHIVES:
        checksum(directory, name + '.sha256', expected_archive=name)
        assets += [str(directory / name), str(directory / (name + '.sha256'))]
    return assets


def main():
    run_id = sys.argv[1]
    if not run_id.isdigit():
        raise ValueError('Expected a workflow run ID')
    run = api('actions/runs/' + run_id)
    jobs = api(f'actions/runs/{run_id}/jobs?per_page=100')['jobs']
    artifacts = api(f'actions/runs/{run_id}/artifacts?per_page=100')['artifacts']
    products = validate(run, jobs, artifacts)
    sha = run['head_sha']
    command('git', 'fetch', 'origin', sha, '--tags')
    command('git', 'checkout', '--detach', sha)
    requires_dmg = (ROOT / 'scripts/package-dmg.sh').exists()
    # The source prepared Noodle for Windows with Noodle once it had the workflow that builds it.
    requires_windows = (ROOT / '.github/workflows/windows-release.yml').exists()
    spec = importlib.util.spec_from_file_location('versions', ROOT / 'scripts/release-versions.py')
    versions = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(versions)
    for product, _ in products:
        _, tag = versions.version(product)
        if command('git', 'rev-parse', f'{tag}^{{commit}}', capture=True) != sha:
            raise ValueError(f'{tag} does not identify the prepared source')
    # All publishing helpers see the original checked source revision.
    os.environ['GITHUB_SHA'] = sha
    with tempfile.TemporaryDirectory() as temporary:
        downloads = {}
        for product, artifact in products:
            destination = Path(temporary) / product
            command('gh', 'run', 'download', run_id, '--repo', REPO,
                    '--name', artifact, '--dir', str(destination))
            downloads[product] = destination
            if product != 'images':
                disk_image_assets(destination, product, required=requires_dmg)
        if 'images' in downloads:
            directory = downloads['images']
            checksum(directory, 'computer-images.tar.gz.sha256')
            command('docker', 'load', '--input', str(directory / 'computer-images.tar.gz'))
            command('bash', 'scripts/publish-computer-images.sh')
        if 'computer' in downloads:
            version, _ = versions.version('computer')
            directory = downloads['computer']
            release_archive(directory, 'computer', version)
            command('python3', 'scripts/computer-image-registry.py', 'channel')
            destination = ROOT / 'dist' / f'computer-{version}'
            destination.parent.mkdir(exist_ok=True)
            shutil.copytree(directory, destination)
            command('zsh', 'scripts/publish-xcode-release.sh', 'Computer', version, str(destination / 'release-notes.md'))
        if 'applet' in downloads:
            version, _ = versions.version('applet')
            directory = downloads['applet']
            release_archive(directory, 'applet', version)
            destination = ROOT / 'dist' / f'applet-{version}'
            destination.parent.mkdir(exist_ok=True)
            shutil.copytree(directory, destination)
            command('zsh', 'scripts/publish-xcode-release.sh', 'Applet', version, str(destination / 'release-notes.md'))
        if 'browser' in downloads:
            version, _ = versions.version('browser')
            directory = downloads['browser']
            release_archive(directory, 'browser', version)
            destination = ROOT / 'dist' / f'browser-{version}'
            destination.parent.mkdir(exist_ok=True)
            shutil.copytree(directory, destination)
            command('zsh', 'scripts/publish-xcode-release.sh', 'Browser', version, str(destination / 'release-notes.md'))
        if 'hub' in downloads:
            version, _ = versions.version('hub')
            directory = downloads['hub']
            release_archive(directory, 'hub', version)
            destination = ROOT / 'dist' / f'hub-{version}'
            destination.parent.mkdir(exist_ok=True)
            shutil.copytree(directory, destination)
            command('zsh', 'scripts/publish-xcode-release.sh', 'Hub', version, str(destination / 'release-notes.md'))
        if 'noodle' in downloads:
            version, tag = versions.version('noodle')
            directory = downloads['noodle']
            archive = release_archive(directory, 'noodle', version)
            if requires_windows:
                # One artifact for each processor, each downloaded into its own folder.
                windows = Path(temporary) / 'windows'
                command('gh', 'run', 'download', run_id, '--repo', REPO,
                        '--pattern', 'windows-release-*', '--dir', str(windows))
                for file in windows.rglob('Noodle-windows-*'):
                    if file.is_file():
                        shutil.move(str(file), str(directory / file.name))
            command('gh', 'release', 'create', tag, str(directory / archive),
                    str(directory / (archive + '.sha256')), str(directory / 'appcast.xml'),
                    *disk_image_assets(directory, 'noodle', required=requires_dmg),
                    *windows_assets(directory, required=requires_windows),
                    '--repo', REPO, '--draft', '--verify-tag', '--title', f'Noodle {version}',
                    '--notes-file', str(directory / 'release-notes.md'))
            command('gh', 'release', 'edit', tag, '--repo', REPO, '--draft=false', '--latest')


if __name__ == '__main__':
    main()
