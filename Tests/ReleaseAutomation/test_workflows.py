"""Exercise the real workflow dependency conditions, without GitHub or secrets."""
import contextlib
import datetime
import itertools
import fnmatch
import hashlib
import importlib.util
import io
import json
import plistlib
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]


def workflow(name):
    # macOS ships Ruby/Psych; no package installation is needed by these checks.
    return json.loads(subprocess.check_output([
        'ruby', '-ryaml', '-rjson', '-e',
        'puts JSON.generate(YAML.load_file(ARGV[0]))',
        str(ROOT / '.github/workflows' / name)], text=True))


def condition(text, values):
    text = text.replace('always()', 'True').replace('!cancelled()', 'True')
    for name in sorted(values, key=len, reverse=True):
        text = text.replace(name, repr(values[name]))
    text = text.replace('&&', ' and ').replace('||', ' or ')
    if re.search(r'\b(needs|github)\.', text):
        raise AssertionError('Unbound workflow context: ' + text)
    return eval('(' + text + ')', {'__builtins__': {}}, {})


def matches_paths(paths, patterns):
    # These workflow filters use only ** globs (which match across directories).
    # Evaluate ordered exclusions/re-inclusions, then GitHub's any-file rule.
    for path in paths:
        included = False
        for pattern in patterns:
            if fnmatch.fnmatchcase(path, pattern.removeprefix('!')):
                included = not pattern.startswith('!')
        if included:
            return True
    return False


class ReleaseSecretsTests(unittest.TestCase):
    """Release secrets live in environments that only main may use, never in the whole repository's reach."""

    def test_every_job_that_reads_a_secret_names_its_environment(self):
        ios = {'APP_STORE_CONNECT_API_KEY_P8', 'APP_STORE_CONNECT_KEY_ID', 'APP_STORE_CONNECT_ISSUER_ID'}
        incubator = ios | {'MACOS_CERTIFICATE_P12', 'MACOS_CERTIFICATE_PASSWORD', 'SPARKLE_PRIVATE_KEY'}
        held = {
            # TODO: Bring back once Pion has a proper release process: | {'PION_PROVISIONING_PROFILE'}
            'pion-mac-release': incubator,
            'rook-mac-release': incubator,
            'mac-release': ios | {'MACOS_CERTIFICATE_P12', 'MACOS_CERTIFICATE_PASSWORD',
                                  'MACOS_INSTALLER_CERTIFICATE_P12', 'MACOS_INSTALLER_CERTIFICATE_PASSWORD',
                                  'SPARKLE_PRIVATE_KEY', 'NOODLE_PROVISIONING_PROFILE', 'HUB_PROVISIONING_PROFILE',
                                  'CLOUDKIT_MANAGEMENT_TOKEN'},
            'ios-release': ios,
            'windows-release': {'WINSPARKLE_PRIVATE_KEY'},
            'push-production': {'CLOUDFLARE_API_TOKEN', 'CLOUDFLARE_ACCOUNT_ID', 'APNS_KEY_P8', 'APNS_KEY_ID', 'PUSH_SEAL_KEY'},
            'embed-production': {'CLOUDFLARE_API_TOKEN', 'CLOUDFLARE_ACCOUNT_ID'},
        }
        for path in sorted((ROOT / '.github/workflows').glob('*.yml')):
            for name, job in workflow(path.name)['jobs'].items():
                # A job that calls another workflow cannot name an environment; the jobs it calls do.
                read = set(re.findall(r'\$\{\{\s*secrets\.(\w+)', json.dumps(job))) - {'GITHUB_TOKEN'}
                if 'uses' in job or not read:
                    continue
                with self.subTest(workflow=path.name, job=name):
                    self.assertIn(job.get('environment'), held)
                    self.assertLessEqual(read, held[job['environment']])


class IncubatorReleaseEnvironmentTests(unittest.TestCase):
    def test_each_incubating_app_releases_from_its_own_environment(self):
        for product in ['pion', 'rook']:
            self.assertEqual(workflow(product + '-release.yml')['jobs']['release']['environment'], product + '-mac-release')


class IncubatorImagesWorkflowTests(unittest.TestCase):
    """Both products use one independent image release pipeline; app releases keep the latest channel."""

    def test_both_products_use_the_shared_pipeline(self):
        for product in ['pion', 'rook']:
            with self.subTest(product=product):
                flow = workflow(product + '-images.yml')
                triggers = flow.get('on', flow.get('true'))
                directory = f'Incubator/{product.title()}/Images'
                self.assertEqual(triggers['push']['branches'], ['main'])
                self.assertEqual(sorted(triggers['push']['paths']),
                                 [directory + '/CHANGELOG.md', directory + '/VERSION'])
                self.assertFalse(triggers['workflow_dispatch']['inputs']['publish']['default'])
                self.assertEqual(list(flow['jobs']), ['images'])
                job = flow['jobs']['images']
                self.assertEqual(job['uses'], './.github/workflows/incubator-images.yml')
                self.assertEqual(job['with']['product'], product)
                self.assertEqual(job['with']['image_directory'], directory)
                self.assertEqual(job['with']['publish'], '${{ inputs.publish == true }}')
                self.assertEqual(flow['permissions'], {'contents': 'write', 'packages': 'write'})
                self.assertFalse(flow['concurrency']['cancel-in-progress'])
                # Changes to the shared pipeline, checks and publisher must exercise both callers.
                for path in ['.github/workflows/incubator-images.yml', 'scripts/release-versions.py',
                             'scripts/publish-computer-images.sh', 'scripts/computer-image-registry.py',
                             'Computer/Images/shared/verify.sh', 'Computer/Images/tests/user.sh']:
                    self.assertTrue(matches_paths([path], triggers['pull_request']['paths']), path)

    def test_a_dated_version_pushed_to_main_publishes(self):
        jobs = workflow('incubator-images.yml')['jobs']
        self.assertIn('release-versions.py pending "$PRODUCT-images"', jobs['plan']['steps'][-1]['run'])
        publish = jobs['plan']['outputs']['publish'].strip().removeprefix('${{').removesuffix('}}')
        cases = [
            ('push', 'refs/heads/main', False, 'true', True),
            ('push', 'refs/heads/main', False, 'false', False),
            ('workflow_dispatch', 'refs/heads/main', True, 'true', True),
            ('workflow_dispatch', 'refs/heads/main', False, 'true', False),
            ('workflow_dispatch', 'refs/heads/other', True, 'true', False),
            ('pull_request', 'refs/pull/1/merge', True, 'true', False),
        ]
        for event, ref, chosen, release, expected in cases:
            with self.subTest(event=event, ref=ref, publish=chosen, release=release):
                values = {'github.event_name': event, 'github.ref': ref, 'inputs.publish': chosen,
                          'steps.plan.outputs.release': release}
                self.assertEqual(bool(condition(publish, values)), expected)

    def test_publication_follows_checks_and_tags_first(self):
        flow = workflow('incubator-images.yml')
        self.assertEqual(flow['env']['IMAGE_PREFIX'], '${{ inputs.product }}-computer')
        self.assertEqual(flow['env']['IMAGE_VERSION_FILE'], '${{ inputs.image_directory }}/VERSION')
        build, publish = flow['jobs']['build'], flow['jobs']['publish']
        self.assertEqual(build['needs'], 'plan')
        for event, release, expected in [('push', 'false', False), ('push', 'true', True),
                                         ('pull_request', 'false', True), ('workflow_dispatch', 'false', True)]:
            self.assertEqual(condition(build['if'], {'github.event_name': event, 'needs.plan.outputs.release': release}), expected)
        self.assertEqual(publish['needs'], ['plan', 'build'])
        self.assertTrue(condition(publish['if'], {'needs.plan.outputs.publish': 'true'}))
        self.assertFalse(condition(publish['if'], {'needs.plan.outputs.publish': 'false'}))
        self.assertEqual(publish['permissions']['contents'], 'write')
        names = [step.get('name', '') for step in publish['steps']]
        self.assertLess(names.index('Tag the released images'), names.index('Publish and verify public versioned and latest images'))
        tag = next(step for step in publish['steps'] if step.get('name') == 'Tag the released images')
        self.assertEqual(tag['env']['RELEASE_PRODUCTS'], '${{ format(\'["{0}-images"]\', inputs.product) }}')
        saved = [step for step in build['steps'] if 'image-builds' in json.dumps(step) or step.get('name') == 'Save tested images']
        self.assertTrue(saved)
        for step in saved:
            self.assertEqual(step['if'], "needs.plan.outputs.publish == 'true'")
        self.assertIn('sha256sum -c', json.dumps(publish))
        self.assertIn('publish-computer-images.sh', json.dumps(publish))

    def test_app_releases_do_not_build_publish_or_pin_images(self):
        for product in ['pion', 'rook']:
            with self.subTest(product=product):
                flow = workflow(product + '-release.yml')
                self.assertEqual(flow['jobs']['release']['needs'], ['plan', 'test'])
                self.assertEqual(flow['jobs']['publish']['needs'], ['plan', 'release'])
                self.assertNotIn('publish-images', flow['jobs'])
                self.assertNotIn('images', flow['jobs'])
                self.assertNotIn('container-registry.json', json.dumps(flow))
                catalogue = json.loads((ROOT / f'Incubator/{product.title()}/Support/container-registry.json').read_text())
                self.assertEqual({t['imageReference'] for t in catalogue['templates']},
                                 {f'ghcr.io/pdparchitect/{product}-computer-{kind}-image:latest' for kind in ['shell', 'desktop']})


@unittest.skip('TODO: Bring back once Pion has a proper release process')
class PionEntitlementTests(unittest.TestCase):
    """Pion's urgent notifications need an entitlement macOS honours only with a provisioning profile."""

    def test_public_releases_add_only_time_sensitive_notifications(self):
        support = ROOT / 'Incubator/Pion/Support'
        policy = plistlib.loads((support / 'Pion.entitlements').read_bytes())
        release = plistlib.loads((support / 'Pion-Release.entitlements').read_bytes())
        self.assertEqual(release, {**policy, 'com.apple.developer.usernotifications.time-sensitive': True})

    def test_the_release_gets_its_profile_and_removes_it(self):
        steps = {step.get('name'): step for step in workflow('pion-release.yml')['jobs']['release']['steps']}
        prepare = steps['Prepare signing credentials']
        self.assertEqual(prepare['env']['PION_PROVISIONING_PROFILE'], '${{ secrets.PION_PROVISIONING_PROFILE }}')
        self.assertIn('PION_PROVISIONING_PROFILE_PATH=$RUNNER_TEMP/pion.provisionprofile', prepare['run'])
        self.assertIn('$RUNNER_TEMP/pion.provisionprofile', steps['Remove ephemeral signing credentials']['run'])


