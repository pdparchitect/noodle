#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Exercise the real manifest request and cross-process cache against loopback, never GitHub."""

import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class Manifest(BaseHTTPRequestHandler):
    requests = []

    def log_message(self, *_):
        pass

    def do_GET(self):
        self.requests.append((self.path, dict(self.headers)))
        self.send_response({"/redirect": 302, "/error": 503}.get(self.path, 200))
        self.send_header("Set-Cookie", "example=unwanted")
        if self.path == "/redirect":
            self.send_header("Location", "/unexpected")
        self.end_headers()
        payload = b'{"version":"1.10.0"}'
        if self.path == "/large":
            payload += b" " * 4096
        elif self.path == "/invalid":
            payload = b'{"version":"1.10.0\\u001b[2J"}'
        self.wfile.write(payload)


@unittest.skipUnless(sys.platform == 'darwin', 'requires swiftc')
class UpdateNoticeTests(unittest.TestCase):
    def test_loopback_fetch_and_cross_process_cache(self):
        source = ROOT / "Terminal/Sources/TerminalCore/UpdateNotice.swift"
        with tempfile.TemporaryDirectory() as temporary, HTTPServer(("127.0.0.1", 0), Manifest) as server:
            folder = Path(temporary)
            driver = folder / "Driver.swift"
            driver.write_text("""
import Foundation
@main struct Driver {
    static func main() async {
        let location = URL(string: "http://127.0.0.1:" + CommandLine.arguments[1])!
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let notice = await UpdateNotice.check(current: "1.9.0", directory: folder, now: Date()) {
            await ManifestRequest.fetch(location)
        }
        if let notice { print(notice) }
    }
}
""")
            program = folder / "check"
            subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-package-name", "terminal",
                            source, driver, "-o", program], check=True,
                           env=dict(os.environ, MACOSX_DEPLOYMENT_TARGET="13.0"), timeout=120)
            Manifest.requests.clear()
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                for name in ["good", "error", "redirect", "large", "invalid"]:
                    args = [program, f"{server.server_port}/{name}", folder / name]
                    env = dict(os.environ, NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
                    workers = [subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
                               for _ in range(8)]
                    for worker in workers:
                        out, err = worker.communicate(timeout=15)
                        self.assertEqual(worker.returncode, 0, err)
                        self.assertFalse(err)
                        if name != "good":
                            self.assertFalse(out)
                    cached = subprocess.run(args, capture_output=True, check=True, timeout=15, env=env)
                    self.assertFalse(cached.stderr)
                    self.assertEqual(b"1.10.0 is available" in cached.stdout, name == "good")
                self.assertEqual([path for path, _ in Manifest.requests],
                                 ["/good", "/error", "/redirect", "/large", "/invalid"])
                for _, headers in Manifest.requests:
                    values = {key.lower(): value for key, value in headers.items()}
                    self.assertEqual(values["user-agent"], "Noodle Terminal")
                    self.assertEqual(values["accept-language"], "*")
                    self.assertFalse({"authorization", "cookie", "referer", "if-none-match"} & values.keys())
            finally:
                server.shutdown()


if __name__ == "__main__":
    unittest.main()
