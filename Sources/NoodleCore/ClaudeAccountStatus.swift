// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The account check shared by the Mac's Agent Host and Noodle Server. Claude Code's status command can report a
/// saved sign-in whose access token has expired, so the inspected copy's expiry must agree with it too.
public enum ClaudeAccountStatus {
    /// `environment` points Claude Code at the login, as the host runs it there.
    public static func read(executable: URL, environment: [String: String]) throws -> (loggedIn: Bool, email: String?) {
        // Inspect the credential before starting the CLI, which may change its disposable copy while answering.
        if let directory = environment["CLAUDE_CONFIG_DIR"],
           let files = try? WorkspaceMailbox(workspace: URL(fileURLWithPath: directory), path: ""),
           let login = try? files.read(".credentials.json", limit: 1_048_576),
           ClaudeLoginRefresh.isExpired(login) {
            return (false, nil)
        }
        let process = Process(), output = Pipe()
        BrowserlessLaunch.configure(process, executable: executable, arguments: ["auth", "status", "--json"])
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = environment
        try process.run()
        // Read before waiting: an answer larger than the pipe holds would otherwise keep it from ending.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = object["loggedIn"] as? Bool else {
            throw HarnessSetupError("Claude Code returned an unsupported account response.")
        }
        return (loggedIn, loggedIn ? HarnessAccountName.from(object["email"]) : nil)
    }
}
