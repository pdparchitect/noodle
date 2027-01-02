"""Exercise the Linux release archives without a compiler, credentials or external network."""
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class QUICPackagingTests(unittest.TestCase):
    def test_linux_downloads_need_no_runtime_transport_file(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'scripts').mkdir()
            tools = root / 'tools'
            tools.mkdir()
            binaries = root / 'bin'
            binaries.mkdir()
            shutil.copyfile(ROOT / 'scripts/with-release-stamp.py', root / 'scripts/with-release-stamp.py')
            build_info = root / 'Shared/Product/Sources/BuildInformation'
            build_info.mkdir(parents=True)
            for product in ['', 'Server', 'Terminal', 'Computer', 'Browser']:
                (root / product).mkdir(exist_ok=True)
                (root / product / 'VERSION').write_text('1.2.3\n')
            for name in ['noodled.apparmor', 'noodled.yaml', 'noodled.service', 'README.md']:
                (root / 'Server' / name).write_text('fixture\n')
            for library in ['wuffs', 'stb']:
                licence = root / 'Sources/CPictures' / library / 'LICENSE'
                licence.parent.mkdir(parents=True)
                licence.write_text('fixture\n')
            for name in ['noodle', 'noodled', 'noodlectl']:
                path = binaries / name
                path.write_text(f'#!/bin/sh\necho "USAGE: {name}"\n')
                path.chmod(0o755)
            # Keep both phases of the call helper build local, without Go or module downloads.
            helper = root / 'Server/webrtc-helper/build.sh'
            helper.parent.mkdir()
            helper.write_text('''#!/bin/sh
set -eu
if [ "$1" = --download ]; then
    touch "$FAKE_BIN/modules-ready"
    exit 0
fi
test -f "$FAKE_BIN/modules-ready"
echo helper > "$1/webrtc-helper"
echo notices > "$1/webrtc-helper.NOTICE"
''')
            helper.chmod(0o755)
            scripts = {
                'go': '#!/bin/sh\ntest "$*" = "clean -modcache"\n',
                'git': '''#!/bin/sh
case "$*" in
    *"rev-parse --verify HEAD") echo 0123456789abcdef0123456789abcdef01234567 ;;
    *"status --porcelain") exit 0 ;;
    *) exit 1 ;;
esac
''',
                'swift': '#!/bin/sh\ntest -f "$FAKE_ARCHIVE" || exit 1\nfor arg; do if [ "$arg" = --show-bin-path ]; then echo "$FAKE_BIN"; fi; done\n',
                'strip': '#!/bin/sh\nexit 0\n',
                # The checks job also runs on macOS. Only ownership options and the
                # checksum command differ there; archive contents are still packed by tar.
                'tar': '''#!/usr/bin/env python3
import os, subprocess, sys
args = [arg for arg in sys.argv[1:] if not arg.startswith(('--owner=', '--group=', '--numeric-owner'))]
sys.exit(subprocess.call([os.environ['REAL_TAR'], *args]))
''',
                'sha256sum': '''#!/usr/bin/env python3
import hashlib, pathlib, sys
for name in sys.argv[1:]:
    print(hashlib.sha256(pathlib.Path(name).read_bytes()).hexdigest() + '  ' + name)
''',
                'cmake': '''#!/bin/sh
for arg; do
    case "$arg" in -DDESTINATION=*) destination="${arg#*=}" ;; esac
done
mkdir -p "$destination"
echo private-transport > "$destination/libnoodle-quic.a"
echo MIT > "$destination/msquic-LICENSE.txt"
echo Apache-2.0 > "$destination/openssl-LICENSE.txt"
''',
            }
            for name, content in scripts.items():
                path = tools / name
                path.write_text(content)
                path.chmod(0o755)
            # The Server's download carries the completions its own noodlectl prints.
            shutil.copyfile(ROOT / 'scripts/package-server-completions.sh', root / 'scripts/package-server-completions.sh')
            environment = os.environ.copy()
            environment['PATH'] = str(tools) + os.pathsep + environment['PATH']
            environment['FAKE_BIN'] = str(binaries)
            environment['FAKE_ARCHIVE'] = str(root / '.build/msquic/lib/libnoodle-quic.a')
            environment['REAL_TAR'] = shutil.which('tar')
            environment.pop('NOODLE_DEV_HOOKS', None)
            for product, script, prefix in [
                ('server', 'package-server-release.sh', 'noodled/'),
                ('terminal', 'package-terminal-linux-release.sh', ''),
            ]:
                with self.subTest(product=product):
                    Path(environment['FAKE_ARCHIVE']).unlink(missing_ok=True)
                    shutil.copyfile(ROOT / 'scripts' / script, root / 'scripts' / script)
                    run = subprocess.run(['bash', str(root / 'scripts' / script)], env=environment,
                                         text=True, capture_output=True)
                    self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                    self.assertFalse((build_info / 'ReleaseStamp.swift').exists())
                    archive, = (root / 'dist' / f'{product}-1.2.3').glob('*.tar.gz')
                    with tarfile.open(archive) as packed:
                        for name in ['msquic-LICENSE.txt', 'openssl-LICENSE.txt']:
                            self.assertIn(prefix + name, packed.getnames())
                        for name in ['bash-completion/completions/noodlectl', 'zsh/site-functions/_noodlectl',
                                     'fish/vendor_completions.d/noodlectl.fish']:
                            (self.assertIn if product == 'server' else self.assertNotIn)(prefix + 'share/' + name, packed.getnames())
                        for name, mode, contents in [('webrtc-helper', 0o755, b'helper\n'),
                                                     ('webrtc-helper.NOTICE', 0o644, b'notices\n')]:
                            if product == 'server':
                                entry = packed.getmember(prefix + name)
                                self.assertEqual(entry.mode, mode)
                                self.assertEqual(packed.extractfile(entry).read(), contents)
                            else:
                                self.assertNotIn(name, packed.getnames())
                        self.assertNotIn(prefix + 'libnoodle-quic.so', packed.getnames())
                        self.assertNotIn(prefix + 'libnoodle-quic.a', packed.getnames())


if __name__ == '__main__':
    unittest.main()
