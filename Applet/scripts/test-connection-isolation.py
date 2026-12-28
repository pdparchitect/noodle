#!/usr/bin/env python3
"""Signed headless peers, temporary sockets only. No apps or UI are launched."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]


def run(*args, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, **kwargs)


def main():
    identities = subprocess.check_output(['security', 'find-identity', '-v', '-p', 'codesigning'], text=True)
    match = re.search(r'"((?:Developer ID Application|Apple Development):[^\"]+)"', identities)
    if not match:
        raise RuntimeError('A signing identity is required')
    identity = os.environ.get('NOODLE_SIGNING_IDENTITY', match.group(1))
    # Short paths are required by sockaddr_un. All artifacts are removed on exit.
    with tempfile.TemporaryDirectory(prefix='applet-peers-', dir='/tmp') as temporary:
        root = Path(temporary)
        # A package of its own around the fixture, so it is built with AppletBridge as the apps are.
        package = root / 'package'
        (package / 'Sources/Probe').mkdir(parents=True)
        shutil.copy2(ROOT / 'Applet/Tests/ConnectionIsolation.swift', package / 'Sources/Probe')
        (package / 'Package.swift').write_text(f'''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Probe", platforms: [.macOS(.v15)],
    dependencies: [.package(name: "AppletProtocol", path: "{ROOT / 'Applet/Protocol'}")],
    targets: [.executableTarget(name: "Probe", dependencies: [.product(name: "AppletBridge", package: "AppletProtocol")])],
    swiftLanguageModes: [.v5])
''')
        run('swift', 'build', '--package-path', package, stdout=subprocess.DEVNULL)
        executable = package / '.build/debug/Probe'
        peers = {}
        for channel, suffix in [('production', ''), ('development', '.local')]:
            for role, identifier in [('server', 'com.pdparchitect.noodle.applet' + suffix),
                                     ('broker', 'com.pdparchitect.noodle' + suffix)]:
                path = root / (channel + '-' + role)
                shutil.copy2(executable, path)
                run('codesign', '--force', '--options', 'runtime', '--timestamp=none', '--identifier', identifier, '--sign', identity, path,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                run('codesign', '--verify', '--strict', path)
                found = subprocess.check_output([str(path), 'identity'], text=True).strip()
                assert found == channel, f'{identifier} says it is {found}'
                peers[channel, role] = path
        signature = subprocess.check_output(['codesign', '-dv', '--verbose=4', str(peers['production', 'server'])], stderr=subprocess.STDOUT, text=True)
        team = re.search(r'^TeamIdentifier=(.+)$', signature, re.M).group(1)
        for channel, suffix in [('production', ''), ('development', '.local')]:
            socket = root / (channel + '.sock')
            server = subprocess.Popen([str(peers[channel, 'server']), 'server', str(socket), team])
            try:
                for _ in range(100):
                    if socket.exists():
                        break
                    if server.poll() is not None:
                        raise RuntimeError('Test peer exited before listening')
                    time.sleep(.05)
                assert socket.exists(), 'Test socket did not become ready'
                other = 'development' if channel == 'production' else 'production'
                run(peers[channel, 'broker'], 'client', socket, team, stdout=subprocess.DEVNULL)
                for provider_override in [[], ['com.pdparchitect.noodle.applet' + suffix]]:
                    result = subprocess.run([str(peers[other, 'broker']), 'client', str(socket), team, *provider_override], capture_output=True, text=True)
                    assert result.returncode != 0, 'Cross-environment connection was accepted'
                    assert 'not an authorized' in result.stderr or 'Untrusted' in result.stderr, result.stderr
                print(f'PASS: {channel} accepts its broker; both cross-environment authentication checks reject foreign peers')
            finally:
                server.terminate()
                server.wait(timeout=5)
        # A burst larger than the requests served at once, as the Shared popover sends
        # one per noodlet: the rest wait their turn instead of being dropped.
        socket = root / 'burst.sock'
        server = subprocess.Popen([str(peers['production', 'server']), 'server', str(socket), team, 'hold'])
        try:
            for _ in range(100):
                if socket.exists():
                    break
                time.sleep(.05)
            burst = subprocess.check_output([str(peers['production', 'broker']), 'burst', str(socket), team, '12'], text=True)
            assert burst.startswith('answered 12 of 12'), burst
            print('PASS: a burst of 12 requests is answered in full')
        finally:
            server.terminate()
            server.wait(timeout=5)
        # A noodlet's own app is signed on this Mac, so only its fingerprint tells it from another.
        def adhoc(name, identifier):
            path = root / name
            shutil.copy2(executable, path)
            run('codesign', '--force', '--options', 'runtime', '--identifier', identifier, '--sign', '-', path,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            details = subprocess.check_output(['codesign', '-dvvv', str(path)], stderr=subprocess.STDOUT, text=True)
            return path, re.search(r'^CDHash=(.+)$', details, re.M).group(1)
        noodlet, other = '5cc201b2-3596-491c-bf55-7d85e2bcaeee', '0f843f5a-d11c-4979-b38f-e07bd66affad'
        name = 'com.pdparchitect.noodle.applet.noodlet.'
        made, fingerprint = adhoc('made', name + noodlet)
        # Another noodlet's app, and one with the made app's name but not its code.
        strangers = [adhoc('other', name + other)[0]]
        fake, _ = adhoc('fake', name + noodlet)
        run('codesign', '--force', '--identifier', name + noodlet, '--sign', '-', fake, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        strangers.append(fake)
        socket = root / 'app.sock'
        server = subprocess.Popen([str(peers['production', 'server']), 'server', str(socket), team, fingerprint, noodlet])
        try:
            for _ in range(100):
                if socket.exists():
                    break
                time.sleep(.05)
            assert subprocess.check_output([str(made), 'client', str(socket), team], text=True).strip() == name + noodlet
            for stranger in strangers:
                result = subprocess.run([str(stranger), 'client', str(socket), team], capture_output=True, text=True)
                assert result.returncode != 0 and 'not an authorized' in result.stderr, result.stderr
            print("PASS: a noodlet's own app is known by its fingerprint, and one that only takes its name is refused")
        finally:
            server.terminate()
            server.wait(timeout=5)


if __name__ == '__main__':
    main()
