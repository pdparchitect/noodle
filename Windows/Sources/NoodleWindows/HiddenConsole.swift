// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import WinSDK

/// A console without a window for the console programs Noodle starts, as a harness's sign-in, version check or
/// installer. Noodle is a window app with no console, and Foundation's Process starts a program with no way to hide
/// its console, so Windows would open a console window for each of them. They share this one instead, unseen, as a
/// Mac starts them out of sight.
enum HiddenConsole {
    /// Attaches Noodle to a new console that has no window. A process that has a console already, as a debug build
    /// started from a terminal, keeps it.
    static func attach() {
        var id: DWORD = 0
        guard GetConsoleProcessList(&id, 1) == 0 else { return }
        // Windows makes the console for a program started without a window and with none of its own to share, so one
        // is started, waiting on that console's input, for Noodle to attach to, then ended: the console stays while
        // Noodle is attached.
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        var command = Array(#""\#(system)\System32\cmd.exe" /d /q /k"#.utf16) + [0]
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var host = PROCESS_INFORMATION()
        guard CreateProcessW(nil, &command, nil, nil, false, DWORD(CREATE_NO_WINDOW), nil, nil, &startup, &host) else {
            NoodleApp.log.warning("Noodle could not make a console without a window (\(GetLastError()))")
            return
        }
        defer {
            TerminateProcess(host.hProcess, 0)
            CloseHandle(host.hThread)
            CloseHandle(host.hProcess)
        }
        // Noodle's own output stays where it goes.
        let streams = [STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE].map { ($0, GetStdHandle($0)) }
        defer { for (stream, handle) in streams { SetStdHandle(stream, handle) } }
        // Its console exists only once it has started running. A second at most, and not once it has ended, as a
        // policy may end it at once: then Noodle goes on without, and its programs' consoles show as before.
        // Timed by the clock: a hundred 10 ms sleeps take about two seconds, as Windows wakes a sleeper every 15.6 ms.
        let deadline = GetTickCount64() + 1_000
        var problem: DWORD = 0
        while !AttachConsole(host.dwProcessId) {
            problem = GetLastError()
            // WAIT_OBJECT_0: it has ended. Otherwise this waits 10 ms, or until it ends.
            guard WaitForSingleObject(host.hProcess, 10) != 0, GetTickCount64() < deadline else {
                NoodleApp.log.warning("Noodle could not attach to a console without a window (\(problem)); console programs it starts will show a window")
                return
            }
        }
        // Control-C or Control-Break sent to the console ends the programs in it, never Noodle.
        SetConsoleCtrlHandler({ _ in true }, true)
    }
}
