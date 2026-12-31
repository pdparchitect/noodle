#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Rehearse Terminal's real publisher with the shared release fixture and fake gh."""

import json
import unittest

from fake_release_gh import asset
from test_publish_channel import ChannelFixture, VERSION


class TerminalReleaseTests(ChannelFixture):
    product_name = 'Terminal'

    def setUp(self):
        super().setUp()
        self.manifest = self.assets / 'manifest.json'
        self.downloads = {file.name for file in self.files}
        self.files.append(self.manifest)

    def check_promotion(self):
        self.assertEqual(json.loads(self.manifest.read_bytes()), {'version': VERSION})
        self.assertEqual({a['name'] for a in self.releases[self.tag]['assets']}, self.downloads)
        self.assertEqual(len(self.uploads), 2)
        downloads, marker = self.uploads
        for name in self.downloads:
            self.assertIn(str(self.assets / name), downloads.split())
        self.assertNotIn('manifest.json', downloads)
        self.assertTrue(marker.startswith(f'release upload {self.channel} {self.manifest} --'))
        self.assertIn('--clobber', marker)
        self.assertEqual(self.writes[-2], marker)
        self.assertTrue(self.writes[-1].startswith(f'release edit {self.channel} '))

    def test_first_publication_keeps_the_manifest_out_of_the_version(self):
        self.releases = {}
        self.publish()
        self.assertFalse(self.releases[self.tag]['draft'])
        self.check_promotion()

    def test_failed_or_corrupt_downloads_leave_the_previous_notice_until_repaired(self):
        for mode in ('persistent', 'corrupt'):
            with self.subTest(mode=mode):
                old = asset('manifest.json', b'{"version":"1.9.9"}\n', 99)
                self.releases[self.channel]['assets'] = [old]
                self.releases[self.channel]['name'] = 'Noodle Terminal 1.9.9'
                self.publish(mode, success=False)
                self.assertEqual(len(self.uploads), 4)
                self.assertTrue(all('manifest.json' not in line for line in self.writes))
                self.assertIn(old, self.releases[self.channel]['assets'])
                self.assertEqual(self.releases[self.channel]['name'], 'Noodle Terminal 1.9.9')
                self.publish()
                self.check_promotion()

    def test_interruption_after_manifest_only_needs_the_final_edit(self):
        self.publish('edit-failure', success=False)
        self.assertIn(str(self.manifest), self.uploads[-1])
        self.assertEqual(self.releases[self.channel]['name'], 'Noodle Terminal 1.9.9')
        self.publish()
        self.assertEqual(len(self.writes), 1)
        self.assertTrue(self.writes[0].startswith(f'release edit {self.channel} '))

    def test_rollback_never_changes_the_channel(self):
        self.releases[self.channel]['name'] = 'Noodle Terminal 2.0.0'
        self.publish(success=False)
        self.assertFalse(self.writes)

    def test_invalid_versions_never_reach_github(self):
        for invalid in ('1.10.0-beta', '01.10.0', '1.10.0\n', '1234567890.0.0'):
            with self.subTest(version=invalid):
                (self.root / 'Terminal/VERSION').write_text(invalid + '\n')
                self.command[2] = invalid
                # Provide the files so missing archives cannot make the validation test pass.
                (self.assets.parent / ('terminal-' + invalid)).symlink_to(self.assets)
                self.publish(success=False)
                self.assertFalse(self.log.read_text())
                self.assertFalse(self.manifest.exists())


if __name__ == '__main__':
    unittest.main()