class WorkflowTests(unittest.TestCase):
    def test_linux_webkit_tests_cover_the_services_and_their_local_packages(self):
        flow = workflow('server-wpe-tests.yml')
        triggers = flow.get('on', flow.get('true'))
        self.assertNotIn('pull_request_target', triggers)
        self.assertEqual(flow['permissions'], {'contents': 'read'})
        job = flow['jobs']['test']
        self.assertEqual(job['runs-on'], 'ubuntu-24.04')
        self.assertNotIn('container', job, 'AppArmor must apply to the test executables on the runner')
        commands = [step.get('run', '') for step in job['steps']]
        for suite in ['Browser', 'Applet', 'WPE']:
            self.assertIn(f'bash scripts/test-server-webkit.sh {suite}', commands)
        paths = triggers['pull_request']['paths']
        pending = [ROOT / 'Server/Browser', ROOT / 'Server/Applet']
        seen = set()
        while pending:
            package = pending.pop()
            if package in seen:
                continue
            seen.add(package)
            manifest = package / 'Package.swift'
            for target in ['Package.swift', 'Sources/Target/Source.swift', 'Tests/TargetTests/Tests.swift']:
                file = str((package / target).relative_to(ROOT))
                self.assertTrue(matches_paths([file], paths), file)
            for path in re.findall(r'\.package\(path:\s*"([^"]+)"', manifest.read_text()):
                pending.append((package / path).resolve())
        self.assertIn(ROOT / 'Shared/WPE', seen)
        self.assertFalse(matches_paths(['website/index.html'], paths))

    def test_server_webkit_build_disables_webrtc(self):
        # The Linux page proxy cannot carry WebRTC's separate transport.
        script = (ROOT / 'Server/WebKit/build-webkit.sh').read_text()
        configure = script.split('log cmake -S ', 1)[1].split('log ninja', 1)[0]
        self.assertEqual(re.findall(r'-DENABLE_WEB_RTC=(\S+)', configure), ['OFF'])

    @classmethod
    def setUpClass(cls):
        cls.flow = workflow('release.yml')
        cls.jobs = cls.flow['jobs']

    def base(self):
        return {
            'github.event_name': 'push', 'github.ref': 'refs/heads/main',
            'needs.versions.outputs.any': 'true', 'needs.checks.result': 'success', 'needs.checks-mac.result': 'success',
            'needs.workflow-lint.result': 'success', 'needs.packaging-smoke.result': 'success',
            'needs.test-noodle-macos27.result': 'success',
            **{f'needs.test-{p}.result': 'success' for p in ['noodle', 'shared', 'computer', 'applet', 'applet-rendering', 'browser', 'hub', 'mobile', 'bridge', 'terminal', 'terminal-linux', 'terminal-windows', 'server', 'server-linux', 'server-windows', 'windows', 'omarchy']},
            **{f'needs.versions.outputs.{p}': 'true' for p in ['noodle', 'computer', 'applet', 'browser', 'hub', 'mobile', 'terminal', 'server', 'omarchy', 'images']},
            **{f'needs.prepare-{p}.result': 'success' for p in ['noodle', 'computer', 'applet', 'browser', 'hub', 'mobile', 'terminal', 'server', 'omarchy', 'images']},
            'needs.prepare-windows.result': 'success',
        }

    def test_tag_gate_blocks_failed_cancelled_or_skipped_selected_products(self):
        gate = self.jobs['tag']['if']
        for selected in itertools.product([False, True], repeat=10):
            if not any(selected):
                continue
            values = self.base()
            for product, active in zip(['noodle', 'computer', 'applet', 'browser', 'hub', 'mobile', 'terminal', 'server', 'omarchy', 'images'], selected):
                values[f'needs.versions.outputs.{product}'] = str(active).lower()
                values[f'needs.prepare-{product}.result'] = 'success' if active else 'skipped'
            self.assertTrue(condition(gate, values))
            for product, active in zip(['noodle', 'computer', 'applet', 'browser', 'hub', 'mobile', 'terminal', 'server', 'omarchy', 'images'], selected):
                if active:
                    for failure in ['failure', 'cancelled', 'skipped']:
                        self.assertFalse(condition(gate, {**values, f'needs.prepare-{product}.result': failure}))
        for result in ['failure', 'cancelled', 'skipped']:
            self.assertFalse(condition(gate, {**self.base(), 'needs.checks.result': result}))
            self.assertFalse(condition(gate, {**self.base(), 'needs.checks-mac.result': result}))
            self.assertFalse(condition(gate, {**self.base(), 'needs.workflow-lint.result': result}))
            self.assertFalse(condition(gate, {**self.base(), 'needs.packaging-smoke.result': result}))

    def test_publishing_never_waits_for_a_mac(self):
        # Few Macs run at once, and a pull request's tests can hold them all while a finished release waits to upload.
        jobs = {name: job for name, job in self.jobs.items() if name.startswith('publish-')}
        for product in ['pion', 'rook']:
            jobs['publish-' + product] = workflow(product + '-release.yml')['jobs']['publish']
        # Only Apple's own tools upload to TestFlight.
        self.assertEqual(jobs.pop('publish-mobile')['runs-on'], 'macos-26')
        for name, job in jobs.items():
            self.assertTrue(job['runs-on'].startswith('ubuntu-'), name)
            runs = [step.get('run', '') for step in job['steps']]
            uses = [index for index, run in enumerate(runs) if re.search(r'^\s*zsh ', run, re.M)]
            installs = [index for index, run in enumerate(runs) if 'apt-get install -y zsh' in run]
            if uses:
                self.assertTrue(installs and installs[0] < uses[0], f'{name} needs zsh, which the Linux image lacks')

    def test_noodle_releases_only_with_noodle_for_windows(self):
        # Noodle for Windows has Noodle's version and ships in its release: its build gates Noodle's tag, and no other's.
        prepare = self.jobs['prepare-windows']
        self.assertEqual(prepare['uses'], './.github/workflows/windows-release.yml')
        self.assertEqual(prepare['needs'], ['versions', 'checks'])
        self.assertEqual(prepare['if'], self.jobs['prepare-noodle']['if'])
        gate = self.jobs['tag']['if']
        for job in ['prepare-windows', 'test-windows']:
            for result in ['failure', 'cancelled', 'skipped']:
                self.assertFalse(condition(gate, {**self.base(), f'needs.{job}.result': result}), job)
        others = {**self.base(), 'needs.versions.outputs.noodle': 'false', 'needs.prepare-noodle.result': 'skipped',
                  'needs.prepare-windows.result': 'skipped'}
        self.assertTrue(condition(gate, others))
        self.assertTrue(condition(gate, {**others, 'needs.test-windows.result': 'failure'}))
        # The app's own tests run there too, not only its build.
        self.assertIn('./scripts/test-windows.ps1', json.dumps(self.jobs['test-windows']['steps']))
        # One ZIP for each processor, named as package-windows-release.ps1 names them, for publish-noodle to attach.
        build = workflow('windows-release.yml')['jobs']['build']
        self.assertEqual(build['strategy']['matrix']['runner'], ['windows-11-arm', 'windows-2025'])
        rendered = json.dumps(build['steps'])
        self.assertIn('./scripts/install-swift-windows.ps1', rendered)
        self.assertIn('./scripts/package-windows-release.ps1', rendered)
        upload = next(step for step in build['steps'] if step.get('uses') == 'actions/upload-artifact@v6')
        self.assertEqual(upload['with']['name'], 'windows-release-${{ matrix.runner }}')
        download = [step for step in self.jobs['publish-noodle']['steps'] if step.get('uses') == 'actions/download-artifact@v7']
        self.assertIn({'pattern': 'windows-release-*', 'path': 'dist', 'merge-multiple': True}, [step['with'] for step in download])
        script = (ROOT / 'scripts/package-windows-release.ps1').read_text()
        self.assertIn('$archive = "Noodle-windows-$arch.zip"', script)
        self.assertIn('$out = "$root/dist/windows-$version"', script)
        self.assertEqual(upload['with']['path'], 'dist/windows-${{ env.NOODLE_VERSION }}/')

    def test_linux_packaging_runs_immediately_and_still_runs_on_mac(self):
        smoke = self.jobs['packaging-smoke']
        self.assertEqual(smoke['runs-on'], 'ubuntu-latest')
        for key in ['needs', 'if', 'continue-on-error']:
            self.assertNotIn(key, smoke)
        self.assertEqual(smoke['steps'][-1], {'run': 'python3 Tests/ReleaseAutomation/test_quic_packaging.py -v'})
        self.assertIn('python3 -m unittest discover -s Tests/ReleaseAutomation -v', json.dumps(self.jobs['checks-mac']['steps']))

    def test_the_checks_run_on_linux_and_again_in_full_on_a_mac(self):
        # Those that need macOS skip themselves on Linux, so the Mac runs every one of them.
        linux, mac = self.jobs['checks'], self.jobs['checks-mac']
        self.assertEqual(linux['runs-on'], 'ubuntu-latest')
        self.assertEqual(mac['runs-on'], 'macos-26')
        self.assertEqual(linux['if'], mac['if'])
        runs = [[step['run'] for step in job['steps'] if 'run' in step] for job in (linux, mac)]
        self.assertIn('apt-get install -y zsh', runs[0][0])
        checks = runs[0][1].strip().splitlines()
        self.assertEqual(checks, ['python3 -m unittest discover -s Tests/ReleaseAutomation -v',
                                  'python3 -m unittest discover -s Tests/CoverageReporting -v'])
        self.assertEqual(runs[1][0].strip().splitlines(),
                         [*checks, 'swift Tests/ReleaseAutomation/PublishReleaseTests.swift "$PWD"'])
        self.assertEqual(runs[1][1:], ['zsh scripts/verify-icons.sh'])

    def test_the_longest_mac_jobs_are_created_first(self):
        # Five Macs work at a time, and take the jobs in the order they were created.
        self.assertEqual(self.jobs['checks']['needs'], ['workflow-lint', 'versions'])
        first = {'test-noodle', 'test-computer', 'test-mobile', 'compile-pion', 'compile-rook'}
        second = {'test-shared', 'test-noodle-macos27'}
        # Signing runs alongside the tests; only the tag gate below needs them.
        for name, job in self.jobs.items():
            needs = job.get('needs', [])
            if name.startswith('prepare-'):
                self.assertFalse([n for n in needs if n.startswith('test-')], name)
            if name.startswith(('test-', 'compile-')) or name == 'checks-mac':
                mac = job['runs-on'] in ('macos-26', 'xcode-27')
                later = ['versions', 'workflow-lint'] if name in second else ['versions', 'checks']
                self.assertEqual(needs, later if mac and name not in first else ['versions'], name)

    def test_every_package_the_workflows_test_has_tests(self):
        # swift test fails a package without test targets, as when its tests move elsewhere.
        for path in sorted((ROOT / '.github/workflows').glob('*.yml')):
            for package in re.findall(r'swift test\b[^\n]*--package-path (\S+)', path.read_text()):
                self.assertIn('.testTarget(', (ROOT / package / 'Package.swift').read_text(), f'{path.name}: {package}')

    def test_release_archives_build_apple_silicon_only(self):
        # Package dependencies ignore the app targets' ARCHS; only the command line reaches them.
        script = (ROOT / 'scripts/package-xcode-release.sh').read_text()
        archive = script[script.index('xcodebuild -workspace'):script.index(' archive >&2')]
        self.assertIn(' ARCHS=arm64 ', archive)

    def test_pr_other_branch_and_no_version_change_never_tag(self):
        for changes in [
            {'github.event_name': 'pull_request'},
            {'github.ref': 'refs/heads/feature'},
            {'needs.versions.outputs.any': 'false'},
        ]:
            self.assertFalse(condition(self.jobs['tag']['if'], {**self.base(), **changes}))

    def test_publication_requires_tags_and_image_success(self):
        images = self.jobs['publish-images']
        # Explicit status handling is needed even when a direct dependency
        # succeeded: skipped preparation ancestors propagate through success().
        self.assertIn('always()', images['if'])
        self.assertTrue(condition(images['if'], {
            **self.base(), 'needs.tag.result': 'success'}))
        self.assertFalse(condition(images['if'], {
            **self.base(), 'needs.tag.result': 'failure'}))
        computer = self.jobs['publish-computer']
        values = {**self.base(), 'needs.tag.result': 'success', 'needs.publish-images.result': 'success'}
        self.assertTrue(condition(computer['if'], values))
        for result in ['failure', 'cancelled', 'skipped']:
            self.assertFalse(condition(computer['if'], {**values, 'needs.tag.result': result}))
            self.assertFalse(condition(computer['if'], {**values, 'needs.publish-images.result': result}))
        self.assertTrue(condition(computer['if'], {
            **values, 'needs.versions.outputs.images': 'false', 'needs.publish-images.result': 'skipped'}))
        noodle = self.jobs['publish-noodle']
        values['needs.publish-computer.result'] = 'success'
        values['needs.publish-applet.result'] = 'success'
        values['needs.publish-browser.result'] = 'success'
        self.assertTrue(condition(noodle['if'], values))
        self.assertFalse(condition(noodle['if'], {**values, 'needs.publish-computer.result': 'failure'}))
        self.assertFalse(condition(noodle['if'], {**values, 'needs.publish-applet.result': 'failure'}))
        self.assertFalse(condition(noodle['if'], {**values, 'needs.publish-browser.result': 'failure'}))
        browser = self.jobs['publish-browser']
        self.assertTrue(condition(browser['if'], values))
        self.assertFalse(condition(browser['if'], {**values, 'needs.tag.result': 'failure'}))
        applet = self.jobs['publish-applet']
        self.assertTrue(condition(applet['if'], values))
        self.assertFalse(condition(applet['if'], {**values, 'needs.tag.result': 'failure'}))
        mobile = self.jobs['publish-mobile']
        self.assertTrue(condition(mobile['if'], values))
        for result in ['failure', 'cancelled', 'skipped']:
            self.assertFalse(condition(mobile['if'], {**values, 'needs.tag.result': result}))
        self.assertFalse(condition(mobile['if'], {**values, 'needs.versions.outputs.mobile': 'false'}))
        terminal = self.jobs['publish-terminal']
        self.assertTrue(condition(terminal['if'], values))
        for result in ['failure', 'cancelled', 'skipped']:
            self.assertFalse(condition(terminal['if'], {**values, 'needs.tag.result': result}))
        self.assertFalse(condition(terminal['if'], {**values, 'needs.versions.outputs.terminal': 'false'}))
        server = self.jobs['publish-server']
        self.assertTrue(condition(server['if'], values))
        for result in ['failure', 'cancelled', 'skipped']:
            self.assertFalse(condition(server['if'], {**values, 'needs.tag.result': result}))
        self.assertFalse(condition(server['if'], {**values, 'needs.versions.outputs.server': 'false'}))
        omarchy = self.jobs['publish-omarchy']
        self.assertTrue(condition(omarchy['if'], values))
        for result in ['failure', 'cancelled', 'skipped']:
            self.assertFalse(condition(omarchy['if'], {**values, 'needs.tag.result': result}))
        self.assertFalse(condition(omarchy['if'], {**values, 'needs.versions.outputs.omarchy': 'false'}))

    def test_suites_run_independently_of_version_changes(self):
        # Only scripts/ci-scope.py's suites decide whether a suite runs; it runs them all for a release. Release
        # selection still gates preparation/publication, but never suppresses a suite.
        for product in ['noodle', 'shared', 'computer', 'applet', 'browser', 'hub', 'mobile', 'bridge']:
            job = self.jobs['test-' + product]
            self.assertEqual(job['if'], f"contains(fromJSON(needs.versions.outputs.suites), '{product}')")
            # The phone app uses iOS 27 APIs and Windows computers use macOS 27's custom Virtio
            # devices, which only the Xcode 27 image's SDK has.
            self.assertEqual(job['runs-on'], 'xcode-27' if product in ['mobile', 'computer'] else 'macos-26')
        self.assertEqual(workflow('mobile-release.yml')['jobs']['release']['runs-on'], 'xcode-27')
        # The Xcode 27 image ships without the Metal toolchain that Computer's SwiftTerm shaders need.
        for job in [self.jobs['test-computer'], workflow('computer-release.yml')['jobs']['release']]:
            self.assertEqual(job['runs-on'], 'xcode-27')
            self.assertIn('xcodebuild -downloadComponent MetalToolchain', json.dumps(job['steps']))
        self.assertNotIn('test-computer', self.jobs['prepare-noodle']['needs'])
        self.assertEqual(self.jobs['prepare-images']['needs'], ['versions', 'checks'])
        self.assertNotIn('swift test', json.dumps(self.jobs['checks']))

    def test_sandbox_helpers_are_built_before_the_suite(self):
        steps = self.jobs['test-noodle']['steps']
        fixture = next(i for i, step in enumerate(steps)
                       if 'Tests/build-sandbox-cli-fixture.sh' in step.get('run', ''))
        suite = next(i for i, step in enumerate(steps) if step.get('id') == 'tests')
        self.assertLess(fixture, suite)
        for index in [fixture, suite]:
            self.assertFalse(steps[index].get('continue-on-error', False))
            self.assertNotIn('if', steps[index])
        self.assertEqual(steps[suite]['env']['NOODLE_TEST_CLI_APPLICATION'],
                         '${{ github.workspace }}/.build/Sandbox CLI Tests.app')

    def test_apple27_harness_always_runs_on_the_release_image(self):
        job = self.jobs['test-noodle-macos27']
        self.assertEqual(job['runs-on'], 'xcode-27')
        # Like every suite it runs for every release and is skipped only where scripts/ci-scope.py says.
        self.assertEqual(job['if'], "contains(fromJSON(needs.versions.outputs.suites), 'noodle-macos27')")
        tests = next(step for step in job['steps'] if "--filter 'AppleLocalModelsTests" in step.get('run', ''))
        for step in job['steps']:
            self.assertNotIn('if', step)
            self.assertFalse(step.get('continue-on-error', False))
        self.assertFalse(job.get('continue-on-error', False))
        self.assertIn('set -euo pipefail', tests['run'])
        self.assertIn('localModelsSupported', tests['run'])
        self.assertIn('build-mlx-metal.sh', tests['run'])
        self.assertEqual(tests['env']['NOODLE_APPLE_HARNESS_ONLY'], '1')
        # The app's own tests need the whole package, so this step goes without that.
        layout = job['steps'][-1]
        self.assertEqual(layout['run'], 'swift test --disable-sandbox --filter TranscriptLayoutTests')
        self.assertNotIn('env', layout)
    def test_selected_test_failures_block_tagging(self):
        # Preparation does not wait for the tests, so this gate is all that keeps a failed suite from shipping.
        tests = [name for name in self.jobs if name.startswith('test-')]
        self.assertIn('test-shared', tests)
        for name in tests:
            self.assertIn(name, self.jobs['tag']['needs'])
            for result in ['failure', 'cancelled', 'skipped']:
                self.assertFalse(condition(self.jobs['tag']['if'], {
                    **self.base(), f'needs.{name}.result': result}), name)
        # A Hub-only release still requires Noodle's tests: the Hub ships Noodle's runtime.
        hub_only = {**self.base(), **{f'needs.versions.outputs.{p}': 'false' for p in ['noodle', 'computer', 'applet', 'browser', 'mobile', 'images']}}
        self.assertTrue(condition(self.jobs['tag']['if'], hub_only))
        for result in ['failure', 'cancelled', 'skipped']:
            self.assertFalse(condition(self.jobs['tag']['if'], {**hub_only, 'needs.test-noodle.result': result}))
        # The phone app shares no code with Noodle, so a Mobile-only release does not wait for its tests.
        mobile_only = {**self.base(), **{f'needs.versions.outputs.{p}': 'false' for p in ['noodle', 'computer', 'applet', 'browser', 'hub', 'images']}}
        for result in ['failure', 'cancelled', 'skipped']:
            self.assertTrue(condition(self.jobs['tag']['if'], {**mobile_only, 'needs.test-noodle.result': result}))
        # A Noodle-only release accepts skipped Computer tests and preparation.
        self.assertTrue(condition(self.jobs['tag']['if'], {
            **self.base(), 'needs.versions.outputs.computer': 'false',
            'needs.test-computer.result': 'skipped', 'needs.prepare-computer.result': 'skipped'}))

    def test_noodle_release_checks_sdk_and_metal_before_signing(self):
        job = workflow('prepare-noodle-release.yml')['jobs']['release']
        self.assertEqual(job['runs-on'], 'xcode-27')
        steps = job['steps']
        prerequisite = next(i for i, step in enumerate(steps) if 'sdk_version=' in step.get('run', ''))
        signing = next(i for i, step in enumerate(steps) if 'MACOS_CERTIFICATE_P12' in step.get('env', {}))
        self.assertLess(prerequisite, signing)
        package = next(i for i, step in enumerate(steps) if 'scripts/package-xcode-release.sh Noodle' in step.get('run', ''))
        self.assertLess(signing, package)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for name, body in {
                'xcrun': 'printf "%s\\n" "$FIXTURE_SDK"',
                'xcodebuild': 'printf "%s\\n" "$*" > "$FIXTURE_METAL_LOG"; exit "$FIXTURE_METAL_STATUS"',
            }.items():
                path = root / name
                path.write_text('#!/bin/sh\n' + body + '\n')
                path.chmod(0o700)
            for sdk, metal_status, succeeds in [('26.5', '0', False), ('27.0', '0', True), ('27.0', '1', False)]:
                with self.subTest(sdk=sdk, metal_status=metal_status):
                    log = root / 'metal.log'
                    log.unlink(missing_ok=True)
                    result = subprocess.run(['/bin/zsh', '-c', steps[prerequisite]['run']],
                        env=dict(os.environ, PATH=f'{root}:/usr/bin:/bin', FIXTURE_SDK=sdk,
                                 FIXTURE_METAL_STATUS=metal_status, FIXTURE_METAL_LOG=str(log)),
                        capture_output=True, text=True)
                    self.assertEqual(result.returncode == 0, succeeds, result.stderr)
                    if sdk == '26.5':
                        self.assertFalse(log.exists())
                    else:
                        self.assertEqual(log.read_text().strip(), '-downloadComponent MetalToolchain')

    def test_incomplete_publication_cannot_report_release_success(self):
        complete = self.jobs['complete']
        self.assertIn('always()', complete['if'])
        step = complete['steps'][0]
        source = step['run'].split("\n", 1)[1].rsplit("\nPY", 1)[0]
        for selected in [['noodle'], ['computer', 'images'], ['applet'], ['browser'], ['hub'], ['mobile'], ['terminal'], ['server'], ['omarchy'], ['noodle', 'applet', 'browser', 'hub', 'mobile', 'terminal', 'server', 'omarchy'], ['images']]:
            environment = {**os.environ, 'RELEASE_PRODUCTS': json.dumps(selected),
                           **{p.upper() + '_RESULT': 'success' if p in selected else 'skipped'
                              for p in ['noodle', 'computer', 'applet', 'browser', 'hub', 'mobile', 'terminal', 'server', 'omarchy', 'images']}}
            passed = subprocess.run(['python3', '-c', source], env=environment, capture_output=True)
            self.assertEqual(passed.returncode, 0, passed.stderr)
            for product in selected:
                for failure in ['skipped', 'failure', 'cancelled']:
                    failed = subprocess.run(['python3', '-c', source], env={
                        **environment, product.upper() + '_RESULT': failure}, capture_output=True)
                    self.assertNotEqual(failed.returncode, 0)

    def test_keyboard_trial_is_manual_on_main_and_internal_only(self):
        flow = workflow('keyboard-trial.yml')
        self.assertEqual(list(flow.get('on', flow.get('true'))), ['workflow_dispatch'])
        self.assertEqual(flow['permissions'], {'contents': 'read'})
        self.assertEqual(list(flow['jobs']), ['trial'])
        job = flow['jobs']['trial']
        self.assertTrue(condition(job['if'], {'github.ref': 'refs/heads/main'}))
        self.assertFalse(condition(job['if'], {'github.ref': 'refs/heads/feature'}))
        self.assertEqual(job['environment'], 'ios-release')
        self.assertEqual(job['runs-on'], 'xcode-27')
        package = job['steps'][-1]
        self.assertEqual(package['env']['MOBILE_BUILD'], '${{ github.run_number }}.${{ github.run_attempt }}.1')
        self.assertNotIn('scripts/testflight.py', json.dumps(job))
        self.assertIn('testFlightInternalTestingOnly -bool YES', (ROOT / 'scripts/mobile.sh').read_text())
        self.assertNotIn('Dictation Trial', (ROOT / 'Mobile/CHANGELOG.md').read_text())

    def test_keyboard_trial_upload_requires_successful_packaging(self):
        # Run the actual step with a stand-in for the signing and upload commands.
        step = workflow('keyboard-trial.yml')['jobs']['trial']['steps'][-1]
        self.assertEqual(step['shell'], 'bash')
        for result in [0, 1]:
            with self.subTest(package_exit=result), tempfile.TemporaryDirectory() as directory:
                folder = Path(directory)
                summary = folder / 'summary'
                tool = folder / 'zsh'
                tool.write_text("""#!/bin/bash
set -eu
test "$(cat "$APPLE_API_KEY_PATH")" = sample
test -z "${APP_STORE_CONNECT_API_KEY_P8:-}"
echo "$*"
if [[ "$2" == package-keyboard ]]; then exit "$PACKAGE_EXIT"; fi
""")
                tool.chmod(0o755)
                run = subprocess.run(['bash', '-c', step['run']], cwd=ROOT, text=True, capture_output=True, env={
                    'PATH': directory + os.pathsep + os.environ['PATH'], 'MOBILE_BUILD': '12.3.1',
                    'RUNNER_TEMP': directory, 'APP_STORE_CONNECT_API_KEY_P8': 'sample',
                    'GITHUB_STEP_SUMMARY': str(summary), 'PACKAGE_EXIT': str(result)})
                self.assertEqual(run.returncode, result, run.stderr)
                self.assertFalse((folder / 'keyboard-trial.p8').exists())
                expected = ['scripts/mobile.sh package-keyboard 12.3.1 dist/keyboard-trial']
                if result == 0:
                    expected.append('scripts/mobile.sh upload dist/keyboard-trial/Noodle-Mobile.ipa')
                    self.assertIn('Previous Builds', summary.read_text())
                self.assertEqual(run.stdout.splitlines(), expected)

    def test_testflight_handover_follows_only_complete_trusted_releases(self):
        # Its own workflow, so waiting for Apple or failing there never holds back the Suite.
        self.assertNotIn('testflight-mobile', self.jobs)
        flow = workflow('testflight.yml')
        triggers = flow.get('on', flow.get('true'))
        self.assertEqual(triggers['workflow_run']['workflows'],
                         ['Validate and release versions', 'Publish verified release artifacts'])
        self.assertEqual(triggers['workflow_run']['types'], ['completed'])
        self.assertEqual(flow['permissions'], {'contents': 'read'})
        self.assertFalse(flow['concurrency']['cancel-in-progress'])
        job = flow['jobs']['external']
        values = {'github.ref': 'refs/heads/main', 'github.event_name': 'workflow_run',
                  'github.repository': 'pdparchitect/noodle',
                  'github.event.workflow_run.conclusion': 'success',
                  'github.event.workflow_run.head_branch': 'main',
                  'github.event.workflow_run.head_repository.full_name': 'pdparchitect/noodle',
                  'github.event.workflow_run.event': 'push'}
        self.assertTrue(condition(job['if'], values))
        self.assertTrue(condition(job['if'], {**values, 'github.event_name': 'workflow_dispatch'}))
        for changes in [
            {'github.ref': 'refs/heads/feature'},
            {'github.event.workflow_run.conclusion': 'failure'},
            {'github.event.workflow_run.conclusion': 'cancelled'},
            {'github.event.workflow_run.head_branch': 'feature'},
            {'github.event.workflow_run.head_repository.full_name': 'someone/noodle'},
            {'github.event.workflow_run.event': 'pull_request'},
        ]:
            self.assertFalse(condition(job['if'], {**values, **changes}))
        checkout = job['steps'][0]
        self.assertEqual(checkout['with']['fetch-depth'], 0)
        self.assertIn('github.event.workflow_run.head_sha', checkout['with']['ref'])
        self.assertIn('python3 scripts/testflight.py', json.dumps(job))

    def test_website_deploys_in_a_job_after_the_one_that_uploads_it(self):
        # GitHub lists an uploaded artifact reliably only once its job has ended; deploying from the same job
        # sometimes finds no artifact at all.
        jobs = workflow('website.yml')['jobs']
        def jobs_using(action):
            return [name for name, job in jobs.items() if any(action in (step.get('uses') or '') for step in job.get('steps', []))]
        upload, deploy = jobs_using('actions/upload-pages-artifact'), jobs_using('actions/deploy-pages')
        self.assertEqual(len(upload), 1)
        self.assertEqual(len(deploy), 1)
        self.assertNotEqual(upload, deploy)
        needs = jobs[deploy[0]].get('needs', [])
        self.assertIn(upload[0], [needs] if isinstance(needs, str) else needs)

    def test_linux_release_builds_install_python_before_stamping(self):
        for product, job, script in [('server', 'build', 'package-server-release.sh'),
                                     ('terminal', 'linux', 'package-terminal-linux-release.sh')]:
            steps = workflow(f'{product}-release.yml')['jobs'][job]['steps']
            commands = '\n'.join(step.get('run', '') for step in steps)
            setup, build, _ = commands.partition(f'bash scripts/{script}')
            self.assertTrue(build, script)
            self.assertRegex(setup, r'apt-get install [^\n]*\bpython3\b', product)

    def test_every_server_archive_published_is_built(self):
        # The publish script refuses to run without each archive, so each needs a job that builds it.
        published = re.findall(r'Noodle-Server-[A-Za-z0-9_-]+\.(?:zip|tar\.gz)',
                               (ROOT / 'scripts/publish-server-release.sh').read_text())
        rendered = json.dumps(workflow('server-release.yml'))
        builders = {'macos': 'package-server-macos-release.sh', 'linux': 'package-server-release.sh',
                    'windows': 'package-server-windows-release.ps1'}
        # Noodle Server Computer, ncomputerd's own archive, Noodle Server Applet, nappletd's, and Noodle Server Browser,
        # nbrowserd's, for each Linux processor, packed beside noodled's. Each with the source of what it carries, beside it.
        for product in ['Computer', 'Applet', 'Browser']:
            for processor in ['arm64', 'x86_64']:
                self.assertIn(f'Noodle-Server-{product}-linux-{processor}.tar.gz', published)
                self.assertIn(f'Noodle-Server-{product}-linux-{processor}-sources.tar.gz', published)
        for archive in set(published):
            platform = archive.removeprefix('Noodle-Server-').split('-')[0]
            builder = {'Computer': 'package-server-computer-release.sh',
                       'Applet': 'package-server-webkit-release.sh Applet',
                       'Browser': 'package-server-webkit-release.sh Browser'}.get(platform) or builders[platform]
            self.assertIn(builder, rendered, archive)
        # Signing and notarizing the Mac archive needs the release secrets.
        self.assertEqual(self.jobs['prepare-server'].get('secrets'), 'inherit')

    def test_preparation_is_read_only_and_publication_uses_artifacts(self):
        for name in ['prepare-noodle-release.yml', 'windows-release.yml', 'computer-release.yml', 'applet-release.yml', 'browser-release.yml', 'hub-release.yml', 'mobile-release.yml', 'terminal-release.yml', 'server-release.yml', 'omarchy-release.yml', 'computer-images.yml']:
            prepare = workflow(name)
            self.assertEqual(prepare['permissions'], {'contents': 'read'})
            rendered = json.dumps(prepare)
            for write in ['gh release create', 'docker push', 'git push']:
                self.assertNotIn(write, rendered)
            self.assertIn('actions/upload-artifact@v6', rendered)
        for job in ['publish-noodle', 'publish-computer', 'publish-applet', 'publish-browser', 'publish-hub', 'publish-mobile', 'publish-terminal', 'publish-server', 'publish-omarchy', 'publish-images']:
            self.assertIn('tag', self.jobs[job]['needs'])
            self.assertIn('actions/download-artifact@v7', json.dumps(self.jobs[job]))

    def test_noodle_publishes_fixed_name_assets_only_after_checksum_verification(self):
        publish = next(step['run'] for step in self.jobs['publish-noodle']['steps']
                       if 'gh release create' in step.get('run', ''))
        for scenario in ['valid', 'missing-feed', 'corrupt', 'corrupt-dmg', 'missing-dmg', 'corrupt-windows', 'missing-windows', 'existing']:
            with self.subTest(scenario=scenario), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                (root / 'dist').mkdir()
                (root / 'bin').mkdir()
                (root / 'VERSION').write_text('1.2.3\n')
                archive = 'Noodle-arm64.zip'
                (root / 'dist' / archive).write_bytes(b'prepared archive')
                digest = hashlib.sha256(b'prepared archive').hexdigest()
                (root / 'dist' / (archive + '.sha256')).write_text(f'{digest}  {archive}\n')
                disk_image = 'Noodle-arm64.dmg'
                (root / 'dist' / disk_image).write_bytes(b'prepared archive')
                (root / 'dist' / (disk_image + '.sha256')).write_text(f'{digest}  {disk_image}\n')
                for name in ['appcast.xml', 'release-notes.md']:
                    (root / 'dist' / name).write_text('fixture')
                if scenario != 'missing-feed':
                    (root / 'dist' / 'appcast-windows.xml').write_text('fixture')
                for name in ['Noodle-windows-arm64.zip', 'Noodle-windows-x86_64.zip', 'Noodle-windows-arm64.msi', 'Noodle-windows-x86_64.msi']:
                    (root / 'dist' / name).write_bytes(b'prepared archive')
                    (root / 'dist' / (name + '.sha256')).write_text(f'{digest}  {name}\n')
                if scenario == 'corrupt-windows':
                    (root / 'dist' / 'Noodle-windows-x86_64.zip').write_bytes(b'modified archive')
                if scenario == 'missing-windows':
                    (root / 'dist' / 'Noodle-windows-arm64.zip').unlink()
                if scenario == 'corrupt':
                    (root / 'dist' / archive).write_bytes(b'modified archive')
                if scenario == 'corrupt-dmg':
                    (root / 'dist' / disk_image).write_bytes(b'modified disk image')
                if scenario == 'missing-dmg':
                    (root / 'dist' / disk_image).unlink()
                gh = root / 'bin' / 'gh'
                gh.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$TEST_GH_LOG"\n'
                              'if [ "$1 $2" = "release view" ]; then exit "$TEST_RELEASE_EXISTS"; fi\n')
                gh.chmod(0o700)
                log = root / 'commands.log'
                log.touch()
                result = subprocess.run(['bash', '-e', '-o', 'pipefail', '-c', publish], cwd=root,
                    env={**os.environ, 'PATH': str(root / 'bin') + os.pathsep + os.environ['PATH'],
                         'TEST_GH_LOG': str(log), 'TEST_RELEASE_EXISTS': '0' if scenario == 'existing' else '1'},
                    capture_output=True, text=True)
                commands = log.read_text()
                if scenario == 'valid':
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn('--draft --verify-tag', commands)
                    self.assertIn('release edit v1.2.3 --draft=false --latest', commands)
                    self.assertNotIn('--clobber', commands)
                if scenario == 'valid':
                    self.assertIn('release create v1.2.3 dist/Noodle-arm64.zip dist/Noodle-arm64.zip.sha256 dist/appcast.xml', commands)
                    self.assertIn('dist/Noodle-arm64.dmg dist/Noodle-arm64.dmg.sha256', commands)
                    self.assertIn('dist/Noodle-windows-arm64.zip dist/Noodle-windows-arm64.zip.sha256 '
                                  'dist/Noodle-windows-x86_64.zip dist/Noodle-windows-x86_64.zip.sha256 '
                                  'dist/Noodle-windows-arm64.msi dist/Noodle-windows-arm64.msi.sha256 '
                                  'dist/Noodle-windows-x86_64.msi dist/Noodle-windows-x86_64.msi.sha256 '
                                  'dist/appcast-windows.xml', commands)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertNotIn('release create', commands)
                    self.assertNotIn('release edit', commands)

    def test_computer_packaging_has_guest_helper_toolchain(self):
        steps = workflow('computer-release.yml')['jobs']['release']['steps']
        setup = next(i for i, step in enumerate(steps)
                     if step.get('uses', '').startswith('actions/setup-go@'))
        package = next(i for i, step in enumerate(steps)
                       if 'scripts/package-xcode-release.sh Computer' in step.get('run', ''))
        self.assertLess(setup, package)
        self.assertEqual(steps[setup]['with']['go-version'], '1.26.x')
        # The helper builds directly from standard-library-only source, without go.mod.
        self.assertFalse(steps[setup]['with']['cache'])

    def test_file_versions_drive_main_push_without_tag_event_recursion(self):
        # YAML 1.1 interprets the key "on" as true.
        triggers = self.flow.get('on', self.flow.get('true'))
        self.assertEqual(triggers['push']['branches'], ['main'])
        self.assertNotIn('tags', triggers['push'])
        self.assertIn('workflow_dispatch', triggers)
        for name in ['prepare-noodle-release.yml', 'windows-release.yml', 'computer-release.yml', 'applet-release.yml', 'browser-release.yml', 'hub-release.yml', 'mobile-release.yml', 'terminal-release.yml', 'server-release.yml', 'omarchy-release.yml', 'computer-images.yml']:
            child = workflow(name)
            self.assertNotIn('push', child.get('on', child.get('true')))
        self.assertEqual(self.jobs['tag']['needs'], [
            'versions', 'workflow-lint', 'packaging-smoke', 'checks', 'checks-mac', 'test-noodle', 'test-shared', 'test-noodle-macos27', 'test-computer', 'test-applet', 'test-applet-rendering', 'test-browser', 'test-hub', 'test-mobile', 'test-bridge', 'test-terminal', 'test-terminal-linux', 'test-terminal-windows', 'test-server', 'test-server-linux', 'test-server-windows', 'test-windows', 'test-omarchy',
            'prepare-noodle', 'prepare-windows', 'prepare-computer', 'prepare-applet', 'prepare-browser', 'prepare-hub', 'prepare-mobile', 'prepare-terminal', 'prepare-server', 'prepare-omarchy', 'prepare-images'])

    def test_documentation_only_changes_skip_app_ci_but_release_inputs_do_not(self):
        triggers = self.flow.get('on', self.flow.get('true'))
        docs = ['README.md', 'AGENTS.md', '.github/pull_request_template.md',
                'Computer/README.md', 'Computer/Bridge/README.md',
                'Computer/Images/README.md', 'Applet/RELEASING.md', 'Browser/README.md', 'Browser/RELEASING.md',
                'Hub/README.md', 'Hub/RELEASING.md', 'Mobile/README.md',
                'docs/releases.md', 'docs/example-diagram.svg',
                'docs/example-diagram.json', 'website/index.html',
                'website/assets/noodle.png',
                'CHANGELOG.md', 'Computer/CHANGELOG.md', 'Applet/CHANGELOG.md', 'Browser/CHANGELOG.md', 'Hub/CHANGELOG.md',
                'Mobile/CHANGELOG.md', 'Computer/Images/CHANGELOG.md']
        required = ['VERSION', 'Computer/VERSION', 'Applet/VERSION', 'Browser/VERSION', 'Hub/VERSION', 'Mobile/VERSION', 'Computer/Images/VERSION',
                    'Sources/NoodleCore/MessengerDocumentation.swift', 'Package.swift',
                    'Tests/NoodleAppTests/ScreenCaptureTests.swift', 'Project.swift',
                    'Support/AppIcon.png', 'Support/update-milestones.json',
                    'Computer/Images/desktop/Dockerfile', 'Applet/Support/Info.plist', 'Hub/Support/Info.plist', 'Mobile/Project.swift',
                    '.github/workflows/release.yml']
        for event in ['push', 'pull_request']:
            patterns = triggers[event]['paths']
            self.assertFalse(matches_paths(docs, patterns), event)
            for path in required:
                with self.subTest(event=event, path=path):
                    self.assertTrue(matches_paths([path], patterns))
                    self.assertTrue(matches_paths(docs + [path], patterns))

    def test_image_docs_skip_builds_but_image_changes_and_releases_still_run(self):
        flow = workflow('computer-images.yml')
        triggers = flow.get('on', flow.get('true'))
        patterns = triggers['pull_request']['paths']
        docs = ['README.md', 'Computer/Images/README.md']
        self.assertFalse(matches_paths(docs, patterns))
        self.assertIn('workflow_call', triggers)
        for path in ['Computer/Images/VERSION', 'Computer/Images/CHANGELOG.md',
                     'Computer/Images/desktop/Dockerfile', 'Computer/Images/shared/verify.sh',
                     'Computer/Images/tests/desktop.sh',
                     'Computer/Images/desktop/overlay/usr/share/backgrounds/desktop-wallpaper.png',
                     '.github/workflows/computer-images.yml']:
            with self.subTest(path=path):
                self.assertTrue(matches_paths(docs + [path], patterns))

    def test_suite_only_runs_for_successful_trusted_main_releases(self):
        flow = workflow('suite-release.yml')
        triggers = flow.get('on', flow.get('true'))
        self.assertEqual(triggers['workflow_run']['workflows'],
                         ['Validate and release versions', 'Publish verified release artifacts'])
        values = {'github.ref': 'refs/heads/main', 'github.event_name': 'workflow_run',
                  'github.repository': 'pdparchitect/noodle',
                  'github.event.workflow_run.conclusion': 'success',
                  'github.event.workflow_run.head_branch': 'main',
                  'github.event.workflow_run.head_repository.full_name': 'pdparchitect/noodle',
                  'github.event.workflow_run.event': 'push'}
        gate = flow['jobs']['plan']['if']
        self.assertTrue(condition(gate, values))
        self.assertTrue(condition(gate, {**values, 'github.event_name': 'workflow_dispatch'}))
        for changes in [
            {'github.ref': 'refs/heads/feature'},
            {'github.event.workflow_run.conclusion': 'failure'},
            {'github.event.workflow_run.head_branch': 'feature'},
            {'github.event.workflow_run.head_repository.full_name': 'someone/noodle'},
            {'github.event.workflow_run.event': 'pull_request'},
        ]:
            self.assertFalse(condition(gate, {**values, **changes}))
        self.assertFalse(flow['concurrency']['cancel-in-progress'])

    def test_suite_noop_skips_macos_and_reuse_skips_signing_and_packaging(self):
        flow = workflow('suite-release.yml')
        assemble = flow['jobs']['assemble']
        steps = assemble['steps']
        for action in ['none', 'reuse', 'build']:
            values = {'needs.plan.outputs.action': action}
            self.assertEqual(condition(assemble['if'], values), action != 'none')
            for step in steps:
                if 'MACOS_CERTIFICATE_P12' in step.get('env', {}) or 'package-dmg.sh' in step.get('run', ''):
                    self.assertEqual(condition(step['if'], values), action == 'build')
        rendered = json.dumps(flow)
        for compiler in ['swift build', 'build-app.sh', 'package-release.sh']:
            self.assertNotIn(compiler, rendered)
        self.assertIn('actions/cache/restore@v5', rendered)
        self.assertIn('actions/cache/save@v5', rendered)
        retained = next(i for i, step in enumerate(steps) if step.get('with', {}).get('name') == 'suite-release-assets')
        published = next(i for i, step in enumerate(steps) if 'suite-release.py publish' in step.get('run', ''))
        self.assertLess(retained, published)

    def test_suite_signs_and_notarizes_both_installers_from_the_same_apps(self):
        steps = workflow('suite-release.yml')['jobs']['assemble']['steps']
        index = {name: next(i for i, step in enumerate(steps) if name in step.get('run', ''))
                 for name in ['MACOS_INSTALLER_CERTIFICATE_P12', 'package-dmg.sh', 'build-installers.py']}
        signing, installers = steps[index['MACOS_INSTALLER_CERTIFICATE_P12']], steps[index['build-installers.py']]
        self.assertEqual(signing['env']['MACOS_INSTALLER_CERTIFICATE_P12'], '${{ secrets.MACOS_INSTALLER_CERTIFICATE_P12 }}')
        self.assertIn('Developer ID Installer:', signing['run'])
        self.assertIn('NOODLE_INSTALLER_IDENTITY=', signing['run'])
        self.assertEqual(installers['run'],
                         'python3 scripts/build-installers.py dist/suite --sign "$NOODLE_INSTALLER_IDENTITY" --notarize')
        for action in ['none', 'reuse', 'build']:
            self.assertEqual(condition(installers['if'], {'needs.plan.outputs.action': action}), action == 'build')
        retained = next(i for i, step in enumerate(steps) if step.get('with', {}).get('name') == 'suite-release-assets')
        self.assertLess(index['MACOS_INSTALLER_CERTIFICATE_P12'], index['build-installers.py'])
        self.assertLess(index['package-dmg.sh'], index['build-installers.py'])
        self.assertLess(index['build-installers.py'], retained)
        cleanup = steps[-1]
        self.assertEqual(cleanup['if'], 'always()')
        self.assertIn('suite-installer.p12', cleanup['run'])

    def test_push_deploys_from_main_only_after_its_tests(self):
        flow = workflow('push.yml')
        triggers = flow.get('on', flow.get('true'))
        self.assertEqual(triggers['push']['branches'], ['main'])
        self.assertIn('workflow_dispatch', triggers)
        for event in ['push', 'pull_request']:
            patterns = triggers[event]['paths']
            for path in ['Push/Package.swift', 'Push/Sources/PushCore/PushService.swift', 'Push/Dockerfile',
                         'Push/worker/wrangler.toml', 'Push/worker/src/index.ts', '.github/workflows/push.yml']:
                self.assertTrue(matches_paths([path], patterns), f'{event}: {path}')
            self.assertFalse(matches_paths(['Push/CHANGELOG.md', 'Sources/HubCore/HubBots.swift'], patterns), event)
        jobs = flow['jobs']
        deploy = jobs['deploy']
        self.assertEqual(deploy['environment'], 'push-production')
        self.assertEqual(deploy['needs'], ['test-linux', 'worker', 'image'])
        for event, ref, deploys in [('push', 'refs/heads/main', True), ('workflow_dispatch', 'refs/heads/main', True),
                                    ('pull_request', 'refs/heads/main', False), ('workflow_dispatch', 'refs/heads/feature', False)]:
            self.assertEqual(condition(deploy['if'], {'github.event_name': event, 'github.ref': ref}), deploys, (event, ref))
        # Only the deploy job sees secrets, and it hands the app's to wrangler in a file, not on a command line.
        for name, job in jobs.items():
            if name != 'deploy':
                self.assertNotIn('secrets.', json.dumps(job), name)
        step = next(step for step in deploy['steps'] if 'wrangler deploy' in step.get('run', ''))
        self.assertIn('npx wrangler deploy --secrets-file "$secrets"', step['run'])
        self.assertIn('umask 077', step['run'])
        self.assertEqual(sorted(step['env']), ['APNS_KEY_ID', 'APNS_KEY_P8', 'CLOUDFLARE_ACCOUNT_ID', 'CLOUDFLARE_API_TOKEN', 'PUSH_SEAL_KEY'])
        self.assertIn('swift test --disable-sandbox --package-path Push ', json.dumps(self.jobs['test-shared']))

    def test_push_pins_what_it_runs_and_reads_only(self):
        flow = workflow('push.yml')
        self.assertEqual(flow['permissions'], {'contents': 'read'})
        for name, job in flow['jobs'].items():
            self.assertNotIn('permissions', job, name)
            for step in job['steps']:
                if 'uses' in step:
                    self.assertRegex(step['uses'], r'^[\w.-]+/[\w.-]+@[0-9a-f]{40}$', name)
                if step.get('uses', '').startswith('actions/checkout@'):
                    self.assertIs(step['with']['persist-credentials'], False, name)
        self.assertRegex(flow['jobs']['test-linux']['container'], r'^swift:6\.4\.1-noble@sha256:[0-9a-f]{64}$')
        dockerfile = (ROOT / 'Push' / 'Dockerfile').read_text()
        bases = re.findall(r'^FROM (?:--platform=\S+ )?(\S+)', dockerfile, re.MULTILINE)
        self.assertEqual(len(bases), 2)
        for base in bases:
            self.assertRegex(base, r'@sha256:[0-9a-f]{64}$')
        self.assertIn(flow['jobs']['test-linux']['container'], bases, 'CI tests on the toolchain the image builds with')
        self.assertIn('--force-resolved-versions', dockerfile)

    def test_embed_deploys_from_main_only_after_its_tests(self):
        flow = workflow('embed.yml')
        triggers = flow.get('on', flow.get('true'))
        self.assertEqual(triggers['push']['branches'], ['main'])
        self.assertIn('workflow_dispatch', triggers)
        for event in ['push', 'pull_request']:
            patterns = triggers[event]['paths']
            for path in ['Embed/src/index.ts', 'Embed/test/index.test.mjs', 'Embed/wrangler.toml',
                         'Embed/package-lock.json', '.github/workflows/embed.yml']:
                self.assertTrue(matches_paths([path], patterns), f'{event}: {path}')
            self.assertFalse(matches_paths(['Embed/README.md', 'Push/worker/src/index.ts'], patterns), event)
        jobs = flow['jobs']
        self.assertIn('npm test', json.dumps(jobs['worker']))
        deploy = jobs['deploy']
        self.assertEqual(deploy['environment'], 'embed-production')
        self.assertEqual(deploy['needs'], ['worker'])
        for event, ref, deploys in [('push', 'refs/heads/main', True), ('workflow_dispatch', 'refs/heads/main', True),
                                    ('pull_request', 'refs/heads/main', False), ('workflow_dispatch', 'refs/heads/feature', False)]:
            self.assertEqual(condition(deploy['if'], {'github.event_name': event, 'github.ref': ref}), deploys, (event, ref))
        # Only the deploy step sees secrets, and only Cloudflare's: the Worker has none of its own.
        for name, job in jobs.items():
            if name != 'deploy':
                self.assertNotIn('secrets.', json.dumps(job), name)
        step = next(step for step in deploy['steps'] if 'wrangler deploy' in step.get('run', ''))
        self.assertEqual(sorted(step['env']), ['CLOUDFLARE_ACCOUNT_ID', 'CLOUDFLARE_API_TOKEN'])
        self.assertEqual([step for step in deploy['steps'] if 'secrets.' in json.dumps(step)], [step])

    def test_embed_pins_what_it_runs_and_reads_only(self):
        flow = workflow('embed.yml')
        self.assertEqual(flow['permissions'], {'contents': 'read'})
        self.assertIs(flow['concurrency']['cancel-in-progress'], False)
        for name, job in flow['jobs'].items():
            self.assertNotIn('permissions', job, name)
            for step in job['steps']:
                if 'uses' in step:
                    self.assertRegex(step['uses'], r'^[\w.-]+/[\w.-]+@[0-9a-f]{40}$', name)
                if step.get('uses', '').startswith('actions/checkout@'):
                    self.assertIs(step['with']['persist-credentials'], False, name)
                if 'npm ci' in step.get('run', ''):
                    self.assertIn('--ignore-scripts', step['run'], name)

