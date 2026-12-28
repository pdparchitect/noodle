// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation

/// What Noodle Computer does with its own agent in Windows, on the Mac and on Linux alike: reads the version it
/// brings, sends it to a Windows running an older one, and lets C: take any space after it. Each host says how a file
/// reaches Windows and how a command runs there.
public enum WindowsGuestAgent {
    /// The version of the agent whose files are in `guest`, from its source; nil when they are not there.
    public static func version(in guest: URL) -> String? {
        guard let source = try? String(contentsOf: guest.appendingPathComponent("NoodleAgent.cs"), encoding: .utf8),
              let range = source.range(of: #"const string Version = "[0-9]+""#, options: .regularExpression) else { return nil }
        return source[range].split(separator: "\"").dropFirst().first.map(String.init)
    }

    /// The agent's source and update.ps1 go to C:\noodle, and update.ps1 builds the agent, stops the running one and
    /// starts the new one; a source that does not build leaves the old one running. `upload` puts a file at a path as
    /// Windows writes it. Running update.ps1 ends the agent that ran it, so its call ends with it.
    public static func update(from guest: URL, upload: (URL, String) async throws -> Void, run: (String) async throws -> Void) async throws {
        for name in ["NoodleAgent.cs", "update.ps1"] {
            try await upload(guest.appendingPathComponent(name), #"C:\noodle\"# + name)
        }
        try? await run(#"start "" /b powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\noodle\update.ps1 <nul >nul 2>&1"#)
    }

    /// Lets C: take any space after it, as after its disk grew; what to log when it did or could not, nil otherwise.
    public static func extendSystemDrive(run: (String) async throws -> (String, Int32)) async -> String? {
        do {
            let (output, status) = try await run(WindowsDisk.extendSystemDrive)
            return status != 0 || output.contains("extended") ? "extending C: ended with \(status): \(output)" : nil
        } catch {
            return "extending C: failed: \(error.localizedDescription)"
        }
    }
}
