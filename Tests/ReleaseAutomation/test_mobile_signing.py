"""Use synthetic certificate bytes, a fake runner and fake App Store Connect. Never contact Apple."""
import base64
from contextlib import nullcontext, redirect_stderr, redirect_stdout
from io import BytesIO, StringIO
import hashlib
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
import urllib.error

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('mobile_signing', ROOT / 'scripts/mobile-signing.py')
signing = importlib.util.module_from_spec(spec)
with patch.object(sys, 'path', [str(ROOT / 'scripts'), *sys.path]):
    spec.loader.exec_module(signing)

LIST = '/v1/certificates?limit=200'
NEXT = '/v1/certificates?cursor=second'
ITEM = '/v1/certificates/new'
DER = b'job-certificate'


def cert(key='new', number='00ab', kind='DEVELOPMENT', der=DER):
    return {'type': 'certificates', 'id': key, 'attributes': {
        'certificateType': kind, 'serialNumber': number, 'certificateContent': base64.b64encode(der).decode()}}


def page(*items, total=None, following=None):
    return {'data': list(items), 'meta': {'paging': {'total': len(items) if total is None else total}},
            'links': {'next': following}}


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.before = page()
        self.after = page(cert())
        self.recheck = cert()
        self.identity = (171, DER)
        self.failure = False
        # Ensure any accidental use of the real client fails before making a network request.
        network = patch('urllib.request.urlopen', side_effect=AssertionError('unexpected HTTP request'))
        network.start()
        self.addCleanup(network.stop)

    def api(self, method, path):
        self.calls.append((method, path))
        if method == 'DELETE':
            if self.failure:
                raise RuntimeError('cleanup failed')
            return {}
        if path == ITEM:
            return {'data': self.recheck}
        self.assertEqual(path, LIST)
        return self.before if len(self.calls) == 1 else self.after

    def assert_warning(self, log):
        self.assertIn('::warning::', log.getvalue())
        self.assertIn('A certificate may have been left behind.', log.getvalue())

    def run_job(self, result=0, mode='package', initial=None, warning=True):
        with patch.object(signing, 'signing_keychain', return_value=nullcontext('job')), \
             patch.object(signing, 'local_identity', side_effect=[initial, self.identity]), \
             patch.object(subprocess, 'run', return_value=Mock(returncode=result)) as process:
            with redirect_stderr(StringIO()) as log:
                status = signing.package(self.api, ['mobile.sh', mode])
            process.assert_called_once()
            if warning:
                self.assert_warning(log)
            else:
                self.assertEqual(log.getvalue(), '')
            self.process = process
            return status

    def deletes(self):
        return [path for method, path in self.calls if method == 'DELETE']

    def test_normal_and_trial_only_revoke_their_own_identity_even_after_failure(self):
        for mode in ('package', 'package-keyboard'):
            for code in (0, 65):
                with self.subTest(mode=mode, code=code):
                    self.calls.clear()
                    self.after = page(cert('other', 'CD', der=b'other job'), cert())
                    self.assertEqual(self.run_job(code, mode, warning=False), code)
                    self.assertEqual(self.deletes(), [ITEM])
                    self.assertEqual(self.calls[-2], ('GET', ITEM))
                    self.assertEqual(self.process.call_args.args[0], ['zsh', 'mobile.sh', mode])
                    self.assertEqual(self.process.call_args.kwargs['env']['NOODLE_SIGNING_JOB'], '1')

    def test_inventory_count_and_early_warning_do_not_change_cleanup(self):
        for count in (0, 2, 4, 5, 6):
            with self.subTest(count=count), redirect_stdout(StringIO()) as out:
                self.calls.clear()
                previous = [cert(f'old{i}', str(i + 1)) for i in range(count)]
                previous.append(cert('dist', 'DE', kind='DISTRIBUTION'))
                self.before = page(*previous)
                self.after = page(*previous, cert())
                self.assertEqual(self.run_job(warning=False), 0)
                self.assertEqual(self.deletes(), [ITEM])
                self.assertEqual(self.calls.count(('GET', LIST)), 2)
                self.assertIn(f'Apple Development certificates before packaging: {count}', out.getvalue())
                self.assertEqual('::warning::' in out.getvalue(), count >= 5)

    def test_preexisting_serial_is_never_revoked(self):
        self.before = page(cert('previous', 'AB'))
        self.assertEqual(self.run_job(), 0)
        self.assertFalse(self.deletes())

    def test_preexisting_id_cannot_change_serial(self):
        self.before = page(cert(number='bc'))
        self.assertEqual(self.run_job(), 0)
        self.assertFalse(self.deletes())

    def test_no_local_key_no_revocation(self):
        self.identity = None
        self.assertEqual(self.run_job(), 0)
        self.assertFalse(self.deletes())

    def test_dirty_keychain_or_partial_snapshot_runs_once_without_revocation(self):
        for initial, before in [((171, DER), page()), (None, page(total=1)), (None, {}),
                                (None, page(cert(number='unknown')))]:
            self.calls.clear()
            self.before = before
            self.assertEqual(self.run_job(initial=initial), 0)
            self.assertLessEqual(len(self.calls), 1)
            self.assertFalse(self.deletes())

    def test_no_ambiguous_or_missing_matches(self):
        for after in [page(), page(cert(), total=2), page(cert(), cert('other')),
                      page(cert(), cert(number='bb')), page(cert(der=b'wrong')),
                      page(cert(kind='DISTRIBUTION')), page(cert(number='aa'))]:
            self.after = after
            self.calls.clear()
            self.assertEqual(self.run_job(), 0)
            self.assertFalse(self.deletes())

    def test_recheck_fails_closed(self):
        for item in [cert(kind=value) for value in ('DISTRIBUTION', 'IOS_DISTRIBUTION', 'DEVELOPER_ID_APPLICATION',
                     'DEVELOPER_ID_INSTALLER', 'PUSH', 'OTHER', None)] + [
                     cert('other'), cert(number='ca'), cert(der=b'other'), {}]:
            self.recheck = item
            self.calls.clear()
            self.assertEqual(self.run_job(), 0)
            self.assertFalse(self.deletes())

    def test_failed_cleanup_preserves_original_failure(self):
        self.failure = True
        for code in (0, 65):
            self.calls.clear()
            self.assertEqual(self.run_job(code), code)
            self.assertEqual(self.deletes(), [ITEM])

    def test_pagination_checks_total_and_origin(self):
        url = 'https://api.appstoreconnect.apple.com' + NEXT
        first = page(cert(), total=2, following=url)
        client = Mock(side_effect=[first, page(cert('second', 'bc'), total=2)])
        self.assertEqual(signing.snapshot(client)[1], {171, 188})
        client.assert_called_with('GET', NEXT)
        for pages in [[first, page(total=1)], [first, first],
                      [page(following='https://example.org' + NEXT)], [page(following=url + '/'), page(total=1)]]:
            with self.assertRaises(RuntimeError):
                signing.snapshot(Mock(side_effect=pages))

    def test_private_key_and_matching_der_are_both_required(self):
        sha = hashlib.sha1(DER).hexdigest().upper()
        listing = f'  1) {sha} "ignored"\n     1 valid identities found\n'
        pem = '-----BEGIN CERTIFICATE-----\n' + base64.b64encode(DER).decode() + '\n-----END CERTIFICATE-----'
        with patch.object(signing, 'security', side_effect=[listing, pem]) as security, \
             patch.object(subprocess, 'check_output', return_value=b'serial=00AB\n') as openssl:
            self.assertEqual(signing.local_identity('job'), (171, DER))
            self.assertEqual(security.call_args_list[0].args, ('find-identity', '-v', '-p', 'codesigning', 'job'))
            self.assertEqual(openssl.call_args.kwargs['input'], DER)
        for response in [[listing, ''], [listing, pem * 2], [listing.replace('1 valid', '2 valid')],
                         [listing + listing], ['unexpected']]:
            with patch.object(signing, 'security', side_effect=response), self.assertRaises((ValueError, RuntimeError)):
                signing.local_identity('job')

    def test_keychain_restored_on_error(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, RUNNER_TEMP=folder), \
             patch.object(signing, 'security', side_effect=['"old keychain"', '"old keychain" "other"'] + [''] * 8) as security:
            with self.assertRaisesRegex(RuntimeError, 'build failed'):
                with signing.signing_keychain() as path:
                    self.assertTrue(path.startswith(folder))
                    security.assert_any_call('list-keychains', '-d', 'user', '-s', path, 'old keychain', 'other')
                    raise RuntimeError('build failed')
            self.assertEqual([call.args for call in security.call_args_list[-3:]], [
                ('default-keychain', '-d', 'user', '-s', 'old keychain'),
                ('list-keychains', '-d', 'user', '-s', 'old keychain', 'other'), ('delete-keychain', path)])

    def test_keychain_restored_on_setup_failure(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, RUNNER_TEMP=folder), \
             patch.object(signing, 'security', side_effect=['"original"', '"original"', '', RuntimeError('setup'),
                                                          '', '', '']) as security:
            with self.assertRaisesRegex(RuntimeError, 'setup'):
                with signing.signing_keychain():
                    self.fail('An incomplete keychain must not reach the build.')
            self.assertEqual([call.args[0] for call in security.call_args_list[-3:]],
                             ['default-keychain', 'list-keychains', 'delete-keychain'])

    def test_preexisting_record_on_second_page_is_protected(self):
        following = 'https://api.appstoreconnect.apple.com' + NEXT
        client = Mock(side_effect=[page(cert('other', 'C0'), total=2, following=following),
                                   page(cert(), total=2)])
        before = signing.snapshot(client)
        with patch.object(signing, 'local_identity', return_value=self.identity), redirect_stderr(StringIO()) as log:
            signing.revoke_created(client, before, 'job')
            self.assert_warning(log)
        self.assertEqual(client.call_count, 2)

    def test_ambiguous_local_identities_and_unknown_certificates_fail_closed(self):
        with patch.object(signing, 'security', return_value='  1) ' + 'a' * 40 + ' "one"\n  2) ' +
                          'b' * 40 + ' "two"\n  2 valid identities found\n'):
            with self.assertRaises(RuntimeError):
                signing.revoke_created(self.api, ({}, set()), 'job')
        self.assertEqual(self.calls, [])

    def test_setup_and_restoration_failures_cannot_skip_or_repeat_packaging(self):
        # Two reads, five setup steps and three restoration steps. Each can independently fail.
        for step in range(10):
            for result in (0, 65):
                with self.subTest(step=step, result=result), tempfile.TemporaryDirectory() as folder, \
                     patch.dict(os.environ, RUNNER_TEMP=folder), redirect_stderr(StringIO()) as log:
                    self.calls.clear()
                    events = []

                    def security(*args):
                        index = len(events)
                        events.append(args[0])
                        if index == step:
                            raise OSError('private diagnostic')
                        return ['"original"', '"original" "extra"'][index] if index < 2 else ''

                    def launch(*args, **kwargs):
                        if 2 <= step < 7:
                            self.assertEqual(events[-3:], ['default-keychain', 'list-keychains', 'delete-keychain'])
                        return Mock(returncode=result)

                    with patch.object(signing, 'security', side_effect=security), \
                         patch.object(signing, 'local_identity', side_effect=[None, self.identity]), \
                         patch.object(subprocess, 'run', side_effect=launch) as process:
                        self.assertEqual(signing.package(self.api, ['mobile.sh', 'package-keyboard']), result)
                    self.assert_warning(log)
                    self.assertNotIn('private diagnostic', log.getvalue())
                    process.assert_called_once()
                    self.assertEqual(self.deletes(), [] if step < 7 else [ITEM])
                    if step >= 2:
                        self.assertEqual(events[-3:], ['default-keychain', 'list-keychains', 'delete-keychain'])

    def test_unreadable_list_restores_before_launch_even_when_restoration_fails(self):
        for result in (0, 65):
            with self.subTest(result=result), tempfile.TemporaryDirectory() as folder, \
                 patch.dict(os.environ, RUNNER_TEMP=folder), redirect_stderr(StringIO()) as log:
                responses = ['"original"', '"original" "extra"'] + [''] * 5 + [OSError('restore'), '', '']
                api = Mock(side_effect=OSError('snapshot'))
                with patch.object(signing, 'security', side_effect=responses) as security, \
                     patch.object(signing, 'local_identity', return_value=None) as identity, \
                     patch.object(subprocess, 'run', return_value=Mock(returncode=result)) as process:
                    def check_restoration(*args, **kwargs):
                        self.assertEqual(security.call_count, 10)
                        return Mock(returncode=result)
                    process.side_effect = check_restoration
                    self.assertEqual(signing.package(api, ['mobile.sh', 'package']), result)
                process.assert_called_once()
                api.assert_called_once_with('GET', LIST)
                identity.assert_called_once()
                self.assertEqual(log.getvalue().count('::warning::'), 2)
                self.assert_warning(log)

    def test_post_build_read_errors_preserve_status_without_deleting(self):
        for response in ([page(), OSError('list')], [page(), page(cert()), OSError('detail')]):
            for result in (0, 65, -15):
                client = Mock(side_effect=response)
                with patch.object(signing, 'signing_keychain', return_value=nullcontext('job')), \
                     patch.object(signing, 'local_identity', side_effect=[None, self.identity]) as identity, \
                     patch.object(subprocess, 'run', return_value=Mock(returncode=result)) as process, \
                     redirect_stderr(StringIO()) as log:
                    self.assertEqual(signing.package(client, ['mobile.sh', 'package']), result)
                    process.assert_called_once()
                    self.assertTrue(all(call.args == ('job',) for call in identity.call_args_list))
                    self.assertTrue(all(call.args[0] == 'GET' for call in client.call_args_list))
                    self.assert_warning(log)

    def test_launch_exception_is_not_retried_or_masked_by_cleanup(self):
        with patch.object(signing, 'signing_keychain', return_value=nullcontext('job')), \
             patch.object(signing, 'local_identity', side_effect=[None, OSError('cleanup')]), \
             patch.object(subprocess, 'run', side_effect=OSError('launch')) as process, \
             redirect_stderr(StringIO()) as log:
            with self.assertRaisesRegex(OSError, 'launch'):
                signing.package(self.api, ['mobile.sh', 'package'])
            process.assert_called_once()
            self.assert_warning(log)

    def test_delete_is_never_retried(self):
        client = signing.Connect('fake', 'fake', 'fake')
        error = urllib.error.HTTPError(ITEM, 500, 'failure', {}, BytesIO(b''))
        self.addCleanup(error.close)
        with patch.object(sys.modules[signing.Connect.__module__], 'token', return_value='fake'), \
             patch('urllib.request.urlopen', side_effect=error) as http:
            with self.assertRaises(RuntimeError):
                client('DELETE', ITEM)
            self.assertEqual(http.call_count, 1)
