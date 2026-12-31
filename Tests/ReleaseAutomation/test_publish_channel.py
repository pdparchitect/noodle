#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Run the actual channel publishers against a disposable, stateful fake gh."""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from fake_release_gh import asset, release

ROOT = Path(__file__).resolve().parents[2]
VERSION = '1.10.0'


class ChannelTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.log = self.root / 'commands.log'
        self.state = self.root / 'commands.json'
        self.bin = self.root / 'scripts'
        self.bin.mkdir()
        shutil.copyfile(ROOT / 'scripts/publish_channel.py', self.bin / 'publish_channel.py')
        shutil.copyfile(ROOT / 'Tests/ReleaseAutomation/fake_release_gh.py', self.bin / 'gh')
        (self.bin / 'git').write_text('#!/bin/sh\necho fixture-commit\n')
        (self.bin / 'sleep').write_text('#!/bin/sh\necho "sleep $1" >> "$PUBLISH_TEST_LOG"\n')
        for tool in ('gh', 'git', 'sleep'):
            (self.bin / tool).chmod(0o700)
        self.notes = self.root / 'notes.md'
        self.notes.write_text('Prepared release notes')
        self.product('Server')

    def product(self, product):
        slug = product.lower()
        self.tag = f'{slug}-v{VERSION}'
        self.channel = slug + '-latest'
        self.title = 'Noodle for Omarchy' if product == 'Omarchy' else 'Noodle ' + product
        (self.root / product).mkdir()
        (self.root / product / 'VERSION').write_text(VERSION)
        script = f'publish-{slug}-release.sh'
        shutil.copyfile(ROOT / 'scripts' / script, self.bin / script)
        self.command = ['bash' if slug == 'omarchy' else 'zsh', self.bin / script, VERSION, self.notes]
        self.assets = self.root / 'dist' / f'{slug}-{VERSION}'
        self.assets.mkdir(parents=True)
        if slug == 'omarchy':
            names = ['Noodle-Omarchy.tar.gz']
        else:
            names = [f'Noodle-{product}-' + ('macos-' if slug == 'server' else '') + 'arm64.zip']
            for arch in ['arm64', 'x86_64']:
                names.extend([f'Noodle-{product}-linux-{arch}.tar.gz', f'Noodle-{product}-windows-{arch}.zip'])
                if slug == 'server':
                    for tool in ['Computer', 'Applet', 'Browser']:
                        names.extend(f'Noodle-Server-{tool}-linux-{arch}{kind}.tar.gz' for kind in ('', '-sources'))
        for name in names:
            data = b'signed archive: ' + name.encode()
            (self.assets / name).write_bytes(data)
            (self.assets / (name + '.sha256')).write_text(hashlib.sha256(data).hexdigest() + '  ' + name + '\n')
        self.files = sorted(self.assets.iterdir())
        self.reset()

    def reset(self, first=False):
        items = [asset(file.name, file.read_bytes(), i + 1) for i, file in enumerate(self.files)]
        self.releases = {self.tag: release(self.tag, self.title + ' ' + VERSION, 1, items)}
        if not first:
            self.releases[self.channel] = release(self.channel, self.title + ' 1.9.9', 2)

    def publish(self, mode='', success=True):
        self.state.write_text(json.dumps(self.releases))
        self.log.write_text('')
        result = subprocess.run(self.command, cwd=self.root, text=True, capture_output=True,
                                env=dict(PATH=f'{self.bin}:/usr/bin:/bin', HOME=str(self.root),
                                         PUBLISH_TEST_LOG=str(self.log), PUBLISH_TEST_MODE=mode))
        self.assertEqual(result.returncode == 0, success, result.stderr)
        after = json.loads(self.state.read_text())
        commands = self.log.read_text().splitlines()
        self.writes = [line for line in commands if line.startswith('release ')]
        if self.tag in self.releases:
            self.assertEqual(self.releases[self.tag], after[self.tag])
            self.assertFalse(any(self.tag == line.split()[2] for line in self.writes))
        self.uploads = [line for line in self.writes if line.startswith('release upload')]
        self.pauses = [line for line in commands if line.startswith('sleep ')]
        self.releases = after
        if not success:
            return
        channel = after[self.channel]
        self.assertFalse(channel['draft'])
        self.assertEqual(channel['name'], self.title + ' ' + VERSION)
        self.assertIn('/releases/tag/' + self.tag, channel['body'])
        self.assertEqual({a['name']: a['digest'] for a in channel['assets']},
                         {f.name: 'sha256:' + hashlib.sha256(f.read_bytes()).hexdigest() for f in self.files})
        self.assertTrue(all(a['state'] == 'uploaded' for a in channel['assets']))

    def test_partial_500_retries_only_unfinished_assets(self):
        self.assertEqual(len(self.files), 34)
        good, wrong = self.files[:2]
        self.releases[self.channel]['assets'] = [asset(good.name, good.read_bytes(), 101), asset(wrong.name, b'old', 102)]
        self.publish('transient')
        self.assertEqual(self.pauses, ['sleep 2'])
        self.assertEqual(len(self.uploads), 2)
        self.assertNotIn(str(good), self.uploads[0].split())
        self.assertNotIn(self.uploads[0].split()[3], self.uploads[1].split())
        self.assertTrue(self.writes[-1].startswith('release edit server-latest '))
        self.publish()
        self.assertFalse(self.uploads)

    def test_exhaustion_and_successful_but_corrupt_upload_never_promote_then_rerun_repairs(self):
        for mode in ['persistent', 'corrupt']:
            with self.subTest(mode=mode):
                self.reset()
                self.publish(mode, success=False)
                self.assertEqual(len(self.uploads), 4)
                self.assertEqual(self.pauses, ['sleep 2', 'sleep 5', 'sleep 10'])
                self.assertFalse(any(line.startswith('release edit') for line in self.writes))
                self.assertEqual(self.releases[self.channel]['body'], 'old')
                self.assertEqual(self.releases[self.channel]['name'], 'Noodle Server 1.9.9')
                self.publish()

    def test_first_channel_recovers_after_interrupted_upload_or_edit(self):
        for mode in ('persistent', 'edit-failure'):
            self.releases = {}
            self.publish(mode, success=False)
            self.assertFalse(self.releases[self.tag]['draft'])
            self.assertTrue(self.releases[self.channel]['draft'])
            self.assertNotEqual(self.releases[self.channel]['name'], 'Noodle Server ' + VERSION)
            self.publish()
            self.assertFalse(any(line.startswith('release create') for line in self.writes))
            if mode == 'edit-failure':
                self.assertFalse(self.uploads)

    def test_immutable_release_must_be_complete_and_byte_identical(self):
        for issue in ['missing', 'extra', 'archive', 'checksum', 'draft', 'prerelease', 'unfinished', 'old-api']:
            with self.subTest(issue=issue):
                self.reset()
                version = self.releases[self.tag]
                items = version['assets']
                if issue == 'missing':
                    items.pop()
                elif issue == 'extra':
                    items.append(asset('unexpected', b'other', 99))
                elif issue in ('draft', 'prerelease'):
                    version[issue] = True
                elif issue == 'unfinished':
                    items[0]['state'] = 'starter'
                else:
                    i = int(issue == 'checksum')
                    items[i] = asset(self.files[i].name, b'different', 99)
                    if issue == 'old-api':
                        items[i].pop('digest')
                self.publish(success=False)
                self.assertFalse(self.writes)

    def test_missing_digest_hashes_the_actual_download(self):
        self.releases[self.tag]['assets'][0].pop('digest')
        self.publish()
        self.assertIn('releases/assets/1 -H Accept: application/octet-stream', self.log.read_text())

    def test_read_failure_private_repo_unknown_channel_or_rollback_never_write(self):
        for mode in ['read-failure', 'private', 'unknown', 'rollback', 'extra']:
            self.reset()
            del self.releases[self.tag]
            channel = self.releases[self.channel]
            if mode == 'unknown':
                channel['name'] = 'Other 1.0.0'
            if mode == 'rollback':
                channel['name'] = 'Noodle Server 1.11.0'
            if mode == 'extra':
                channel['assets'].append(asset('unexpected', b'other', 66))
            self.publish(mode, success=False)
            self.assertFalse(self.writes)

    def test_channel_only_marker_follows_verified_downloads_and_is_never_part_of_the_version(self):
        self.product('Terminal')
        marker = self.assets / 'manifest.json'
        marker.write_text(json.dumps({'version': VERSION}))
        self.command = ['/usr/bin/python3', self.bin / 'publish_channel.py', self.tag, self.channel,
                        self.title + ' ' + VERSION, self.notes, '/releases/tag/' + self.tag, *self.files, '--marker', marker]
        self.files.append(marker)
        self.publish('corrupt', success=False)
        self.assertFalse(any('manifest.json' in upload for upload in self.uploads))
        self.publish()
        self.assertIn('manifest.json', self.uploads[-1])
        self.assertNotIn('manifest.json', self.uploads[0])
        self.assertNotIn(marker.name, [a['name'] for a in self.releases[self.tag]['assets']])

    def test_terminal_and_omarchy_keep_fixed_downloads(self):
        for product in ('Terminal', 'Omarchy'):
            self.product(product)
            self.publish('persistent', success=False)
            self.publish()


if __name__ == '__main__':
    unittest.main()
