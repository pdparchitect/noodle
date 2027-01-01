// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing

/// Keep both compiler streams inherited so even a recovered failure is visible in CI.
func compileStandIn(_ source: URL, to program: URL, arguments: [String] = []) async throws {
    func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }
    let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
    let compiler = try #require([#"\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#, #"\Microsoft.NET\Framework\v4.0.30319\csc.exe"#]
        .map { system + $0 }.first { FileManager.default.fileExists(atPath: $0) }, "Windows has .NET's C# compiler")
    for attempt in 1...2 {
        try Task.checkCancellation()
        let csc = Process()
        csc.executableURL = URL(fileURLWithPath: compiler)
        csc.arguments = ["/nologo", "/out:" + native(program), native(source)] + arguments
        try csc.run()
        await csc.ended()
        let status = csc.terminationStatus
        let produced = FileManager.default.fileExists(atPath: program.path)
        if status == 0 && produced { return }
        let reason = "csc.exe building \(program.lastPathComponent) (attempt \(attempt)/2) exited \(status), output exists: \(produced)"
        if attempt == 2 {
            print(reason)
            try #require(status == 0 && produced, "\(reason)")
        }
        print(reason + ". Retrying once.")
        if produced { try FileManager.default.removeItem(at: program) }
    }
}
