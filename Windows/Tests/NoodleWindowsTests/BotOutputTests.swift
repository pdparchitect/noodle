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

    /// Swift's Foundation on Windows starts each process inheriting every inheritable handle, so one started just
    /// as a bot starts can hold the bot's output open long after the bot ended. A bot is reported ended soon after it
    /// and everything it started end, with all it printed, though another program still holds its output: here the
    /// test, with a copy of the bot's end of it. The stand-in is built by .NET's own C# compiler, which Windows has.
    @Test func aBotEndsThoughAnotherProgramHoldsItsOutput() async throws {
        defer { cleanUp() }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let compiler = try #require([#"\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#, #"\Microsoft.NET\Framework\v4.0.30319\csc.exe"#]
            .map { system + $0 }.first { FileManager.default.fileExists(atPath: $0) }, "Windows has .NET's C# compiler")
        let install = folder.appendingPathComponent("Install", isDirectory: true)
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("bot.cs"), program = install.appendingPathComponent("bot.exe")
        // Prints its lines, then its end of the output on standard error, then ends once told to.
        try Data("""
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
        """.utf8).write(to: source)
        let csc = Process()
        csc.executableURL = URL(fileURLWithPath: compiler)
        csc.arguments = ["/nologo", "/out:" + Self.native(program), Self.native(source)]
        csc.standardOutput = FileHandle.nullDevice
        try csc.run()
        await csc.ended()
        #expect(csc.terminationStatus == 0)

        let workspace = folder.appendingPathComponent("Bot/workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let sandbox = RestrictedTokenSandbox(messenger: nil)
        let plan = try sandbox.launch(policy: HarnessSandbox.policy(workspace: workspace, program: program, messenger: nil),
                                      program: program, command: [],
                                      environment: try sandbox.environment(provider: .claudeCode, workspace: workspace))
        var output = Data(), errors = Data(), closed = 0, status: Int32?
        let launcher = WindowsHarnessLauncher()
        let pid = try launcher.run(plan, received: { data, isError in
            if isError { errors.append(data) } else { output.append(data) }
        }, closed: { closed += 1 }, exited: { status = $0 })

        var value: UInt64?
        for _ in 0..<200 where value == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            value = String(decoding: errors, as: UTF8.self).split(separator: "\n").first { $0.hasPrefix("handle ") }
                .flatMap { UInt64($0.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let handle = try #require(value, "The stand-in said which handle its output is")
        let bot = try #require(OpenProcess(DWORD(PROCESS_DUP_HANDLE), false, DWORD(bitPattern: pid)), "The stand-in still runs")
        defer { CloseHandle(bot) }
        var copy: HANDLE?
        #expect(DuplicateHandle(bot, HANDLE(bitPattern: UInt(handle)), GetCurrentProcess(), &copy, 0, false,
                                DWORD(DUPLICATE_SAME_ACCESS)))
        defer { if let copy { CloseHandle(copy) } }

        let begun = Date()
        launcher.write(Data("go\n".utf8))
        while (closed < 2 || status == nil) && Date().timeIntervalSince(begun) < 10 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let waited = Date().timeIntervalSince(begun)
        #expect(closed == 2 && status == 3, "The bot was reported ended though another program holds its output")
        #expect(waited < 3, "The bot was reported ended within 3 seconds, not after \(waited)")
        let expected = (0..<2000).map { "line \($0)\r\n" }.joined()
        #expect(String(decoding: output, as: UTF8.self) == expected, "Everything the bot printed arrived")
    }
}
