#!/usr/bin/env python3
"""Build and run the WPE proxy fixture with the same pkg-config and sandbox setup as the services.

Run python3 fixture.py --build /path/to/test, then python3 fixture.py --run /path/to/test.
On Ubuntu, use a test executable covered by the service's user namespace profile.
"""

import argparse
import base64
import hashlib
import http.server
import os
from pathlib import Path
import shlex
import ssl
import subprocess
import tempfile
import threading


HERE = Path(__file__).resolve().parent
WORKER = b"""
self.addEventListener('install', event => event.waitUntil((async () => {
    const response = await fetch('/worker-data');
    if (await response.text() !== 'via proxy') throw new Error('unexpected response');
    await self.skipWaiting();
})()));
"""


class Fixture(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.paths.add(self.path)
        if self.path == '/page':
            data, mime = b'<title>Secure fixture</title>', 'text/html'
        elif self.path == '/notes':
            data, mime = b'via proxy', 'application/octet-stream'
        elif self.path == '/worker.js':
            data, mime = WORKER, 'application/javascript'
        elif self.path == '/worker-data':
            data, mime = b'via proxy', 'text/plain'
        elif self.path == '/socket' and self.headers.get('Upgrade', '').lower() == 'websocket':
            return self.websocket()
        elif self.path == '/after-stop':
            data, mime = b'unexpected direct request', 'text/html'
        else:
            return self.send_error(404)
        self.send_response(200)
        if self.path == '/notes':
            self.send_header('Content-Disposition', 'attachment; filename=notes.txt')
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def websocket(self):
        key = self.headers['Sec-WebSocket-Key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
        self.protocol_version = 'HTTP/1.1'
        self.send_response(101)
        self.send_header('Upgrade', 'websocket')
        self.send_header('Connection', 'Upgrade')
        self.send_header('Sec-WebSocket-Accept', base64.b64encode(hashlib.sha1(key.encode()).digest()).decode())
        self.end_headers()
        # One text frame followed by a normal close.
        self.wfile.write(b'\x81\x05hello\x88\x02\x03\xe8')
        self.wfile.flush()
        self.connection.settimeout(2)
        self.rfile.read(2)
        self.close_connection = True


def build(executable):
    packages = ['wpe-webkit-2.0', 'libsoup-3.0', 'libpng', 'gio-2.0']
    flags = subprocess.check_output(['pkg-config', '--cflags', '--libs', *packages], text=True)
    subprocess.run([*shlex.split(os.environ.get('CC', 'cc')), '-Wall', '-Werror=implicit-function-declaration',
                    '-I', HERE / '../../Sources/CNoodleWPE/include', HERE / 'Fixture.c', '-o', executable,
                    *shlex.split(flags), *shlex.split(os.environ.get('LDFLAGS', ''))], check=True)


def run(executable):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        subprocess.run([executable.resolve(), '--no-listener'], cwd=root, timeout=15, check=True)
        cert, key = root / 'fixture.crt', root / 'fixture.key'
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                        '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost',
                        '-days', '1', '-keyout', key, '-out', cert], check=True, stderr=subprocess.PIPE)
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cert, key)
        key.unlink()
        with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
            server.paths = set()
            server.socket = tls.wrap_socket(server.socket, server_side=True)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                subprocess.run([executable.resolve(), str(server.server_port)], cwd=root, timeout=90, check=True)
            finally:
                server.shutdown()
            expected = {'/page', '/socket', '/notes', '/worker.js', '/worker-data'}
            if not expected <= server.paths or '/after-stop' in server.paths:
                raise AssertionError(f'Unexpected request log {sorted(server.paths)}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--build', type=Path)
    mode.add_argument('--run', type=Path)
    arguments = parser.parse_args()
    if arguments.build:
        build(arguments.build)
    else:
        run(arguments.run)