def ci_scope(root=ROOT):
    spec = importlib.util.spec_from_file_location('ci_scope', root / 'scripts/ci-scope.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def suite_gate(text, suites):
    # The one expression the suite gates use, after any plain conditions in front of it.
    match = re.fullmatch(r"(?:(.*) && )?contains\(fromJSON\(needs\.versions\.outputs\.suites\), '([\w-]+)'\)", text)
    return match[2] in suites, match[1]


class ScopeGateTests(unittest.TestCase):
    """How the versions job's suites decide which test jobs take a runner."""
    @classmethod
    def setUpClass(cls):
        cls.scope = ci_scope()
        cls.jobs = workflow('release.yml')['jobs']

    def test_every_test_job_and_the_checks_run_only_for_their_own_suite(self):
        gated = sorted(name for name in self.jobs if name.startswith('test-')) + ['checks']
        self.assertEqual(sorted(self.scope.EVERYTHING), sorted(name.removeprefix('test-') for name in gated))
        for name in gated:
            suite = name.removeprefix('test-')
            self.assertEqual(suite_gate(self.jobs[name]['if'], [suite])[0], True, name)
            self.assertEqual(suite_gate(self.jobs[name]['if'], [s for s in self.scope.EVERYTHING if s != suite])[0], False)
            # A suite that does not run is skipped, which "CI passed" accepts and the tag gate never does.
            self.assertIn(name, self.jobs['tag']['needs'])
            if name != 'test-applet-rendering':
                self.assertIn(name, self.jobs['ci-passed']['needs'])
        for name in ('tag', 'ci-passed'):
            self.assertIn('checks-mac', self.jobs[name]['needs'])
        self.assertEqual(suite_gate(self.jobs['test-applet-rendering']['if'], [])[1],
                         "github.event_name != 'pull_request' && github.ref == 'refs/heads/main'")
        versions = self.jobs['versions']
        self.assertEqual(versions['outputs']['suites'], '${{ steps.scope.outputs.suites }}')
        ids = [step.get('id') for step in versions['steps']]
        self.assertLess(ids.index('versions'), ids.index('scope'))
        scope = versions['steps'][ids.index('scope')]
        self.assertEqual(scope['run'], 'python3 scripts/ci-scope.py')
        self.assertEqual(scope['env']['RELEASE'], '${{ steps.versions.outputs.any }}')
        self.assertEqual(scope['env']['BEFORE'], '${{ github.event.before }}')
        self.assertEqual(versions['permissions'], {'contents': 'read', 'pull-requests': 'read', 'checks': 'read', 'actions': 'read'})

    def test_ci_passed_reports_success_when_no_suite_runs(self):
        # Merged pull requests and release pull requests skip every suite and still pass the required check.
        job = self.jobs['ci-passed']
        self.assertEqual(job['if'], 'always()')
        self.assertEqual([step['if'] for step in job['steps']],
                         ["needs.packaging-smoke.result != 'success' || contains(needs.*.result, 'failure') || contains(needs.*.result, 'cancelled')"])
        self.assertEqual(job['needs'][:3], ['workflow-lint', 'versions', 'packaging-smoke'])
        self.assertTrue(set(job['needs'][3:]) <= {'checks', 'checks-mac'} | {n for n in self.jobs if n.startswith(('test-', 'compile-'))})

    def test_incubator_compiles_are_parallel_required_pr_checks_only(self):
        self.assertEqual(set(self.scope.PR_APPS), {'rook', 'pion'})
        for app in self.scope.PR_APPS:
            name = 'compile-' + app
            job = self.jobs[name]
            self.assertEqual(job['timeout-minutes'], 75)
            self.assertEqual(job['needs'], ['versions'])
            self.assertEqual(suite_gate(job['if'], [app]), (True, "github.event_name == 'pull_request'"))
            self.assertFalse(suite_gate(job['if'], [other for other in self.scope.PR_APPS if other != app])[0])
            self.assertIn(name, self.jobs['ci-passed']['needs'])
            self.assertNotIn(name, self.jobs['tag']['needs'])
            self.assertNotIn('continue-on-error', job)
            self.assertNotIn('environment', job)
            self.assertNotIn('secrets.', json.dumps(job))
            steps = [
                {'uses': 'actions/checkout@v6', 'with': {'persist-credentials': False}},
                {'run': f'bash scripts/compile-incubator-app.sh {app.title()}'},
            ]
            if app == 'pion':
                # Its name and steps are what scripts/ci-scope.py reads of an earlier pass.
                self.assertEqual(job['name'], 'Compile Pion')
                steps[1]['name'] = self.scope.PION_STEPS[0]
                pins = job['steps'][2]
                self.assertIn('pins=' + self.scope.PION_PINS + '\n', pins['run'])
                steps += [pins, {'name': self.scope.PION_STEPS[1], 'if': "steps.pins.outputs.kept == 'true'", 'run': 'true'}]
            self.assertEqual(job['steps'], steps)
        compile_app = (ROOT / 'scripts/compile-incubator-app.sh').read_text()
        for flag in ['TUIST_COMPILE_ONLY=true', 'build_scheme "$app" build', '-configuration Debug', 'ARCHS=arm64',
                     'ONLY_ACTIVE_ARCH=YES', 'CODE_SIGNING_ALLOWED=NO',
                     'build_scheme "${app}AppTests" build-for-testing',
                     'swift build --build-tests --disable-sandbox --package-path "Incubator/$app"']:
            self.assertIn(flag, compile_app)

    def test_a_release_cannot_be_tagged_with_a_skipped_suite(self):
        # If the suites were ever wrong for a release, its skipped tests would block the tag, never pass it.
        base = WorkflowTests.base(self)
        for name in [name for name in self.jobs if name.startswith('test-')] + ['checks', 'checks-mac']:
            self.assertFalse(condition(self.jobs['tag']['if'], {**base, f'needs.{name}.result': 'skipped'}), name)

    def test_releases_manual_runs_and_unknown_pull_requests_test_every_suite(self):
        nowhere = Path('/nonexistent')
        for event in ['push', 'pull_request', 'workflow_dispatch']:
            for release in ['true', 'false']:
                suites, _ = self.scope.scope({'GITHUB_EVENT_NAME': event, 'RELEASE': release, 'BEFORE': 'f' * 40}, nowhere)
                expected = [*self.scope.EVERYTHING, *self.scope.PR_APPS] if event == 'pull_request' else self.scope.EVERYTHING
                self.assertEqual(suites, expected, (event, release))


def run(*args, cwd):
    return subprocess.run(args, cwd=cwd, check=True, text=True, capture_output=True).stdout.strip()


class ScopeHistoryTests(unittest.TestCase):
    """Pushes to main in a scratch repository, with GitHub's answers faked."""
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.git('init', '-q', '-b', 'main')
        for key, value in [('user.name', 'Scope test'), ('user.email', 'test@example.invalid')]:
            self.git('config', key, value)
        (self.root / 'scripts').mkdir()
        (self.root / 'scripts/ci-scope.py').write_text((ROOT / 'scripts/ci-scope.py').read_text())
        # Loading the script writes its bytecode beside it, unless the interpreter keeps a cache elsewhere
        # as macOS's python3 does; CI's does not, and a commit picking it up is a change to scripts/.
        (self.root / '.gitignore').write_text('__pycache__/\n')
        self.base = self.commit('Base', 'README')
        self.scope = ci_scope(self.root)
        self.assertEqual(self.git('status', '--porcelain'), '')
        self.answers = {}
        self.scope.gh = self.answer

    def answer(self, path):
        for key, value in self.answers.items():
            if key in path:
                if isinstance(value, Exception):
                    raise value
                return value
        raise subprocess.CalledProcessError(1, ['gh', 'api', path])

    def git(self, *args):
        return run('git', *args, cwd=self.root)

    def commit(self, message, path):
        (self.root / path).parent.mkdir(parents=True, exist_ok=True)
        (self.root / path).write_text(message)
        self.git('add', '-A')
        self.git('commit', '-q', '-m', message)
        return self.git('rev-parse', 'HEAD')

    def pull_request(self, branch='feature'):
        self.git('checkout', '-q', '-b', branch, self.base)
        head = self.commit('Feature', f'Mobile/{branch}.swift')
        self.git('checkout', '-q', 'main')
        return head

    def merge(self, head, squash=False):
        if squash:
            self.git('merge', '-q', '--squash', head)
            return self.commit('Squashed', 'Mobile/squashed.swift')
        self.git('merge', '-q', '--no-ff', '-m', 'Merge pull request #7', head)
        return self.git('rev-parse', 'HEAD')

    def green(self, sha, head, conclusion='success', slug='github-actions', status='completed', base='main'):
        self.answers = {
            f'commits/{sha}/pulls': [{'number': 7, 'merged_at': '2026-10-21T10:00:00Z', 'merge_commit_sha': sha,
                                      'base': {'ref': base}, 'head': {'sha': head}}],
            f'commits/{head}/check-runs': {'check_runs': [
                {'status': 'completed', 'conclusion': 'failure', 'started_at': '2026-10-21T08:00:00Z',
                 'app': {'slug': 'github-actions'}},
                {'status': status, 'conclusion': conclusion, 'started_at': '2026-10-21T09:00:00Z', 'app': {'slug': slug}}]},
        }

    def push(self, sha, before, release='false'):
        return self.scope.scope({'GITHUB_EVENT_NAME': 'push', 'GITHUB_SHA': sha, 'BEFORE': before,
                                 'GITHUB_REPOSITORY': 'pdparchitect/noodle', 'RELEASE': release}, self.root)[0]

    def test_push_that_merges_a_green_pull_request_runs_nothing_unless_it_releases(self):
        for squash in [False, True]:
            with self.subTest(squash=squash):
                # Main may have moved on since the pull request's run: the next release runs everything.
                before = self.commit(f'Elsewhere {squash}', f'Browser/{squash}.swift')
                head = self.pull_request(branch=f'feature-{squash}')
                sha = self.merge(head, squash)
                self.green(sha, head)
                self.assertEqual(self.push(sha, before), [])
                self.assertEqual(self.push(sha, before, release='true'), self.scope.EVERYTHING)

    def test_merge_github_never_linked_to_its_pull_request_still_runs_nothing(self):
        # As #142's merge: GitHub listed no pull request for the commit, and its CI passed on a re-run.
        before = self.commit('Elsewhere', 'Browser/elsewhere.swift')
        head = self.pull_request()
        sha = self.merge(head)
        merged = {'number': 7, 'merged_at': '2026-10-22T17:56:35Z', 'merge_commit_sha': sha,
                  'base': {'ref': 'main'}, 'head': {'sha': head}}
        other = {'number': 6, 'merged_at': '2026-10-22T10:30:27Z', 'merge_commit_sha': before,
                 'base': {'ref': 'main'}, 'head': {'sha': before}}
        runs = {'check_runs': [
            {'id': 119947378273, 'status': 'completed', 'conclusion': 'success', 'started_at': '2026-10-22T16:25:39Z',
             'completed_at': '2026-10-22T16:25:43Z', 'app': {'slug': 'github-actions'}},
            {'id': 119927641548, 'status': 'completed', 'conclusion': 'failure', 'started_at': '2026-10-22T15:49:13Z',
             'completed_at': '2026-10-22T15:49:16Z', 'app': {'slug': 'github-actions'}}]}
        for closed, expected in [([{'number': 8, 'merged_at': None, 'merge_commit_sha': 'a' * 40,
                                    'base': {'ref': 'main'}, 'head': {'sha': 'b' * 40}}, merged, other], True),
                                 ([other], False), (subprocess.CalledProcessError(1, ['gh']), False)]:
            with self.subTest(closed=closed):
                self.answers = {f'commits/{sha}/pulls': [], 'pulls?state=closed&base=main': closed,
                                f'commits/{head}/check-runs': runs}
                self.assertEqual(self.push(sha, before) == [], expected)

    def test_every_other_push_runs_every_suite(self):
        head = self.pull_request()
        sha = self.merge(head)
        for answers in [
            lambda: self.green(sha, head, conclusion='failure'),
            lambda: self.green(sha, head, conclusion=None, status='in_progress'),
            lambda: self.green(sha, head, slug='someone-else'),
            lambda: self.green(sha, head, base='release'),
            lambda: self.green('0' * 40, head),
            lambda: self.answers.clear(),
            lambda: self.answers.update({'pulls': OSError('gh is missing')}),
        ]:
            answers()
            self.assertEqual(self.push(sha, self.base), self.scope.EVERYTHING)
        self.green(sha, head)
        self.assertEqual(self.push(sha, self.base), [])
        # Unknown or rewritten history, or more than the pull request's own commit, runs everything.
        for before in ['0' * 40, 'f' * 40, '']:
            self.assertEqual(self.push(sha, before), self.scope.EVERYTHING, before)
        # Not the pull request's own commit alone, so it runs what it changes since then: here nothing.
        self.assertEqual(self.push(sha, head), ['checks'])
        direct = self.commit('Direct', 'Sources/direct.swift')
        self.green(direct, head)
        self.assertEqual(self.push(direct, self.base), self.scope.EVERYTHING)
    def pull_request_run(self, *paths, release='true', draft='false'):
        # GitHub tests a pull request as a merge of its branch into main.
        branch = f'pull-{len(self.git("branch").splitlines())}'
        self.git('checkout', '-q', '-b', branch, 'main')
        for path in paths:
            self.commit(f'Change {path}', path)
        self.git('checkout', '-q', '--detach', 'main')
        self.git('merge', '-q', '--no-ff', '-m', 'Test merge', branch)
        try:
            return self.scope.scope({'GITHUB_EVENT_NAME': 'pull_request', 'RELEASE': release, 'DRAFT': draft}, self.root)[0]
        finally:
            self.git('checkout', '-q', 'main')

    def test_release_pull_request_runs_nothing_and_its_release_run_everything(self):
        release = ['VERSION', 'CHANGELOG.md', 'Mobile/VERSION', 'Mobile/CHANGELOG.md', 'Computer/Images/VERSION']
        self.assertEqual(self.pull_request_run(*release), [])
        self.assertEqual(self.pull_request_run('Hub/VERSION', 'Hub/CHANGELOG.md', release='false'), [])
        # This fixture has no manifests, so none of these can be placed and each runs every suite.
        for other in ['.github/workflows/release.yml', 'scripts/release-versions.py', 'Mobile/VERSION.txt',
                      'Mobile/Sources/VERSION.swift', 'CHANGELOG.md.orig']:
            apps = list(self.scope.PR_APPS) if other == '.github/workflows/release.yml' else []
            self.assertEqual(self.pull_request_run(*release, other), self.scope.EVERYTHING + apps, other)
        self.assertEqual(self.pull_request_run('Mobile/Chat.swift', release='false'), self.scope.EVERYTHING)
        # Merged, it is a release, whose run tests everything before publishing even though the pull request passed.
        head = self.pull_request(branch='release')
        sha = self.merge(head)
        self.green(sha, head)
        self.assertEqual(self.push(sha, self.base, release='true'), self.scope.EVERYTHING)

class PathScopeTests(unittest.TestCase):
    """Which suites a change runs: scripts/ci-scope.py against the real manifests and workflow."""
    @classmethod
    def setUpClass(cls):
        cls.scope = ci_scope()
        cls.nodes = cls.scope.graph()
        cls.flow = workflow('release.yml')
        cls.jobs = cls.flow['jobs']
        cls.everything = cls.scope.EVERYTHING

    def suites(self, *paths):
        return self.scope.affected(list(paths), self.nodes)

    def test_suites_cover_the_packages_and_scripts_their_jobs_use(self):
        self.assertEqual(self.everything, ['checks', *self.scope.SUITES])
        for suite, (roots, _) in self.scope.SUITES.items():
            runs = '\n'.join(step.get('run', '') for step in self.jobs['test-' + suite]['steps'])
            for command in re.findall(r'swift (?:test|build)\b[^\n]*', runs):
                package = re.search(r'--package-path (\S+)', command)
                self.assertIn(package[1] if package else '', roots, f'{suite}: {command}')
            for script in re.findall(r'(?<![\w/])(?:scripts|Tests)/[\w./-]+\.(?:sh|py)', runs):
                self.assertIn(suite, self.suites(script), f'{suite}: {script}')
        self.assertIn('Mobile', self.scope.SUITES['mobile'][0])

    def test_linux_runs_the_hub_engine_and_server_for_changes_to_either(self):
        for path in ['Sources/HubCore/HubBots.swift', 'Sources/NoodleCore/Agent.swift',
                     'Sources/HubCompanions/HubComputers.swift', 'Shared/HubLink/Sources/HubWire/LinkProtocol.swift',
                     'Tests/HubCorePortableTests/HubHostedGroupsTests.swift', 'Server/Sources/ServerCore/ServerHub.swift',
                     'Server/Tests/ServerCoreTests/ComputerFileBrowsingTests.swift']:
            self.assertIn('server-linux', self.suites(path), path)
        commands = [step.get('run') for step in self.jobs['test-server-linux']['steps'] if 'if' not in step]
        self.assertIn('swift test --scratch-path .build/linux', commands)
        self.assertIn('swift test --package-path Server --scratch-path .build/linux-server --force-resolved-versions', commands)

    def test_ignored_files_are_the_ones_the_trigger_leaves_out(self):
        triggers = self.flow.get('on', self.flow.get('true'))
        for event in ['push', 'pull_request']:
            self.assertEqual(triggers[event]['paths'], ['**'] + ['!' + pattern for pattern in self.scope.IGNORED])

    def test_incubator_compiles_follow_direct_sources_and_package_dependencies(self):
        both = ['rook', 'pion']
        for path, expected in [
            ('Sources/Noodle/AnnotationPopover.swift', both),
            ('Sources/Noodle/NoodletAnnotation.swift', []),
            ('Computer/Sources/NoodleComputer/ComputerViews.swift', both),
            ('Applet/Sources/NoodleApplet/Runtime.swift', ['pion']),
            ('Applet/Sources/NoodleApplet/Play.swift', []),
            ('Browser/Sources/NoodleBrowser/BrowserViews.swift', ['pion']),
            ('Hub/Sources/HubKeeper/Main.swift', ['pion']),
            ('Incubator/Shared/Backdrop.metal', both),
            ('Incubator/Rook/Project.swift', ['rook']),
            ('Incubator/Pion/Sources/PionApp/WindowState.swift', ['pion']),
            ('Incubator/Rook/Tests/RookCoreTests/Example.swift', ['rook']),
            ('Incubator/Rook/Tests/RookAppTests/Example.swift', ['rook']),
            ('Incubator/Pion/Tests/PionAppTests/Example.swift', ['pion']),
            ('Incubator/Pion/Tests/PionCoreTests/Fixtures/APIContracts/example.json', ['pion']),
            ('Sources/NoodleCore/Bot.swift', both),
            ('Shared/HubLink/Sources/HubLink/Pairing.swift', both),
            ('Browser/Sources/BrowserEngine/Engine.swift', ['pion']),
            ('Mobile/Sources/NoodleMobile/Chat.swift', []),
            ('Incubator/Pion/docs/tools/example.py', []),
            ('Tests/NoodleAppTests/ScreenCaptureTests.swift', []),
            ('scripts/compile-incubator-app.sh', both),
        ]:
            with self.subTest(path=path):
                self.assertEqual(self.scope.pr_compiles([path], self.nodes), expected)

    def test_changes_run_every_suite_that_depends_on_them(self):
        # Noodle for Windows builds on the root package, as Noodle Server does.
        root = ['checks', 'noodle', 'noodle-macos27', 'hub', 'server', 'server-linux', 'server-windows', 'windows']
        applet = ['applet', 'applet-rendering']
        cases = [
            (['Incubator/Shared/Backdrop.swift', 'scripts/compile-incubator-app.sh'], ['checks']),
            (['Mobile/Sources/NoodleMobile/HubChats.swift'], ['checks', 'mobile']),
            (['Mobile/Project.swift', 'Mobile/Tests/NoodleMobileTests/HubChatsTests.swift'], ['checks', 'mobile']),
            (['Browser/Sources/NoodleBrowser/Tabs.swift'], ['checks', 'browser']),
            (['Hub/Sources/NoodleHub/HubApp.swift', 'Hub/Support/Info.plist'], ['checks', 'hub']),
            (['Applet/Sources/NoodleApplet/AppDelegate.swift'], ['checks', *applet]),
            # A Swift file named like a manifest is still Applet's source.
            (['Applet/Sources/AppletCore/Package.swift'], ['checks', *applet]),
            (['Computer/Sources/ComputerCore/Machine.swift'], ['checks', 'computer']),
            (['Computer/LocalMac/Sources/LocalMacCore/Account.swift'], ['checks', 'computer']),
            (['Computer/Images/desktop/Dockerfile'], ['checks', 'computer']),
            (['Push/Sources/PushCore/PushService.swift', 'Push/worker/src/index.ts'], ['checks', 'shared']),
            # The Embed Worker has its own workflow; no suite builds it.
            (['Embed/src/index.ts', 'Embed/package-lock.json'], ['checks']),
            (['Embed/src/index.ts', 'Browser/Sources/NoodleBrowser/Tabs.swift'], ['checks', 'browser']),
            (['Sources/NoodleCore/Bot.swift'], root),
            (['Tests/NoodleAppTests/ScreenCaptureTests.swift'], root),
            (['Tools/Maps/Sources/NoodleMapsTools/Maps.swift'], root),
            (['Enterprise/Sources/NoodleEnterprise/ManagedPolicy.swift', 'Enterprise/Profiles/Noodle.mobileconfig'], root),
            (['Package.swift', 'Package.resolved', 'VERSION'], root),
            # Mobile bundles the voice previews from the root's Support folder.
            (['Support/VoicePreviews/ava.m4a'], ['checks', 'noodle', 'noodle-macos27', 'hub', 'mobile', 'server', 'server-linux', 'server-windows', 'windows']),
            # The Bridge's ncomputer client opens files with it, so everything built on the Bridge follows.
            (['Shared/ExternalTools/Sources/NoodleExternalTools/Access.swift'],
             ['checks', 'noodle', 'shared', 'noodle-macos27', 'computer', 'bridge', 'browser', 'hub', 'server', 'server-linux', 'server-windows', 'windows']),
            (['Shared/HubLink/Sources/HubLink/Pairing.swift'], ['checks', 'noodle', 'shared', 'noodle-macos27', 'hub', 'mobile', 'terminal', 'terminal-linux', 'terminal-windows', 'server', 'server-linux', 'server-windows', 'windows']),
            (['Terminal/Sources/NoodleTerminal/App.swift', 'Terminal/Package.swift'], ['checks', 'terminal', 'terminal-linux', 'terminal-windows']),
            # Noodle for Windows, and what its release packs beside it.
            (['Windows/Sources/NoodleWindows/MainWindow.swift', 'Windows/generate-bindings.ps1'], ['checks', 'windows']),
            (['scripts/package-windows-release.ps1'], ['checks', 'windows']),
            (['scripts/windows-swift-build.py'], ['checks', 'windows']),
            (['scripts/build-speech-windows.ps1'], ['checks', 'windows']),
            (['scripts/build-winsparkle-windows.ps1'], ['checks', 'windows']),
            (['scripts/test-windows.ps1'], ['checks', 'windows']),
            (['Server/Sources/NoodleServer/Server.swift'], ['checks', 'server', 'server-linux', 'server-windows', 'windows']),
            # ncomputerd is a package of its own inside Server's folder: only the Linux suite builds it.
            (['Server/Computer/Sources/NComputerKit/QEMUWindows.swift'], ['checks', 'server-linux']),
            (['scripts/windows-common.ps1'], ['checks', 'terminal-windows', 'server-windows', 'windows']),
            # The Omarchy plugin is QML and JavaScript that no Swift package builds; its own suite tests it.
            (['Omarchy/noodle/Panel.qml', 'Omarchy/Tests/model.test.mjs', 'Omarchy/VERSION'], ['checks', 'omarchy']),
            (['scripts/package-omarchy-release.sh'], ['checks', 'omarchy']),
            (['Shared/Patch/Sources/NoodlePatch/Patch.swift'], ['checks', 'noodle', 'shared', 'noodle-macos27', 'hub', 'mobile', 'server', 'server-linux', 'server-windows', 'windows']),
            (['Computer/Bridge/Sources/ComputerBridge/Bridge.swift'],
             ['checks', 'noodle', 'noodle-macos27', 'computer', 'bridge', 'hub', 'server', 'server-linux', 'server-windows', 'windows']),
            (['Applet/Protocol/Sources/AppletBridge/Request.swift'],
             ['checks', 'noodle', 'noodle-macos27', *applet, 'hub', 'mobile', 'server', 'server-linux', 'server-windows', 'windows']),
            (['Browser/BrowserProtocol/Sources/BrowserBridge/Bridge.swift'],
             ['checks', 'noodle', 'noodle-macos27', 'browser', 'hub', 'server', 'server-linux', 'server-windows', 'windows']),
            (['Shared/SettingsUI/Sources/NoodleSettingsUI/Window.swift'],
             [suite for suite in self.everything if suite not in ['mobile', 'terminal', 'terminal-linux', 'terminal-windows', 'omarchy']]),
            # Every protocol is built on the live views; only the Omarchy plugin, no Swift, is apart.
            (['Shared/Surface/Sources/NoodleSurface/Surface.swift'], [suite for suite in self.everything if suite != 'omarchy']),
            (['scripts/mobile.sh'], ['checks', 'mobile']),
            (['scripts/build-mlx-metal.sh'], ['checks', 'noodle-macos27']),
            (['Mobile/Sources/NoodleMobile/Chat.swift', 'Browser/Sources/NoodleBrowser/Tabs.swift'],
             ['checks', 'browser', 'mobile']),
            # Documentation never widens a run; on its own it does not start one.
            (['Mobile/README.md', 'docs/releases.md', 'website/index.html', 'Scenarios/launch-week/script.json'], ['checks']),
            (['Mobile/CHANGELOG.md', 'Mobile/Sources/NoodleMobile/Chat.swift'], ['checks', 'mobile']),
        ]
        for paths, expected in cases:
            with self.subTest(paths=paths):
                self.assertEqual(self.suites(*paths), expected)

    def test_ci_release_automation_and_unknown_files_run_every_suite(self):
        for path in ['.github/workflows/release.yml', '.github/workflows/computer-images.yml',
                     'Tests/ReleaseAutomation/test_workflows.py', 'scripts/ci-scope.py', 'scripts/release-versions.py',
                     'scripts/with-release-stamp.py', 'scripts/package-xcode-release.sh', '.gitattributes', 'Makefile', 'Shared/unplaced.txt']:
            with self.subTest(path=path):
                self.assertEqual(self.suites(path), self.everything)
                self.assertEqual(self.suites('Mobile/Sources/NoodleMobile/Chat.swift', path), self.everything)


class PathScopeHistoryTests(ScopeHistoryTests):
    """The same scratch history, now with packages, so pull requests and other pushes run what they change."""
    def setUp(self):
        super().setUp()
        for manifest, kind in [('Package.swift', 'Package'), ('Browser/Package.swift', 'Package'),
                               ('Mobile/Project.swift', 'Project')]:
            (self.root / manifest).parent.mkdir(parents=True, exist_ok=True)
            (self.root / manifest).write_text(f'import {kind}Description\n')
        # The Hub builds on the root package.
        (self.root / 'Hub').mkdir()
        (self.root / 'Hub/Package.swift').write_text('import PackageDescription\n.package(path: "..")\n')
        # Noodle Server names the root package it builds on.
        (self.root / 'Server').mkdir()
        (self.root / 'Server/Package.swift').write_text('import PackageDescription\n.package(name: "Noodle", path: ".."),\n')
        self.base = self.commit('Manifests', 'Mobile/Sources/.keep')

    # The inherited tests that expect every suite need a history this cannot place.
    test_every_other_push_runs_every_suite = None
    test_release_pull_request_runs_nothing_and_its_release_run_everything = None

    def test_incubator_compiles_only_on_affected_pull_requests(self):
        project = self.root / 'Incubator/Pion/Project.swift'
        project.parent.mkdir(parents=True)
        project.write_text('import ProjectDescription\n"../../Browser/Sources/Tabs.swift"\n')
        self.commit('Pion project', 'Incubator/Pion/Sources/.keep')
        path = 'Browser/Sources/Tabs.swift'
        self.assertEqual(self.pull_request_run(path, release='false'), ['checks', 'browser', 'pion'])
        self.assertEqual(self.pull_request_run(path, release='true'), [*self.scope.EVERYTHING, 'pion'])
        # A draft compiles neither app. Marked as ready it runs again, which the workflow listens for.
        self.assertEqual(self.pull_request_run(path, release='false', draft='true'), ['checks', 'browser'])
        flow = workflow('release.yml')
        self.assertEqual(flow.get('on', flow.get('true'))['pull_request']['types'], ['opened', 'synchronize', 'reopened', 'ready_for_review'])
        choose = next(step for step in flow['jobs']['versions']['steps'] if step.get('id') == 'scope')
        self.assertEqual(choose['env']['DRAFT'], '${{ github.event.pull_request.draft }}')
        # Main requires "CI passed", which a draft's run must not give to the commit.
        self.assertEqual(flow['jobs']['ci-passed']['name'], "CI passed${{ github.event.pull_request.draft && ' (draft)' || '' }}")
        before = self.git('rev-parse', 'HEAD')
        self.assertEqual(self.push(self.commit('Tabs', path), before), ['checks', 'browser'])

    def pion_update(self, *paths, branch='update', remove=None):
        """A pull request that changes Pion and then `paths`, as its merge commit, and the hash of Pion's files in that."""
        if not (self.root / self.scope.PION_PINS).exists():
            project = self.root / 'Incubator/Pion/Project.swift'
            project.parent.mkdir(parents=True)
            project.write_text('import ProjectDescription\n"../../Browser/Sources/Tabs.swift"\n.local(path: "../..")\n')
            self.commit('Pins', self.scope.PION_PINS)
            for path in ('Browser/Sources/Tabs.swift', 'Browser/Sources/Other.swift', 'Sources/Core.swift', 'Mobile/Sources/Chat.swift'):
                self.commit('Before', path)
        self.git('checkout', '-q', '-B', branch, 'main')
        self.commit('Pion changes', 'Incubator/Pion/Sources/App.swift')
        for path in paths:
            self.commit('Changed', path)
        if remove:
            self.git('rm', '-q', remove)
            self.git('commit', '-q', '-m', 'Removed')
        head = self.git('rev-parse', 'HEAD')
        self.git('checkout', '-q', '--detach', 'main')
        self.git('merge', '-q', '--no-ff', '-m', 'Test merge', head)
        return self.hashes()['pion']

    def hashes(self):
        return self.scope.sources(self.scope.graph(self.root), self.root)

    def test_pions_hash_changes_with_anything_it_may_build(self):
        first = self.pion_update()
        self.assertRegex(first, '^[0-9a-f]{16}$')
        self.assertEqual(self.pion_update(), first, 'Another merge of the same files')
        for unrelated in ('Mobile/Sources/Chat.swift', 'Browser/Sources/Other.swift', 'Mobile/CHANGELOG.md', 'README.md',
                          'Tests/ReleaseAutomation/test_quic_packaging.py'):
            self.assertEqual(self.pion_update(unrelated), first, unrelated)
        seen = {first}
        for related in ('Sources/Core.swift', 'Browser/Sources/Tabs.swift', 'Incubator/Pion/Sources/Other.swift', self.scope.PION_PINS,
                        'Package.swift', 'scripts/compile-incubator-app.sh', 'scripts/ci-scope.py', 'scripts/unknown.sh',
                        '.github/workflows/release.yml', 'Somewhere/new.txt'):
            if related == 'Package.swift':
                key = self.pion_update('Support/Package.resolved')
            elif related == 'scripts/ci-scope.py':
                key = self.pion_update('scripts/other.py')
            else:
                key = self.pion_update(related)
            self.assertNotIn(key, seen, related)
            seen.add(key)
        self.assertNotIn(self.pion_update(remove='Sources/Core.swift'), seen, 'A file taken away')

    def test_a_suites_hash_changes_with_exactly_the_files_that_run_it(self):
        # One rule decides both, so no suite is left out after a change that would have run it.
        for path in ('Browser/Sources/Tabs.swift', 'Mobile/Sources/Chat.swift', 'Sources/Core.swift', 'Mobile/VERSION', 'README.md',
                     'scripts/mobile.sh', 'scripts/ci-scope.py', '.github/workflows/release.yml', 'Somewhere/new.txt'):
            before = self.hashes()
            self.commit(f'Changed {path}', path)
            after = self.hashes()
            runs = self.scope.affected([path], self.scope.graph(self.root))
            self.assertEqual({suite for suite in self.scope.SUITES if before[suite] != after[suite]}, set(runs) - {'checks'}, path)
        # The workflows' own Python tests run in the checks, which are never left out.
        before = self.hashes()
        self.commit('Changed', 'Tests/ReleaseAutomation/test_new.py')
        self.assertEqual(self.hashes(), before)
        self.assertNotIn('checks', before)

    def reuse(self, run={}, kept={}, suites=('checks', 'hub', 'windows', 'pion', 'rook'), environment={}, answers={}, later=None, **jobs):
        """What is left out when run 5 kept `kept` and had `jobs`, each passed but for what is given, and then run 7 `later`."""
        now = datetime.datetime.now(datetime.timezone.utc)
        self.now = lambda hours: (now - datetime.timedelta(hours=hours)).strftime('%Y-%m-%dT%H:%M:%SZ')
        hashes = {'hub': 'h1', 'windows': 'w1', 'pion': 'p1', 'mobile': 'm1'}
        names = {'hub': 'test-hub', 'pion': 'Compile Pion', 'debug': 'test-windows (debug, windows-2025)',
                 'release': 'test-windows (release, windows-2025)', 'rook': 'Compile Rook'}
        finished = [{'name': name, 'status': 'completed', 'conclusion': 'success', 'html_url': f'https://example.com/{job}',
                     'completed_at': self.now(2), 'steps': [{'name': step, 'conclusion': 'success'} for step in self.scope.PION_STEPS],
                     **jobs.get(job, {})} for job, name in names.items()]
        self.scope.kept_sources = lambda repository, run: {**hashes, **kept}
        self.scope.windows_matrix = lambda environment: {'include': [
            {'configuration': name, 'runner': 'windows-2025'} for name in ('debug', 'release')]}
        run = {'id': 5, 'event': 'pull_request', 'head_branch': 'update', 'conclusion': 'cancelled',
               'head_repository': {'full_name': 'example/noodle'}, **run}
        self.answers = {
            'workflows/release.yml/runs?': {'workflow_runs': [{**run, 'id': 7}, run] if later else [run]},
            'actions/runs/7/jobs': {'jobs': later}, 'actions/runs/5/jobs': {'jobs': finished}, **answers}
        environment = {'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_REPOSITORY': 'example/noodle', 'GITHUB_HEAD_REF': 'update',
                       'GITHUB_RUN_ATTEMPT': '1', 'GITHUB_RUN_ID': '9', **environment}
        return self.scope.passed(list(suites), hashes, environment, now)

    def test_a_pull_request_reuses_only_proven_passes_of_the_same_files(self):
        # A run stopped by the next push still proves what had passed in it. Rook and the checks always run.
        everything = {'hub': 'https://example.com/hub', 'windows': 'https://example.com/debug', 'pion': 'https://example.com/pion'}
        self.assertEqual(self.reuse(), everything)
        self.assertEqual(self.reuse(suites=['checks', 'hub']), {'hub': everything['hub']}, 'Only what this run would test')
        self.assertEqual(self.reuse(suites=['checks', 'mobile']), {}, 'No such job there')

        def without(*suites):
            return {suite: page for suite, page in everything.items() if suite not in suites}

        self.assertEqual(self.reuse(kept={'hub': 'h0'}), without('hub'), 'Other files')
        for conclusion in ('failure', 'cancelled', 'skipped', None):
            for job, suite in [('hub', 'hub'), ('release', 'windows'), ('pion', 'pion')]:
                self.assertEqual(self.reuse(**{job: {'conclusion': conclusion}}), without(suite), (job, conclusion))
        self.assertEqual(self.reuse(hub={'status': 'in_progress'}), without('hub'))
        self.assertEqual(self.reuse(release={'name': 'test-windows (release, windows-11-arm)'}), without('windows'), 'Another processor')
        for hours, when in [(25, 'Too long ago'), (-1, 'Not yet')]:
            self.reuse()
            self.assertEqual(self.reuse(hub={'completed_at': self.now(hours)}), without('hub'), when)
        for step in self.scope.PION_STEPS:
            steps = [{'name': name, 'conclusion': 'skipped' if name == step else 'success'} for name in self.scope.PION_STEPS]
            self.assertEqual(self.reuse(pion={'steps': steps}), without('pion'), step)
        for run in [{'head_repository': {'full_name': 'someone/noodle'}}, {'head_repository': None}, {'head_branch': 'other'},
                    {'event': 'push'}]:
            self.assertEqual(self.reuse(run), {}, run)
        for environment in [{'GITHUB_RUN_ID': '5'}, {'GITHUB_RUN_ATTEMPT': '2'}, {'GITHUB_EVENT_NAME': 'push'}, {'GITHUB_HEAD_REF': ''},
                            {'GITHUB_REPOSITORY': ''}]:
            self.assertEqual(self.reuse(environment=environment), {}, environment)
        for answer in [subprocess.CalledProcessError(1, ['gh']), OSError(), {}, {'jobs': None}, {'jobs': [{}]}]:
            for question in ('actions/runs/5/jobs', 'workflows/release.yml/runs?'):
                self.assertEqual(self.reuse(answers={question: answer}), {}, answer)

    def test_only_the_last_time_a_suite_ran_on_these_files_counts(self):
        hub = {'name': 'test-hub', 'status': 'completed', 'completed_at': None, 'steps': []}
        for conclusion, pages in [('failure', {}), ('skipped', {'hub': 'https://example.com/hub'}), ('cancelled', {'hub': 'https://example.com/hub'})]:
            self.assertEqual(self.reuse(suites=['hub'], later=[{**hub, 'conclusion': conclusion}]), pages, conclusion)

    def test_a_run_keeps_its_hashes_and_says_what_it_left_out(self):
        page = 'https://example.com/hub'
        github = {'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_OUTPUT': str(self.root / 'output'), 'GITHUB_STEP_SUMMARY': str(self.root / 'summary')}
        with patch.multiple(self.scope, ROOT=self.root, scope=lambda environment: (['checks', 'hub', 'mobile'], 'a reason'),
                            resolves=lambda *revision: True, windows_matrix=lambda environment: {}, graph=lambda: {}, sources=lambda nodes: {'hub': 'h1'},
                            passed=lambda suites, hashes, environment: {'hub': page}),                 patch.dict(os.environ, github), contextlib.redirect_stdout(io.StringIO()) as log:
            self.scope.main()
        self.assertIn('suites=["checks", "mobile"]', (self.root / 'output').read_text())
        self.assertIn(f'- hub: [the job that passed]({page})', (self.root / 'summary').read_text())
        self.assertIn('::notice title=Not tested again::hub: ', log.getvalue())
        self.assertEqual(json.loads((self.root / 'suite-sources.json').read_text()), {'hub': 'h1'})

        def download(command, **options):
            self.assertEqual(command[:4], ['gh', 'run', 'download', '5'])
            self.assertEqual(command[command.index('--name') + 1], self.scope.SOURCES)
            (Path(command[command.index('--dir') + 1]) / 'suite-sources.json').write_text(self.kept)
        with patch.object(self.scope.subprocess, 'run', download):
            for self.kept, hashes in [('{"hub": "h1"}', {'hub': 'h1'}), ('[]', {}), ('no JSON', {})]:
                self.assertEqual(self.scope.kept_sources('example/noodle', 5), hashes)
        for error in (subprocess.CalledProcessError(1, ['gh']), subprocess.TimeoutExpired(['gh'], 60), OSError()):
            with patch.object(self.scope.subprocess, 'run', side_effect=error):
                self.assertEqual(self.scope.kept_sources('example/noodle', 5), {})
        # The workflow puts that file where the next update of the pull request looks for it.
        upload = next(step for step in workflow('release.yml')['jobs']['versions']['steps'] if 'upload-artifact' in step.get('uses', ''))
        self.assertEqual(upload['if'], "github.event_name == 'pull_request'")
        self.assertEqual((upload['with']['name'], upload['with']['path']), (self.scope.SOURCES, f'{self.scope.SOURCES}.json'))

    def test_pull_request_runs_what_its_merge_changes(self):
        self.assertEqual(self.pull_request_run('Browser/Sources/Tabs.swift', release='false'), ['checks', 'browser'])
        self.assertEqual(self.pull_request_run('Mobile/Sources/Chat.swift', 'Browser/Sources/Tabs.swift', release='false'),
                         ['checks', 'browser', 'mobile'])
        self.assertEqual(self.pull_request_run('Sources/Core.swift', release='false'),
                         ['checks', 'noodle', 'noodle-macos27', 'hub', 'server', 'server-linux', 'server-windows', 'windows'])
        self.assertEqual(self.pull_request_run('Browser/Sources/Tabs.swift', release='true'), self.scope.EVERYTHING)
        # Release pull requests run nothing; a version change alongside code runs that code's suites.
        self.assertEqual(self.pull_request_run('VERSION', 'Mobile/VERSION', 'Mobile/CHANGELOG.md'), [])
        self.assertEqual(self.pull_request_run('Mobile/VERSION', 'Mobile/Sources/Chat.swift', release='false'),
                         ['checks', 'mobile'])
        # Main moved since the branch: only the pull request's own changes count.
        head = self.pull_request(branch='behind')
        self.commit('Elsewhere', 'Browser/Sources/Other.swift')
        self.git('checkout', '-q', '--detach', 'main')
        self.git('merge', '-q', '--no-ff', '-m', 'Test merge', head)
        self.assertEqual(self.scope.scope({'GITHUB_EVENT_NAME': 'pull_request', 'RELEASE': 'false'}, self.root)[0],
                         ['checks', 'mobile'])
        self.git('checkout', '-q', head)
        self.assertEqual(self.scope.scope({'GITHUB_EVENT_NAME': 'pull_request', 'RELEASE': 'false'}, self.root)[0],
                         [*self.scope.EVERYTHING, *self.scope.PR_APPS])
        self.git('checkout', '-q', 'main')

    def test_other_pushes_run_what_they_change(self):
        head = self.pull_request()
        sha = self.merge(head)
        self.green(sha, head, conclusion='failure')
        self.assertEqual(self.push(sha, self.base), ['checks', 'mobile'])
        self.assertEqual(self.push(sha, self.base, release='true'), self.scope.EVERYTHING)
        direct = self.commit('Direct', 'Browser/Sources/Tabs.swift')
        self.assertEqual(self.push(direct, sha), ['checks', 'browser'])
        # Without the previous commit (a new or rewritten branch) nothing is known to have passed.
        for unknown in ['0' * 40, 'f' * 40, '']:
            self.assertEqual(self.push(direct, unknown), self.scope.EVERYTHING)

    def test_moved_files_count_where_they_left(self):
        before = self.commit('shared code\n' * 20, 'Browser/Sources/Shared.swift')
        self.git('mv', 'Browser/Sources/Shared.swift', 'Mobile/Sources/Shared.swift')
        self.git('commit', '-q', '-m', 'Move')
        self.assertEqual(self.push(self.git('rev-parse', 'HEAD'), before), ['checks', 'browser', 'mobile'])

class TestSpeedTests(unittest.TestCase):
    """What keeps the slowest suites short without testing less."""
    @classmethod
    def setUpClass(cls):
        cls.jobs = workflow('release.yml')['jobs']

    def runs(self, job):
        return '\n'.join(step.get('run', '') for step in self.jobs[job]['steps'])

    def test_hub_core_tests_run_once_with_the_root_package(self):
        # test-hub used to rebuild the whole root package for HubCoreTests, which test-noodle runs anyway.
        self.assertIn('name: "HubCoreTests"', (ROOT / 'Package.swift').read_text())
        tests = next(step for step in self.jobs['test-noodle']['steps'] if step.get('id') == 'tests')
        self.assertEqual(tests['run'], 'swift test --disable-sandbox --enable-code-coverage')
        self.assertNotIn('swift test', self.runs('test-hub'))
        self.assertIn('swift build --disable-sandbox --package-path Hub --scratch-path .build/hub', self.runs('test-hub'))
        # Whatever can change HubCore's tests also runs test-noodle, and a Hub release requires it.
        scope = ci_scope()
        for path in ['Sources/HubCore/HubBots.swift', 'Tests/HubCoreTests/HubBotsTests.swift']:
            self.assertIn('noodle', scope.affected([path]), path)

    def test_windows_checks_both_configurations_with_separate_builds(self):
        job = self.jobs['test-windows']
        self.assertEqual(job['strategy']['matrix'], '${{ fromJSON(needs.versions.outputs.windows_matrix) }}')
        self.assertEqual(job['runs-on'], '${{ matrix.runner }}')
        scope = ci_scope()
        scope.resolves = lambda *args: True
        base = scope.windows_matrix({'GITHUB_EVENT_NAME': 'push'})['include']
        self.assertEqual(base, [{'configuration': config, 'runner': 'windows-2025'} for config in ('debug', 'release')])
        for helper in ['scripts/windows-swift-build.py', 'scripts/with-release-stamp.py']:
            self.assertIn(helper, scope.SUITES['windows'][1])
        for path in ['Windows/Speech/CMakeLists.txt', *scope.SUITES['windows'][1], 'Server/Package.swift']:
            scope.changed = lambda *args, **kwargs: [path]
            jobs = scope.windows_matrix({'GITHUB_EVENT_NAME': 'pull_request'})['include']
            arm = [{'configuration': 'release', 'runner': 'windows-11-arm'}]
            self.assertEqual(jobs, base if path == 'Server/Package.swift' else base + arm, path)
        self.assertFalse(job['strategy']['fail-fast'])
        for config, script in [('debug', 'test-windows'), ('release', 'package-windows-release')]:
            active = [step.get('run', '') for step in job['steps']
                      if 'if' not in step or condition(step['if'], {'matrix.configuration': config})]
            self.assertEqual([run for run in active if run in (
                './scripts/test-windows.ps1', './scripts/package-windows-release.ps1')],
                [f'./scripts/{script}.ps1'])
            self.assertEqual(active.count('python Tests/ReleaseAutomation/test_windows_build_timeout.py -v'),
                             1 if config == 'debug' else 0)
            if config == 'debug':
                self.assertIn('NoodleBrand/Faces/', ' '.join(active))
        self.assertNotIn('actions/cache', json.dumps(job))

    def test_build_caches_restore_everywhere_but_only_main_saves_them(self):
        for job, built in [('test-noodle', 'tests'), ('test-hub', 'build')]:
            steps = self.jobs[job]['steps']
            restore = next(i for i, step in enumerate(steps) if step.get('uses') == 'actions/cache/restore@v5')
            save = next(i for i, step in enumerate(steps) if step.get('uses') == 'actions/cache/save@v5')
            build = next(i for i, step in enumerate(steps) if step.get('id') == built)
            self.assertLess(restore, build)
            self.assertLess(build, save)
            self.assertNotIn('if', steps[restore])
            self.assertEqual(steps[restore]['id'], 'build-cache')
            key = steps[restore]['with']['key']
            # A new toolchain or dependency set never reuses another's build products as an exact hit.
            self.assertIn('${{ steps.toolchain.outputs.id }}', key)
            self.assertIn("hashFiles('Package.resolved', 'Package.swift'", key)
            self.assertTrue(key.startswith(steps[restore]['with']['restore-keys']))
            self.assertEqual(steps[save]['with']['path'], steps[restore]['with']['path'])
            self.assertEqual(steps[save]['with']['key'], '${{ steps.build-cache.outputs.cache-primary-key }}')
            for event, ref, hit, outcome, saves in [
                ('push', 'refs/heads/main', 'false', 'success', True),
                ('workflow_dispatch', 'refs/heads/main', '', 'success', True),
                ('push', 'refs/heads/main', 'true', 'success', False),
                ('push', 'refs/heads/main', 'false', 'failure', False),
                ('pull_request', 'refs/pull/7/merge', 'false', 'success', False),
                ('workflow_dispatch', 'refs/heads/feature', 'false', 'success', False),
            ]:
                values = {'github.event_name': event, 'github.ref': ref,
                          'steps.build-cache.outputs.cache-hit': hit, f'steps.{built}.outcome': outcome}
                self.assertEqual(condition(steps[save]['if'], values), saves, (job, event, ref, hit, outcome))
        # The fixture app is signed afresh each run; the linked test bundle and coverage are rebuilt anyway.
        cached = next(step for step in self.jobs['test-noodle']['steps'] if step.get('id') == 'build-cache')['with']['path']
        for excluded in ['!.build/Sandbox CLI Tests.app', '!.build/**/*.xctest', '!.build/coverage']:
            self.assertIn(excluded, cached.splitlines())


class QuickTestWorkflowTests(unittest.TestCase):
    """quick-test.yml runs one package's matching tests on a branch, set up as CI's own job for that package."""
    DEFAULTS = {'runner': '', 'xcode': '', 'metal': 'false', 'lfs': 'false', 'sandbox': 'false', 'coverage': 'false',
                'scratch': '', 'fixture': 'false', 'seed': '', 'privileged': 'false', 'apt': ''}

    @classmethod
    def setUpClass(cls):
        cls.flow = workflow('quick-test.yml')
        cls.jobs = cls.flow['jobs']
        cls.release = workflow('release.yml')['jobs']
        cls.script = next(step for step in cls.jobs['plan']['steps'] if step.get('id') == 'plan')['run']
        cls.table = {}
        for platform, package, settings in re.findall(r'^\s*(macos|linux|windows):([^)\s*]+)\)\s+use\b(.*?);;', cls.script, re.MULTILINE):
            cls.table[(platform, package)] = {**cls.DEFAULTS, **dict(word.split('=', 1) for word in settings.split())}

    def plan(self, package, filter='FooTests', platform='macos'):
        with tempfile.TemporaryDirectory() as directory:
            script, output = Path(directory) / 'plan.sh', Path(directory) / 'output'
            script.write_text(self.script)
            output.touch()
            result = subprocess.run(['bash', '--noprofile', '--norc', '-eo', 'pipefail', str(script)], capture_output=True, text=True,
                                    env={'PATH': os.environ['PATH'], 'GITHUB_OUTPUT': str(output),
                                         'PACKAGE': package, 'FILTER': filter, 'PLATFORM': platform})
            if result.returncode:
                return None
            outputs, lines = {}, iter(output.read_text().splitlines())
            for line in lines:
                if '<<' in line:
                    name, delimiter = line.split('<<', 1)
                    outputs[name] = list(itertools.takewhile(lambda value: value != delimiter, lines))
                else:
                    name, value = line.split('=', 1)
                    outputs[name] = value
            return outputs

    def ci_setups(self):
        # How CI tests each package, in the plan table's terms: the macOS and Linux jobs that run swift test
        # (but not the macOS 27 harness job, which retests packages test-noodle and test-shared already
        # cover), Push's Linux job, the incubator apps' release test jobs, and the packages the Windows
        # scripts test.
        setups = {}
        jobs = [(name, job) for name, job in self.release.items() if name.startswith('test-') and name != 'test-noodle-macos27']
        jobs += [('push.yml test-linux', workflow('push.yml')['jobs']['test-linux'])]
        jobs += [(f'{product}-release.yml test', workflow(product + '-release.yml')['jobs']['test']) for product in ['pion', 'rook']]
        for name, job in jobs:
            runs = '\n'.join(step.get('run', '') for step in job['steps'])
            checkout = next(step for step in job['steps'] if step.get('uses', '').startswith('actions/checkout@'))
            container = job.get('container')
            # Not test-noodle's later look-up of where its coverage went.
            for command in [c for c in re.findall(r'swift test\b[^\n]*', runs) if '--show-codecov-path' not in c]:
                package = re.search(r'--package-path (\S+)', command)
                scratch = re.search(r'--scratch-path (\S+)', command)
                setup = {'runner': job['runs-on'], 'lfs': str(checkout.get('with', {}).get('lfs', False)).lower(),
                         'sandbox': str('--disable-sandbox' in command).lower(),
                         'coverage': str('--enable-code-coverage' in command).lower(),
                         'scratch': scratch[1] if scratch else ''}
                if container:
                    options = '' if isinstance(container, str) else container.get('options', '')
                    installed = re.findall(r'apt-get install -y --no-install-recommends ([^&\n]+)', runs)
                    setup['privileged'] = str('--privileged' in options).lower()
                    setup['apt'] = ','.join(p for p in (installed[0].split() if installed else []) if p not in ['curl', 'ca-certificates', 'cmake', 'build-essential', 'perl', 'git'])
                else:
                    developer = re.fullmatch(r'/Applications/Xcode_(.+)\.app/Contents/Developer', job.get('env', {}).get('DEVELOPER_DIR', ''))
                    setup['xcode'] = developer[1] if developer else ''
                    setup['metal'] = str('xcodebuild -downloadComponent MetalToolchain' in runs).lower()
                    setup['fixture'] = str('build-sandbox-cli-fixture.sh' in runs).lower()
                setups[('linux' if container else 'macos', package[1] if package else '.')] = (name, setup)
        debug = next(job for job in ci_scope().windows_matrix({})['include'] if job['configuration'] == 'debug')
        setups[('windows', 'Windows')] = ('test-windows.ps1', {'runner': debug['runner'],
                                                              'scratch': 'Windows/.build'})
        runner = self.release['test-server-windows']['runs-on']
        for script in sorted((ROOT / 'scripts').glob('test-*-windows.ps1')):
            for package, scratch in re.findall(r"Path = '([^']+)'; Scratch = '([^']+)'", script.read_text()):
                setups[('windows', package)] = (script.name, {'runner': runner, 'scratch': '.build/' + scratch})
        return setups

    def test_every_package_is_set_up_as_ci_tests_it(self):
        setups = self.ci_setups()
        self.assertIn(('macos', 'Computer'), setups)
        self.assertIn(('linux', 'Server'), setups)
        self.assertIn(('windows', 'Terminal'), setups)
        self.assertIn(('macos', 'Incubator/Pion'), setups)
        self.assertEqual(sorted(self.table), sorted(setups))
        for key, (source, setup) in setups.items():
            with self.subTest(key=key, source=source):
                self.assertEqual({name: self.table[key][name] for name in setup}, setup)
        # The Linux job runs in the image those jobs and Noodle Push build with.
        image = self.jobs['linux']['container']['image']
        self.assertRegex(image, r'^swift:[\w.-]+@sha256:[0-9a-f]{64}$')
        for name in ['test-terminal-linux', 'test-server-linux']:
            container = self.release[name]['container']
            self.assertEqual(container if isinstance(container, str) else container['image'], image, name)

    def test_windows_app_generates_bindings_before_building(self):
        steps = self.jobs['windows']['steps']
        assets = next(i for i, step in enumerate(steps) if 'git lfs pull' in step.get('run', ''))
        bindings = next(i for i, step in enumerate(steps) if 'generate-bindings.ps1' in step.get('run', ''))
        tests = next(i for i, step in enumerate(steps) if step.get('id') == 'tests')
        self.assertLess(assets, bindings)
        self.assertLess(bindings, tests)
        for path in ['AppIcon.appiconset/*', 'NoodleBrand/Faces/*']:
            self.assertIn(path, steps[assets]['run'])
        self.assertIn('-Architecture (Get-SwiftTargetArchitecture)', steps[bindings]['run'])
        for package, expected in [('./Windows/', True), ('Shared/WindowsPOSIX', False), ('Server', False)]:
            plan = self.plan(package, platform='windows')
            for index in [assets, bindings]:
                self.assertEqual(condition(steps[index]['if'], {'needs.plan.outputs.dir': plan['dir']}), expected)

    def test_runs_only_by_hand_with_a_filter_and_reads_only(self):
        triggers = self.flow.get('on', self.flow.get('true'))
        self.assertEqual(list(triggers), ['workflow_dispatch'])
        inputs = triggers['workflow_dispatch']['inputs']
        self.assertIs(inputs['filter']['required'], True)
        self.assertEqual(inputs['platform']['options'], ['macos', 'linux', 'windows'])
        self.assertEqual(self.flow['permissions'], {'contents': 'read'})
        self.assertIs(self.flow['concurrency']['cancel-in-progress'], True)
        for name, job in self.jobs.items():
            self.assertNotIn('permissions', job, name)
            self.assertIn('timeout-minutes', job, name)
            for step in job['steps']:
                if 'uses' in step:
                    self.assertRegex(step['uses'], r'^[\w.-]+/[\w./-]+@[0-9a-f]{40}$', name)
                if step.get('uses', '').startswith('actions/checkout@'):
                    self.assertIs(step['with']['persist-credentials'], False, name)
                # Inputs reach scripts through the environment, never spliced into them.
                self.assertNotIn('${{', step.get('run', ''), name)

    def test_plan_rejects_bad_inputs_and_falls_back_for_untested_packages(self):
        for package in ['../Computer', '/etc', 'Computer/../..', 'Shared/Hub Link', 'Computer;ls']:
            self.assertIsNone(self.plan(package), package)
        for filter in ['', '  ']:
            self.assertIsNone(self.plan('Computer', filter=filter), repr(filter))
        self.assertIsNone(self.plan('Computer', platform='freebsd'))
        computer = self.plan('./Computer/')
        self.assertEqual((computer['dir'], computer['slug'], computer['manifest'], computer['resolved']),
                         ('Computer', 'Computer', 'Computer/Package.swift', 'Computer/Package.resolved'))
        self.assertEqual((computer['runner'], computer['xcode'], computer['cache-path']), ('xcode-27', '27.2', ['.build/computer']))
        self.assertEqual(self.plan('Computer/Bridge')['cache-path'], ['Computer/Bridge/.build'])
        self.assertEqual(self.plan('Server', platform='linux')['privileged'], 'true')
        self.assertEqual(self.plan('Terminal', platform='linux')['privileged'], 'false')
        untested = self.plan('Shared/TrustedFiles')
        self.assertEqual((untested['slug'], untested['runner'], untested['scratch']), ('Shared-TrustedFiles', 'macos-26', '.build/quick-Shared-TrustedFiles'))
        self.assertEqual(self.plan('Incubator/Pion', platform='windows')['scratch'], '.build/windows-Incubator-Pion')
        # Pion is tested as its release's test job does, not on the fallback that times out type-checking PionCore.
        pion = self.plan('Incubator/Pion')
        self.assertEqual((pion['runner'], pion['xcode'], pion['scratch']), ('xcode-27', '27.2', '.build/pion'))
        # The root package keeps test-noodle's cache paths exactly, so main's cache of it restores.
        for package in ['', '.']:
            root = self.plan(package)
            self.assertEqual((root['dir'], root['manifest'], root['fixture'], root['seed']), ('.', 'Package.swift', 'true', 'noodle-build'))
            restore = next(step for step in self.release['test-noodle']['steps'] if step.get('id') == 'build-cache')
            self.assertEqual(root['cache-path'], restore['with']['path'].splitlines())
            self.assertTrue(restore['with']['key'].startswith(root['seed'] + '-${{ runner.os }}-${{ steps.toolchain.outputs.id }}-'))

    def test_builds_are_cached_by_package_and_root_builds_are_left_to_main(self):
        for name in ['macos', 'linux', 'windows']:
            steps = self.jobs[name]['steps']
            restore = next(i for i, step in enumerate(steps) if step.get('uses', '').startswith('actions/cache/restore@'))
            save = next(i for i, step in enumerate(steps) if step.get('uses', '').startswith('actions/cache/save@'))
            tests = next(i for i, step in enumerate(steps) if step.get('id') == 'tests')
            self.assertLess(restore, tests, name)
            self.assertLess(tests, save, name)
            self.assertEqual(steps[restore]['id'], 'build-cache')
            key = steps[restore]['with']['key']
            self.assertIn('${{ steps.toolchain.outputs.id }}', key)
            self.assertIn('${{ needs.plan.outputs.slug }}', key)
            self.assertIn('hashFiles(needs.plan.outputs.resolved, needs.plan.outputs.manifest)', key)
            self.assertTrue(key.startswith(steps[restore]['with']['restore-keys'].splitlines()[0]), name)
            self.assertEqual(steps[save]['with']['path'], steps[restore]['with']['path'])
            self.assertEqual(steps[save]['with']['key'], '${{ steps.build-cache.outputs.cache-primary-key }}')
            guard = steps[save]['if'].removeprefix('${{').removesuffix('}}')
            for seed, hit, outcome, saves in [('', 'false', 'success', True), ('', '', 'failure', True),
                                              ('', 'true', 'success', False), ('', 'false', 'skipped', False),
                                              ('noodle-build', 'false', 'success', name != 'macos')]:
                values = {'needs.plan.outputs.seed': seed, 'steps.build-cache.outputs.cache-hit': hit, 'steps.tests.outcome': outcome}
                self.assertEqual(condition(guard, values), saves, (name, seed, hit, outcome))


if __name__ == '__main__':
    unittest.main()
