// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import Testing

/// Codex on this PC is asked about a copy of its login, as on every host. Windows bots hold the refresh token, so the
/// copy does too, and Codex renews the login on it when it falls due: the renewal must not be lost with the copy.
@MainActor
struct CodexLoginTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

    /// A stand-in Codex renews the login while it answers, as Codex does once the login is due: the login keeps the
    /// renewal, whose refresh token is now the only one that works. The stand-in is built by .NET's own C# compiler.
    @Test func whatCodexRenewsWhileItIsAskedStaysInTheLogin() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let compiler = try #require([#"\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#, #"\Microsoft.NET\Framework\v4.0.30319\csc.exe"#]
            .map { system + $0 }.first { FileManager.default.fileExists(atPath: $0) }, "Windows has .NET's C# compiler")
        let renewed = #"{"tokens":{"access_token":"new","refresh_token":"next","id_token":"i"}}"#
        let source = folder.appendingPathComponent("codex.cs"), program = folder.appendingPathComponent("codex.exe")
        try Data("""
        using System; using System.IO; using System.Text.RegularExpressions;
        class Codex { static int Main(string[] arguments) {
            string home = Environment.GetEnvironmentVariable("CODEX_HOME"), line;
            while ((line = Console.ReadLine()) != null) {
                Match id = Regex.Match(line, "\\"id\\"\\\\s*:\\\\s*(\\\\d+)");
                if (!id.Success) continue;
                string result = "{}";
                if (id.Groups[1].Value == "2") {
                    File.WriteAllText(Path.Combine(home, "auth.json"), "\(renewed.replacingOccurrences(of: "\"", with: "\\\""))");
                    result = "{\\"account\\":{\\"type\\":\\"chatgpt\\",\\"email\\":\\"ada@example.com\\"}}";
                }
                Console.WriteLine("{\\"id\\":" + id.Groups[1].Value + ",\\"result\\":" + result + "}");
                Console.Out.Flush();
            }
            return 0;
        } }
        """.utf8).write(to: source)
        let csc = Process()
        csc.executableURL = URL(fileURLWithPath: compiler)
        csc.arguments = ["/nologo", "/out:" + Self.native(program), Self.native(source)]
        try csc.run()
        await csc.ended()
        try #require(csc.terminationStatus == 0)

        let profiles = HarnessProfileStore(root: folder.appendingPathComponent("Workspace", isDirectory: true))
        let login = try profiles.defaultProfile(.codex)
        let auth = profiles.accountHome(login).appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: profiles.accountHome(login), withIntermediateDirectories: true)
        try Data(#"{"tokens":{"access_token":"old","refresh_token":"spent-by-renewing","id_token":"i"}}"#.utf8).write(to: auth)
        let reading = await HarnessLoginReading.read(.codex, loginHome: profiles.loginHome(login), storageRoot: folder,
                                                     program: program.path,
                                                     environment: profiles.environment(login, over: ProcessInfo.processInfo.environment))
        #expect(reading.signedIn == true)
        #expect(try String(contentsOf: auth, encoding: .utf8) == renewed)
    }
}
