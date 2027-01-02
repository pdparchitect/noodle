# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""How scripts/mobile.sh tests on the iPhone simulator, with stand-ins for Apple's tools."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
DEVICES = '{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-2": [{"udid": "PHONE", "name": "iPhone 18", "state": "Shutdown"}]}}'


@unittest.skipUnless(shutil.which('zsh'), 'mobile.sh is a zsh script')
class MobileSimulatorTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.log = self.root / 'log'
        (self.root / 'bin').mkdir()
        (self.root / 'scripts').mkdir()
        for name in ('mobile.sh', 'build-priority.sh'):
            shutil.copy(ROOT / 'scripts' / name, self.root / 'scripts' / name)
        for folder in ('Sources', 'Tests', 'Support'):
            (self.root / 'Mobile' / folder).mkdir(parents=True)
        for file in ('Project.swift', 'Tuist.swift'):
            (self.root / 'Mobile' / file).write_text('')
        (self.root / 'scripts/install-tuist.sh').write_text(f'echo {self.root}/bin/tuist\n')
        self.stand_in('tuist', 'mkdir -p Derived; echo generate >> "$LOG"')
        self.stand_in('xcodebuild', 'for last; do :; done; echo "xcodebuild $last" >> "$LOG"; '
                      'case "$*" in *"$FAILS"*) [ -z "$FAILS" ] || exit 65;; esac')
        self.stand_in('xcrun', f"""case "$*" in
            *"list devices available"*) echo '{DEVICES}';;
            *"list devices booted"*) ;;
            simctl*) echo "$*" >> "$LOG";;
        esac""")
        self.stand_in('pgrep', 'exit 1')
        self.stand_in('sleep', 'exec /bin/sleep 1')

    def stand_in(self, name, script):
        path = self.root / 'bin' / name
        path.write_text('#!/bin/sh\n' + script + '\n')
        path.chmod(0o755)

    def run_tests(self, *arguments, **environment):
        self.log.unlink(missing_ok=True)
        clean = {key: value for key, value in os.environ.items() if key not in ('CI', 'MOBILE_SIMULATOR', 'GITHUB_ACTIONS')}
        done = subprocess.run(['zsh', str(self.root / 'scripts/mobile.sh'), 'test', *arguments], text=True, capture_output=True, timeout=30,
                              # What the script leaves running would hold its output open, and fail here.
                              env={**clean, 'PATH': f"{self.root}/bin:{os.environ['PATH']}", 'LOG': str(self.log),
                                   'FAILS': '', **environment})
        return done, self.log.read_text().splitlines()

    def test_ci_leaves_the_simulators_start_to_xcode_and_fails_with_the_tests(self):
        for fails, code in [('', 0), (' test', 65)]:
            done, steps = self.run_tests('-only-testing:NoodleMobileTests/HubChatsTests', CI='true', FAILS=fails)
            self.assertEqual((done.returncode, steps), (code, ['generate', 'xcodebuild test']), done.stderr)

    def test_a_simulator_used_on_a_persons_mac_is_shut_down_whatever_the_tests_say(self):
        for fails, code in [('', 0), (' test', 65)]:
            done, steps = self.run_tests(MOBILE_SIMULATOR='1', FAILS=fails)
            self.assertEqual((done.returncode, steps), (code, ['generate', 'xcodebuild test', 'simctl shutdown PHONE']), done.stderr)

    def test_on_a_persons_mac_it_is_the_same(self):
        done, steps = self.run_tests()
        self.assertEqual((done.returncode, steps), (0, ['generate', 'xcodebuild test']), done.stderr)


if __name__ == '__main__':
    unittest.main()
