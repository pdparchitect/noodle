#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2

"""Bound one Windows package build, including compilers that outlive their parent."""

import ctypes as c
from ctypes.wintypes import BOOL, DWORD, HANDLE
from pathlib import Path
import runpy
import subprocess
import sys
import time


kernel = c.WinDLL("kernel32", use_last_error=True)


def api(name, result, *arguments):
    function = getattr(kernel, name)
    function.argtypes = arguments
    function.restype = result
    return function


create_job = api("CreateJobObjectW", HANDLE, c.c_void_p, c.c_wchar_p)
open_process = api("OpenProcess", HANDLE, DWORD, BOOL, DWORD)
assign = api("AssignProcessToJobObject", BOOL, HANDLE, HANDLE)
terminate = api("TerminateJobObject", BOOL, HANDLE, DWORD)
query = api("QueryInformationJobObject", BOOL, HANDLE, DWORD, c.c_void_p, DWORD, c.c_void_p)
close = api("CloseHandle", BOOL, HANDLE)


def checked(value):
    if not value:
        raise c.WinError(c.get_last_error())
    return value


def members(job):
    # JobObjectBasicProcessIdList: two DWORD counts followed by pointer-sized process IDs.
    capacity = 128
    while True:
        data = c.create_string_buffer(8 + capacity * c.sizeof(c.c_size_t))
        if query(job, 3, data, len(data), None):
            count = DWORD.from_buffer(data, 4).value
            return list((c.c_size_t * count).from_buffer(data, 8))
        if c.get_last_error() != 234:  # ERROR_MORE_DATA
            raise c.WinError(c.get_last_error())
        capacity *= 2


def report(job):
    ids = ",".join(map(str, members(job)))
    if ids:
        print(f"Still running in build job (PIDs): {ids}", flush=True)
        # No command lines or environment values in the release log.
        try:
            subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                            f"Get-Process -Id {ids} -ErrorAction SilentlyContinue | "
                            "Format-Table Id,ProcessName,CPU,WorkingSet64 -AutoSize"], timeout=10)
        except (OSError, subprocess.TimeoutExpired) as error:
            print(f"Could not list process names: {error}", flush=True)


def attempt(command, seconds):
    job = checked(create_job(None, None))
    try:
        # Gate the launcher until it belongs to this attempt's job. Even an immediately
        # spawned grandchild is then in the job, independent of its parent's lifetime.
        with subprocess.Popen([sys.executable, __file__, "--launch", *command], stdin=subprocess.PIPE) as child:
            try:
                process = checked(open_process(0x0101, False, child.pid))  # SET_QUOTA | TERMINATE
                try:
                    checked(assign(job, process))
                finally:
                    close(process)
                child.stdin.write(b"1")
                child.stdin.close()
                try:
                    return child.wait(timeout=seconds)
                except subprocess.TimeoutExpired:
                    print(f"Timed out after {seconds}s.", flush=True)
                    report(job)
            finally:
                # Also close lingering helpers and inherited output handles before retry.
                checked(terminate(job, 1))
                deadline = time.monotonic() + 10
                while members(job):
                    if time.monotonic() >= deadline:
                        raise RuntimeError("Build processes did not stop. Refusing to retry.")
                    time.sleep(0.05)
    finally:
        close(job)


def build(command, seconds):
    label = command[command.index("--product") + 1] if "--product" in command else command[-1]
    for number in (1, 2):
        print(f"Building {label} (attempt {number}/2, limit {seconds}s)", flush=True)
        status = attempt(command, seconds)
        if status is not None:
            return status
    print("Both build attempts timed out.", flush=True)
    return 124


if __name__ == "__main__":
    if sys.argv[1] == "--launch":
        if sys.stdin.buffer.read(1) != b"1":
            sys.exit(1)
        sys.exit(subprocess.call(sys.argv[2:], stdin=subprocess.DEVNULL))

    seconds = int(sys.argv[1])
    stamped = sys.argv[2] == "--stamp"
    command = ["swift", *sys.argv[3 if stamped else 2:]]
    if stamped:
        # Keep the stamp owner outside the job so its finally runs even after two timeouts.
        stamp = runpy.run_path(str(Path(__file__).with_name("with-release-stamp.py")))
        sys.exit(stamp["main"](command, lambda args: build(args, seconds)))
    sys.exit(build(command, seconds))
