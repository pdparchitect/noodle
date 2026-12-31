#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Stateful stand-in for gh. All data, including the recorded writes, lives in the test's temporary directory."""

import base64
import hashlib
import json
import os
from pathlib import Path
import sys


def asset(name, data, number):
    return dict(name=name, state='uploaded', id=number, digest='sha256:' + hashlib.sha256(data).hexdigest(),
                content=base64.b64encode(data).decode())


def release(tag, title, number, assets=(), draft=False):
    return dict(tag_name=tag, name=title, id=number, draft=draft, assets=list(assets), prerelease=False, body='old')


def main(args):
    log = Path(os.environ['PUBLISH_TEST_LOG'])
    with log.open('a') as stream:
        print(' '.join(args).replace(chr(10), ' '), file=stream)
    state = log.with_suffix('.json')
    mode = os.environ.get('PUBLISH_TEST_MODE', '')
    if state.exists():
        releases = json.loads(state.read_text())
    else:
        releases = {}
        if mode not in ('', 'first', 'new'):
            product = os.environ['TEST_PRODUCT']
            title = product if product in ('Pion', 'Rook') else 'Noodle ' + product
            tag = product.lower() + '-latest'
            releases[tag] = release(tag, title + (' 9.0.0' if mode == 'rollback' else ' 1.2.2'), 1)
            if mode == 'existing':
                tag = product.lower() + '-v1.2.3'
                releases[tag] = release(tag, title + ' 1.2.3', 2)
    if args[0] == 'api':
        path = args[1].removeprefix('repos/pdparchitect/noodle')
        if not path:
            print('true' if mode == 'private' else 'false')
        elif path.startswith('/releases?'):
            if mode == 'read-failure':
                sys.exit(1)
            print(json.dumps(list(releases.values())))
        elif path.startswith('/releases/assets/'):
            item = next(a for r in releases.values() for a in r['assets'] if a['id'] == int(path.split('/')[-1]))
            sys.stdout.buffer.write(base64.b64decode(item['content']))
        else:
            print(json.dumps(next(r for r in releases.values() if path == '/releases/' + str(r['id']))))
        return

    def save():
        state.write_text(json.dumps(releases))

    assert args[0] == 'release' and '--repo' in args
    command, tag = args[1:3]
    channel = tag.endswith('-latest')
    if command in ('create', 'edit'):
        assert '--latest=false' in args
    if command == 'create':
        assert tag not in releases and '--draft' in args and '--clobber' not in args
        releases[tag] = release(tag, args[args.index('--title') + 1], len(releases) + 1, draft=True)
    current = releases[tag]
    if command == 'edit':
        if mode == 'version-failure' and not channel or mode == 'edit-failure' and channel:
            sys.exit(1)
        assert '--draft=false' in args and (channel or current['draft'])
        current['draft'] = False
        if '--title' in args:
            current['name'] = args[args.index('--title') + 1]
        if '--notes' in args:
            current['body'] = args[args.index('--notes') + 1]
    else:
        assert command == 'create' or (command == 'upload' and channel and '--clobber' in args)
        for arg in args[3:]:
            if arg.startswith('--'):
                break
            file = Path(arg)
            suffix = {'archive-failure': '.zip', 'checksum-failure': '.zip.sha256',
                      'dmg-failure': '.dmg', 'dmg-checksum-failure': '.dmg.sha256',
                      'feed-failure': 'appcast.xml'}.get(mode)
            if channel and suffix and file.name.endswith(suffix):
                sys.exit(1)
            current['assets'] = [a for a in current['assets'] if a['name'] != file.name]
            data = file.read_bytes()
            if channel and mode == 'corrupt':
                data += b'corrupt'
            new = asset(file.name, data, 1 + max((a['id'] for r in releases.values() for a in r['assets']), default=0))
            current['assets'].append(new)
            if channel and mode in ('transient', 'persistent') and (mode == 'persistent' or not current.get('failed')):
                current['failed'] = True
                if mode == 'persistent':
                    new['state'] = 'starter'
                save()
                sys.exit('HTTP 500')
    save()


if __name__ == '__main__':
    main(sys.argv[1:])
