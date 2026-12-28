// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
@testable import NoodleHarnessExecution
import Testing
import WinSDK

/// What a bot's harness prints, read on Windows, where another program can keep the bot's output open after it ended.
@MainActor
struct BotOutputTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("bot-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private static func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

    /// Builds a stand-in harness from C# with .NET's own C# compiler, which Windows has.
    private func standIn(_ code: String) async throws -> URL {
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let compiler = try #require([#"\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#, #"\Microsoft.NET\Framework\v4.0.30319\csc.exe"#]
            .map { system + $0 }.first { FileManager.default.fileExists(atPath: $0) }, "Windows has .NET's C# compiler")
        let install = folder.appendingPathComponent("Install", isDirectory: true)
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("bot.cs"), program = install.appendingPathComponent("bot.exe")
        try Data(code.utf8).write(to: source)
        let csc = Process()
        csc.executableURL = URL(fileURLWithPath: compiler)
        csc.arguments = ["/nologo", "/out:" + Self.native(program), Self.native(source)]
        csc.standardOutput = FileHandle.nullDevice
        try csc.run()
        await csc.ended()
        #expect(csc.terminationStatus == 0)
        return program
    }

    /// The launch of `program` in a sandbox of its own, with a workspace named `name`.
    private func plan(_ program: URL, _ name: String = "Bot") throws -> HarnessLaunchPlan {
        let workspace = folder.appendingPathComponent("\(name)/workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let sandbox = RestrictedTokenSandbox(messenger: nil)
        return try sandbox.launch(policy: HarnessSandbox.policy(workspace: workspace, program: program, messenger: nil),
                                  program: program, command: [],
                                  environment: try sandbox.environment(provider: .claudeCode, workspace: workspace))
    }

    /// The number the stand-in printed on standard error after `prefix`, waited for up to ten seconds.
    private func printed(_ prefix: String, in errors: () -> Data) async throws -> UInt64? {
        for _ in 0..<200 {
            if let value = String(decoding: errors(), as: UTF8.self).split(separator: "\n").first(where: { $0.hasPrefix(prefix) })
                .flatMap({ UInt64($0.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                return value
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return nil
    }

    /// A copy, in this process, of handle `value` of process `pid`.
    private func duplicate(_ value: UInt64, from pid: Int32) throws -> HANDLE? {
        let bot = try #require(OpenProcess(DWORD(PROCESS_DUP_HANDLE), false, DWORD(bitPattern: pid)), "The stand-in still runs")
        defer { CloseHandle(bot) }
        var copy: HANDLE?
        #expect(DuplicateHandle(bot, HANDLE(bitPattern: UInt(value)), GetCurrentProcess(), &copy, 0, false,
                                DWORD(DUPLICATE_SAME_ACCESS)))
        return copy
    }

    /// Swift's Foundation on Windows starts each process inheriting every inheritable handle, so one started just
    /// as a bot starts can hold the bot's output open long after the bot ended. A bot is reported ended soon after it
    /// and everything it started end, with all it printed, though another program still holds its output: here the
    /// test, with a copy of the bot's end of it. The stand-in is built by .NET's own C# compiler, which Windows has.
    @Test func aBotEndsThoughAnotherProgramHoldsItsOutput() async throws {
        defer { cleanUp() }
        // Prints its lines, then its end of the output on standard error, then ends once told to.
        let program = try await standIn("""
        using System; using System.Runtime.InteropServices;
        class Bot {
            [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int which);
            static int Main() {
                for (int line = 0; line < 2000; line++) Console.Out.WriteLine("line " + line);
                Console.Out.Flush();
                Console.Error.WriteLine("handle " + GetStdHandle(-11).ToInt64());
                Console.Error.Flush();
                Console.In.ReadLine();
                return 3;
            }
        }
        """)
        var output = Data(), errors = Data(), closed = 0, status: Int32?
        let launcher = WindowsHarnessLauncher()
        let pid = try launcher.run(try plan(program), received: { data, isError in
            if isError { errors.append(data) } else { output.append(data) }
        }, closed: { closed += 1 }, exited: { status = $0 })

        let handle = try #require(try await printed("handle ", in: { errors }), "The stand-in said which handle its output is")
        let copy = try duplicate(handle, from: pid)
        defer { if let copy { CloseHandle(copy) } }

        let begun = Date()
        launcher.write(Data("go\n".utf8))
        while (closed < 2 || status == nil) && Date().timeIntervalSince(begun) < 10 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let waited = Date().timeIntervalSince(begun)
        #expect(closed == 2 && status == 3, "The bot was reported ended though another program holds its output")
        #expect(waited < 5, "The bot was reported ended within 5 seconds, not after \(waited)")
        let expected = (0..<2000).map { "line \($0)\r\n" }.joined()
        #expect(String(decoding: output, as: UTF8.self) == expected, "Everything the bot printed arrived")
    }

    /// Says which handle its input is, then ends once it reads a line.
    private static let endsWhenTold = """
    using System; using System.Runtime.InteropServices;
    class Bot {
        [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int which);
        static int Main() {
            Console.Error.WriteLine("input " + GetStdHandle(-10).ToInt64());
            Console.Error.Flush();
            Console.In.ReadLine();
            return 3;
        }
    }
    """

    /// A bot that ends by itself has its input closed, as one that is told to end does.
    @Test func aBotThatEndsByItselfHasItsInputClosed() async throws {
        defer { cleanUp() }
        let program = try await standIn(Self.endsWhenTold)
        var errors = Data(), status: Int32?
        let launcher = WindowsHarnessLauncher()
        let pid = try launcher.run(try plan(program), received: { data, isError in if isError { errors.append(data) } },
                                   closed: {}, exited: { status = $0 })
        let handle = try #require(try await printed("input ", in: { errors }), "The stand-in said which handle its input is")
        // The test's copy of the stand-in's end of its input, which reports a broken pipe once Noodle closed its end.
        let input = try #require(try duplicate(handle, from: pid), "The test has a copy of the stand-in's input")
        defer { CloseHandle(input) }

        launcher.write(Data("go\n".utf8))
        let begun = Date()
        while status == nil && Date().timeIntervalSince(begun) < 10 { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(status == 3, "The stand-in ended by itself")
        var broken = false
        while !broken && Date().timeIntervalSince(begun) < 13 {
            var available: DWORD = 0
            broken = !PeekNamedPipe(input, nil, 0, nil, &available, nil) && GetLastError() == DWORD(ERROR_BROKEN_PIPE)
            if !broken { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        #expect(broken, "Noodle closed its end of the input of a bot that ended by itself")
    }

    /// Once a bot ended by itself, ending it, even as it is reported ended, does nothing: in particular it can't end
    /// another bot, whose job may have been given the ended bot's old job's handle.
    @Test func endingABotThatEndedByItselfDoesNothing() async throws {
        defer { cleanUp() }
        let program = try await standIn(Self.endsWhenTold)
        var errors = Data(), status: Int32?, otherStatus: Int32?, heldOnExit: Bool?, otherPid: Int32?
        let launcher = WindowsHarnessLauncher(), other = WindowsHarnessLauncher()
        let otherPlan = try plan(program, "Other")
        _ = try launcher.run(try plan(program), received: { data, isError in if isError { errors.append(data) } },
                             closed: {}, exited: { code in
            heldOnExit = launcher.holdsChild
            // Another bot starting just then, as its job may be given the ended bot's old job's handle.
            otherPid = try? other.run(otherPlan, received: { _, _ in }, closed: {}, exited: { otherStatus = $0 })
            launcher.terminate()
            launcher.kill()
            status = code
        })
        _ = try #require(try await printed("input ", in: { errors }), "The stand-in started")
        launcher.write(Data("go\n".utf8))
        let begun = Date()
        while status == nil && Date().timeIntervalSince(begun) < 10 { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(status == 3, "The stand-in ended by itself")
        #expect(heldOnExit == false, "The launcher let go of the bot's handles before reporting it ended")
        #expect(!launcher.holdsChild)

        let pid = try #require(otherPid, "The other stand-in started")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let process = OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(bitPattern: pid))
        defer { if let process { CloseHandle(process) } }
        #expect(otherStatus == nil && process.map { WaitForSingleObject($0, 0) } == DWORD(WAIT_TIMEOUT),
                "The other stand-in still runs, not ended as \(otherStatus.map { "\($0)" } ?? "-")")
        other.kill()
        while otherStatus == nil && Date().timeIntervalSince(begun) < 20 { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(otherStatus == 137, "The other stand-in was ended when told to")
    }
}
