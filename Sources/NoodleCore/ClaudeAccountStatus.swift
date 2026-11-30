import Foundation

/// Whether Claude Code's login works and whose it is, as `claude auth status --json` says: what Noodle's Agent Host
/// on the Mac and Noodle Server both ask, never a look for the login's files, which an expired login keeps.
public enum ClaudeAccountStatus {
    /// `environment` points Claude Code at the login, as the host runs it there.
    public static func read(executable: URL, environment: [String: String]) throws -> (loggedIn: Bool, email: String?) {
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
