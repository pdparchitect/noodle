# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Open a real page over a Server service's local socket, running as its own account."""
import json
import socket
import struct
import sys
import tempfile
import time
import uuid
import zlib
from pathlib import Path


service = sys.argv[1]
endpoint = Path(f"/run/{service}/{service}.sock")


def call(operation, file=None, **fields):
    request = dict(operation=operation, version=1, id=str(uuid.uuid4()), **fields)
    body = json.dumps(request).encode()
    packet = struct.pack("!I", len(body)) + body
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(15)
        connection.connect(str(endpoint))
        if file is None:
            connection.sendall(packet)
        else:
            sent = socket.send_fds(connection, [packet], [file.fileno()])
            connection.sendall(packet[sent:])
        with connection.makefile("rb") as stream:
            header = stream.read(4)
            if len(header) != 4:
                raise RuntimeError(f"{service} disconnected during {operation}")
            reply = json.loads(stream.read(int.from_bytes(header, "big")))
    if reply.get("error"):
        raise RuntimeError(f"{service} {operation}: {reply['error']}")
    return reply


def open_noodlet():
    # NoodletArchive sends length-prefixed names and contents in a raw DEFLATE stream.
    owner = str(uuid.uuid4())
    archive = bytearray(b"NOODLET1")
    for name, data in [
        (b"noodlet.json", b'{"version":1,"title":"Smoke","runtime":"html","entry":"index.html"}'),
        (b"index.html", b"<title>Server page</title>"),
    ]:
        archive += struct.pack("!I", len(name)) + name + struct.pack("!Q", len(data)) + data
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "page.archive"
        path.write_bytes(zlib.compress(archive + bytes(4), wbits=-15))
        with path.open("rb") as file:
            opened = call("open", file, owner=owner, mode="headless",
                          path=f"/noodled/Agents/{owner}/workspace/Smoke.noodlet")
    return dict(owner=owner, sessionID=opened["sessionID"])


deadline = time.monotonic() + 20
while not endpoint.is_socket():
    if time.monotonic() >= deadline:
        sys.exit(f"{service} did not create {endpoint}")
    time.sleep(0.2)

if service == "nbrowserd":
    browser = call("browser-create", profile={"name": "Smoke " + uuid.uuid4().hex[:8]})["browser"]["id"]
    tab = call("open", browserID=browser)["tabID"]
    target = dict(browserID=browser, tabID=tab)
    field, expression, expected = "text", "return document.readyState", "complete"
else:
    target = open_noodlet()
    field, expression, expected = "value", "return document.title", "Server page"

deadline = time.monotonic() + 20
while True:
    result = call("eval", text=expression, **target).get(field)
    if result == json.dumps(expected):
        print(f"{service} returned {result}")
        break
    if time.monotonic() >= deadline:
        sys.exit(f"{service} expected {expected!r}, got {result!r}")
    time.sleep(0.25)
