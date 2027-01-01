#!/usr/bin/env python3
"""Keep the development identity created during a Mobile archive local to its GitHub job."""
import base64
from contextlib import contextmanager, ExitStack
import hashlib
import os
from pathlib import Path
import re
import secrets
import shlex
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

from testflight import Connect


def security(*args):
    try:
        return subprocess.check_output(['security', *args], text=True)
    except subprocess.CalledProcessError:
        # The command line can include the temporary keychain password.
        raise RuntimeError(f'security {args[0]} failed') from None


@contextmanager
def signing_keychain():
    # The hosted Mac must belong to this job. Never import other identities into the temporary
    # keychain. Existing keychains remain searchable for signing but are never inspected here.
    previous, = shlex.split(security('default-keychain', '-d', 'user'))
    search = shlex.split(security('list-keychains', '-d', 'user'))
    with tempfile.TemporaryDirectory(dir=os.environ['RUNNER_TEMP']) as folder, ExitStack() as restore:
        path = str(Path(folder) / 'mobile.keychain-db')
        password = secrets.token_urlsafe(32)
        restore.callback(security, 'delete-keychain', path)
        restore.callback(security, 'list-keychains', '-d', 'user', '-s', *search)
        restore.callback(security, 'default-keychain', '-d', 'user', '-s', previous)
        # Creating a keychain can change the search list even if the command fails.
        security('create-keychain', '-p', password, path)
        security('set-keychain-settings', '-lut', '7200', path)
        security('unlock-keychain', '-p', password, path)
        security('list-keychains', '-d', 'user', '-s', path, *search)
        security('default-keychain', '-d', 'user', '-s', path)
        yield path


def serial(value):
    if not isinstance(value, str) or not re.fullmatch('[0-9A-Fa-f]+', value) or not int(value, 16):
        raise ValueError('Invalid certificate serial')
    return int(value, 16)


def local_identity(path):
    # find-identity requires a matching private key. Its hash selects the DER, never a display name.
    listing = security('find-identity', '-v', '-p', 'codesigning', path)
    hashes = re.findall(r'^\s*\d+\) ([0-9A-Fa-f]{40}) ', listing, re.M)
    count = re.search(r'(\d+) valid identities found\s*$', listing)
    entries = re.findall(r'^\s*\d+\)', listing, re.M)
    if not count or int(count[1]) != len(hashes) or len(entries) != len(hashes) or len(hashes) > 1:
        raise RuntimeError('Ambiguous signing identity in the job keychain')
    if not hashes:
        return None
    pem = security('find-certificate', '-a', '-p', path)
    certs = re.findall(r'-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----', pem, re.S)
    ders = [base64.b64decode(''.join(cert.split()), validate=True) for cert in certs]
    der, = [data for data in ders if hashlib.sha1(data).hexdigest() == hashes[0].lower()]
    line = subprocess.check_output(['openssl', 'x509', '-inform', 'DER', '-serial', '-noout'], input=der)
    if not line.startswith(b'serial='):
        raise RuntimeError('Missing X.509 serial')
    return serial(line[7:].decode().strip()), der


def record(item):
    attrs = item['attributes']
    if item['type'] != 'certificates' or not re.fullmatch('[A-Za-z0-9-]+', item['id']):
        raise ValueError('Invalid certificate record')
    return item['id'], serial(attrs['serialNumber'])


def snapshot(connect):
    path = '/v1/certificates?limit=200'
    seen, rows, numbers = set(), {}, set()
    total = None
    while path:
        if path in seen:
            raise RuntimeError('Repeated certificate page')
        seen.add(path)
        page = connect('GET', path)
        size = page['meta']['paging']['total']
        if type(size) is not int or size < 0 or (total is not None and size != total):
            raise RuntimeError('Certificate list changed during paging')
        total = size
        for item in page['data']:
            key, number = record(item)
            if key in rows or number in numbers:
                raise RuntimeError('Duplicate certificate record')
            rows[key] = item
            numbers.add(number)
        link = page['links'].get('next')
        if not link:
            break
        url = urlsplit(link)
        if (url.scheme, url.netloc, url.path) != ('https', 'api.appstoreconnect.apple.com', '/v1/certificates') or not url.query:
            raise RuntimeError('Unexpected certificate page URL')
        path = url.path + '?' + url.query
    if len(rows) != total:
        raise RuntimeError('Incomplete certificate snapshot')
    return rows, numbers


def revoke_created(connect, before, path):
    identity = local_identity(path)
    if identity is None:
        warn('No identity in the job keychain')
        return
    number, der = identity
    old_ids, old_numbers = before
    if number in old_numbers:
        warn('The signing certificate already existed')
        return
    rows, _ = snapshot(connect)
    item, = [row for row in rows.values() if record(row)[1] == number]
    key, _ = record(item)
    if key in old_ids:
        raise RuntimeError('Existing certificate ID changed serial')
    endpoint = '/v1/certificates/' + key
    for row in (item, connect('GET', endpoint)['data']):
        attrs = row['attributes']
        if (record(row) != (key, number) or attrs['certificateType'] != 'DEVELOPMENT'
                or base64.b64decode(attrs['certificateContent'], validate=True) != der):
            raise RuntimeError('Cannot confirm this run’s Apple Development certificate')
    connect('DELETE', endpoint)
    print(f'Revoked the development certificate created for this build ({key}).')


def warn(reason):
    # Keep API replies and security command lines out of the workflow log.
    print(f'::warning::{reason}. A certificate may have been left behind.', file=sys.stderr)


def finish(stack):
    try:
        stack.close()
    except Exception as error:
        warn(f'Mobile signing cleanup or keychain restoration failed ({type(error).__name__})')


def package(connect, args):
    cleanup = ExitStack()
    try:
        path = cleanup.enter_context(signing_keychain())
        if local_identity(path) is not None:
            raise RuntimeError('Expected an empty job keychain')
        before = snapshot(connect)
        count = sum(row['attributes']['certificateType'] == 'DEVELOPMENT' for row in before[0].values())
        print(f'Apple Development certificates before packaging: {count}', flush=True)
        # An early warning for repeated issuance, independent of the team's actual quota.
        if count >= 5:
            print('::warning::Five or more Apple Development certificates already exist. '
                  'Check available capacity before the next release.', flush=True)
        # Only register revocation after all evidence is available. It runs before restoration.
        cleanup.callback(revoke_created, connect, before, path)
    except Exception as error:
        warn(f'Apple Development certificate count and cleanup unavailable ({type(error).__name__})')
        finish(cleanup)

    # A single launch site, outside the setup handler. Closing an already drained stack is safe.
    try:
        return subprocess.run(['zsh', *args], env=dict(os.environ, NOODLE_SIGNING_JOB='1')).returncode
    finally:
        finish(cleanup)


if __name__ == '__main__':
    if os.environ.get('GITHUB_ACTIONS') != 'true' or sys.argv[2] not in ('package', 'package-keyboard'):
        sys.exit('This wrapper is for Mobile packaging on GitHub Actions only.')
    api = Connect(os.environ['APPLE_API_KEY_PATH'], os.environ['APPLE_API_KEY_ID'], os.environ['APPLE_API_ISSUER_ID'])
    result = package(api, sys.argv[1:])
    sys.exit(result if result >= 0 else 128 - result)
