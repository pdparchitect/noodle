"""Licence headers: which one a file gets, where it goes, and which files are left alone."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts/licence-headers.py'
spec = importlib.util.spec_from_file_location('licence_headers', SCRIPT)
headers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(headers)

OWNER = b'// Copyright 2026 Petko D. Petkov (pdp)\n'
FSL = OWNER + b'// SPDX-License-Identifier: FSL-1.1-ALv2\n\n'


class HeaderTests(unittest.TestCase):
    def test_each_part_of_the_repository_gets_its_own_licence(self):
        for path, licence in [('Sources/NoodleCore/A.swift', 'FSL-1.1-ALv2'),
                              ('Enterprise/A.swift', 'PolyForm-Small-Business-1.0.0'),
                              ('Incubator/Pion/Sources/A.swift', 'PolyForm-Noncommercial-1.0.0'),
                              ('Incubator/Rook/Sources/A.swift', 'PolyForm-Noncommercial-1.0.0')]:
            self.assertIn(f'SPDX-License-Identifier: {licence}\n'.encode(), headers.with_header(path, b'import Foundation\n'))

    def test_the_header_goes_first_and_only_once(self):
        added = headers.with_header('Sources/A.swift', b'import Foundation\n')
        self.assertEqual(added, FSL + b'import Foundation\n')
        self.assertEqual(headers.with_header('Sources/A.swift', added), added)

    def test_lines_that_must_stay_first_do(self):
        for first in (b'// swift-tools-version: 6.2\n', b'#!/usr/bin/env swift\n'):
            self.assertEqual(headers.with_header('Package.swift', first + b'import A\n'), first + FSL + b'import A\n')

    def test_windows_line_endings_are_kept(self):
        self.assertEqual(headers.with_header('A.cs', b'using System;\r\n'),
                         FSL.replace(b'\n', b'\r\n') + b'using System;\r\n')

    def test_a_file_with_a_notice_keeps_it(self):
        for notice in (b'// Copyright \xc2\xa9 2024 Apple Inc.\n', b'/*\n * Copyright (c) 2013, Cisco Systems\n */\n',
                       b'// SPDX-License-Identifier: MIT\n'):
            self.assertEqual(headers.with_header('Sources/A.swift', notice + b'code\n'), notice + b'code\n')

    def test_code_that_mentions_copyright_still_needs_a_header(self):
        code = b'let line = versionValue("LegalCopyright")\n/// The version and copyright.\n'
        self.assertEqual(headers.with_header('Sources/A.swift', code), FSL + code)

    def test_other_peoples_code_and_other_kinds_of_file_are_left_out(self):
        for path in ('Sources/StableDiffusion/New.swift', 'Sources/CPictures/stb/stb_image_write.h',
                     'Shared/SurfaceEncoding/Sources/CSurfaceEncoding/openh264/wels/codec_ver.h', 'README.md', 'scripts/a.py'):
            self.assertFalse(headers.covers(path), path)
        for path in ('Sources/CPictures/CPictures.c', 'Windows/Sources/CLiveVideo/LiveVideo.cpp', 'Applet/A.js'):
            self.assertTrue(headers.covers(path), path)

    def test_every_skipped_folder_exists(self):
        for folder in headers.THIRD_PARTY:
            self.assertTrue((ROOT / folder).is_dir(), folder)


class CommandTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.git('init', '-q')
        self.write('Committed.swift')
        self.write('README.md')
        self.git('add', '-A')
        self.git('commit', '-qm', 'Change')
        self.write('Untracked.swift')

    def git(self, *arguments):
        subprocess.run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false',
                        *arguments], cwd=self.root, check=True, capture_output=True)

    def write(self, name):
        (self.root / name).write_text('let a = 1\n')

    def run_script(self, *arguments):
        return subprocess.run(['python3', str(SCRIPT), *arguments], cwd=self.root, capture_output=True, text=True)

    def test_check_names_the_files_and_changes_nothing(self):
        failed = self.run_script('--check')
        self.assertEqual(failed.returncode, 1)
        self.assertEqual(failed.stdout.splitlines()[:-1], ['Committed.swift', 'Untracked.swift'])
        self.assertEqual((self.root / 'Committed.swift').read_text(), 'let a = 1\n')

    def test_it_adds_every_missing_header(self):
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual((self.root / 'Untracked.swift').read_bytes(), FSL + b'let a = 1\n')
        self.assertEqual((self.root / 'README.md').read_text(), 'let a = 1\n')
        self.assertEqual(self.run_script('--check').returncode, 0)


if __name__ == '__main__':
    unittest.main()
