// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
import WinSDK
@testable import NoodleWindowsApp

/// The console programs Noodle starts, such as a harness's sign-in or version check, open no window of their own.
struct HiddenConsoleTests {
    /// Whether this test process writes its results to a console, which it lets go of below as the app has none.
    private static var reportsToConsole: Bool {
        GetFileType(GetStdHandle(STD_OUTPUT_HANDLE)) == DWORD(FILE_TYPE_CHAR)
    }

    /// Started as the app starts, with no console, a console program shares a console that has no window, where
    /// Windows would otherwise open a new console window for it.
    @Test(.enabled(if: !reportsToConsole, "It lets go of the console this test reports to"))
    func aConsoleProgramOpensNoWindow() throws {
        FreeConsole()
        HiddenConsole.attach()
        #expect(GetConsoleWindow() == nil)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#)
            + #"\System32\cmd.exe"#)
        // Waits for its input, which never comes, until it is ended.
        child.arguments = ["/d", "/q", "/k"]
        child.standardInput = Pipe()
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }
        let deadline = Date().addingTimeInterval(10)
        var attached: [DWORD] = []
        // Windows attaches the child to its console once it starts running.
        while !attached.contains(DWORD(child.processIdentifier)), Date() < deadline {
            var ids = [DWORD](repeating: 0, count: 64)
            let count = GetConsoleProcessList(&ids, DWORD(ids.count))
            attached = Array(ids.prefix(Int(count)))
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(attached.contains(DWORD(child.processIdentifier)))
        #expect(attached.contains(GetCurrentProcessId()))
        #expect(GetConsoleWindow() == nil)
    }
}
