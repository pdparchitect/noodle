# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""How scripts/mobile.sh starts the iPhone simulator for its tests, with stand-ins for Apple's tools."""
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
            simctl*) echo "$*" >> "$LOG"; [ "$2" != boot ] || exit "${{BOOT:-0}}";;
        esac""")
        # The first loads are those of a Mac busy with a simulator's first start.
        self.stand_in('sysctl', """case "$2" in
            hw.ncpu) echo 3;;
            vm.loadavg) n=$(cat "$LOG.loads" 2>/dev/null || echo 0); echo $((n + 1)) > "$LOG.loads"
                [ "$n" -lt "$BUSY" ] && echo '{ 413.28 198.09 90.33 }' || echo '{ 5.90 98.09 90.33 }';;
        esac""")
        self.stand_in('pgrep', 'exit 1')
        self.stand_in('sleep', '[ "$1" = 5 ] && echo wait >> "$LOG" || exec /bin/sleep 1')

    def stand_in(self, name, script):
        path = self.root / 'bin' / name
        path.write_text('#!/bin/sh\n' + script + '\n')
        path.chmod(0o755)

    def run_tests(self, *arguments, busy=0, **environment):
        for file in (self.log, Path(str(self.log) + '.loads')):
            file.unlink(missing_ok=True)
        clean = {key: value for key, value in os.environ.items() if key not in ('CI', 'MOBILE_SIMULATOR', 'GITHUB_ACTIONS')}
        done = subprocess.run(['zsh', str(self.root / 'scripts/mobile.sh'), 'test', *arguments], text=True, capture_output=True, timeout=30,
                              # What the script leaves running would hold its output open, and fail here.
                              env={**clean, 'PATH': f"{self.root}/bin:{os.environ['PATH']}", 'LOG': str(self.log), 'BUSY': str(busy),
                                   'FAILS': '', **environment})
        return done, self.log.read_text().splitlines()

    def test_ci_starts_the_simulator_before_the_build_and_waits_until_the_mac_is_calm(self):
        done, steps = self.run_tests('-only-testing:NoodleMobileTests/HubChatsTests', busy=3, CI='true')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(steps, ['simctl boot PHONE', 'generate', 'xcodebuild build-for-testing', 'simctl bootstatus PHONE',
                                 'wait', 'wait', 'wait', 'xcodebuild test-without-building'])
        self.assertIn('load 5.90 on 3 cores after waiting 15s', done.stdout)

    def test_ci_tests_all_the_same_when_the_mac_stays_busy_or_the_simulator_does_not_start(self):
        done, steps = self.run_tests(busy=1_000, CI='true', BOOT='1')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(steps.count('wait'), 36)
        self.assertEqual(steps[-1], 'xcodebuild test-without-building')
        self.assertIn('load 413.28 on 3 cores after waiting 180s', done.stdout)

    def test_ci_fails_with_the_build_and_with_the_tests(self):
        done, steps = self.run_tests(CI='true', FAILS='build-for-testing')
        self.assertEqual((done.returncode, steps[-1]), (65, 'xcodebuild build-for-testing'))
        done, steps = self.run_tests(CI='true', FAILS='test-without-building')
        self.assertEqual((done.returncode, steps[-1]), (65, 'xcodebuild test-without-building'))

    def test_a_simulator_used_on_a_persons_mac_is_shut_down_whatever_the_tests_say(self):
        for fails, code in [('', 0), (' test', 65)]:
            done, steps = self.run_tests(MOBILE_SIMULATOR='1', FAILS=fails)
            self.assertEqual((done.returncode, steps), (code, ['generate', 'xcodebuild test', 'simctl shutdown PHONE']), done.stderr)

    def test_on_a_persons_mac_nothing_starts_early(self):
        done, steps = self.run_tests()
        self.assertEqual((done.returncode, steps), (0, ['generate', 'xcodebuild test']), done.stderr)


if __name__ == '__main__':
    unittest.main()
