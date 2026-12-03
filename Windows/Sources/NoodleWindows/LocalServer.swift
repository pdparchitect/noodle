import Foundation
import HubLink
import ProductIdentity
import WinSDK

/// Noodle Server on this PC, set up and kept running by the app, so one download works on its own: noodled and
/// noodlectl ship beside the app, the configuration is the one Server/README.md describes, and the person is added as
/// the server's admin and paired over loopback without ever seeing an invitation.
enum LocalServer {
    private static let log = ProductLog(.app, .lifecycle)

    /// Where Noodle Server keeps its configuration, and its data beside it, as its README has it on Windows.
    static var folder: URL {
        (ProcessInfo.processInfo.environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AppData/Local", isDirectory: true))
            .appendingPathComponent("Noodle Server", isDirectory: true)
    }

    static var configuration: URL { folder.appendingPathComponent("noodled.yaml") }

    /// The first line of a configuration the app wrote, which it may write again; one the person wrote is theirs.
    static let marker = "# Written by Noodle for Windows."

    /// Whether the app set up the server here, and so starts it: a file in the app's own folder says so, which outlasts
    /// the app as its preferences on Windows may not.
    static var isSetUp: Bool {
        get { FileManager.default.fileExists(atPath: setUpMark.path) }
        set {
            if newValue {
                try? FileManager.default.createDirectory(at: setUpMark.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: setUpMark.path, contents: Data())
            } else {
                try? FileManager.default.removeItem(at: setUpMark)
            }
        }
    }

    private static var setUpMark: URL { folder.deletingLastPathComponent().appendingPathComponent("Noodle/Runs Noodle Server") }

    /// The pairing created by Set Up Noodle on This PC. Older setups kept an empty marker and a loopback route.
    @MainActor static func owns(_ pairing: HubPairing) -> Bool {
        guard isSetUp, let hub = pairing.hub else { return false }
        if let key = try? Data(contentsOf: setUpMark), !key.isEmpty {
            return hub.key.x963 == key
        }
        return hub.deviceEndpoints.contains { $0.host == "127.0.0.1" || $0.host == "::1" }
    }

    // MARK: Programs

    /// noodled and noodlectl: beside the app, as the download has them, else where Noodle Server's README installs them.
    static var programs: (noodled: URL, noodlectl: URL)? {
        let beside = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        var folders = [beside]
        if let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"] {
            folders.append(URL(fileURLWithPath: local).appendingPathComponent("Programs/Noodle Server", isDirectory: true))
        }
        for folder in folders {
            let noodled = folder.appendingPathComponent("noodled.exe"), noodlectl = folder.appendingPathComponent("noodlectl.exe")
            if FileManager.default.fileExists(atPath: noodled.path), FileManager.default.fileExists(atPath: noodlectl.path) {
                return (noodled, noodlectl)
            }
        }
        return nil
    }

    // MARK: Harnesses

    struct Harness {
        let name: String
        let provider: String
        let path: String?
    }

    /// Claude Code and Codex, including PATH changes from installers run after Noodle opened.
    static var harnesses: [Harness] {
        let environment = ProcessInfo.processInfo.environment
        let paths = [environment["PATH"] ?? environment["Path"],
                     registeredPath(HKEY_CURRENT_USER, under: "Environment"),
                     registeredPath(HKEY_LOCAL_MACHINE, under: #"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"#)]
        let search = paths.compactMap { $0 }.flatMap { $0.split(separator: ";") }.compactMap { entry -> URL? in
            let folder = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return folder.isEmpty ? nil : URL(fileURLWithPath: folder, isDirectory: true)
        }
        let local = environment["USERPROFILE"].map {
            [URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(".local/bin", isDirectory: true)]
        } ?? []
        let folders = local + search
        func find(_ program: String) -> String? {
            folders.lazy.map { $0.appendingPathComponent(program) }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }?.path
        }
        return [Harness(name: "Claude Code", provider: "claude-code", path: find("claude.exe")),
                Harness(name: "Codex", provider: "codex", path: find("codex.exe"))]
    }

    /// Windows normally gives an app a snapshot of PATH at launch. Read installer updates from the registry.
    private static func registeredPath(_ hive: HKEY?, under subkey: String) -> String? {
        let key = subkey.wide, name = "Path".wide
        let types = DWORD(RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ)
        var size: DWORD = 0
        guard RegGetValueW(hive, key, name, types, nil, nil, &size) == ERROR_SUCCESS, size > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(size) / MemoryLayout<WCHAR>.stride)
        return buffer.withUnsafeMutableBufferPointer { value in
            guard RegGetValueW(hive, key, name, types, nil, value.baseAddress, &size) == ERROR_SUCCESS else { return nil }
            return String(decoding: value.prefix { $0 != 0 }, as: UTF16.self)
        }
    }

    /// The configuration the app writes: this PC's name, the harnesses found, and the Default plan lending them.
    private static func generatedConfiguration() -> String {
        let found = harnesses.filter { $0.path != nil }
        let name = (ProcessInfo.processInfo.environment["COMPUTERNAME"] ?? "This PC").replacingOccurrences(of: "\"", with: "")
        var lines = [marker, "# Noodle sets it up and finds harnesses again from Settings; to manage it yourself, delete this line.",
                     "name: \"\(name)\""]
        if !found.isEmpty {
            lines.append("harnesses:")
            for harness in found { lines.append("  \(harness.provider): '\(harness.path!.replacingOccurrences(of: "'", with: "''"))'") }
            lines += ["plans:", "  Default:", "    harnesses: [\(found.map(\.provider).joined(separator: ", "))]"]
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func refreshHarnesses() async throws {
        guard let programs else { throw ServerError("Noodle Server is not beside Noodle. Download Noodle again.") }
        let previous = try String(contentsOf: configuration, encoding: .utf8)
        guard previous.hasPrefix(marker) else { throw ServerError("This Server's configuration is managed outside Noodle.") }
        let updated = generatedConfiguration()
        if previous != updated {
            let stopped = await run(programs.noodlectl, ["--config", configuration.path, "stop", "--json"])
            guard stopped.status == 0 || stopped.status == 69 else {
                throw ServerError(problem(stopped.output) ?? "Noodle could not stop its local Server.")
            }
            do {
                guard try String(contentsOf: configuration, encoding: .utf8) == previous else {
                    throw ServerError("The Server configuration changed while Noodle was checking for harnesses.")
                }
                try updated.write(to: configuration, atomically: true, encoding: .utf8)
            } catch {
                try? await ensureRunning()
                throw error
            }
        }
        try await ensureRunning()
    }

    /// Whether the configuration is the app's own, which Find Harnesses may write again.
    static var isAppsConfiguration: Bool {
        (try? String(contentsOf: configuration, encoding: .utf8))?.hasPrefix(marker) == true
    }

    // MARK: Running

    /// Whether noodled answers: noodlectl says so, with its own status for a server that is not running.
    static func isRunning() async -> Bool {
        guard let programs else { return false }
        return await run(programs.noodlectl, ["user", "list", "--json"]).status != 69
    }

    /// Starts noodled with no window, writing what it says to noodled.log beside its configuration. It keeps running
    /// when the app quits, so bots keep working, as a Mac's Hub stays in the menu bar.
    static func start() throws {
        guard let programs else { throw ServerError("Noodle Server is not beside Noodle. Download Noodle again.") }
        let output = folder.appendingPathComponent("noodled.log")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try launch(programs.noodled, ["run"], output: output, wait: false)
        log.notice("Started Noodle Server on this PC")
    }

    /// Starts noodled unless it answers already, then waits until it does.
    static func ensureRunning(timeout: TimeInterval = 30) async throws {
        if await isRunning() { return }
        try start()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(500))
            if await isRunning() { return }
        }
        throw ServerError("Noodle Server did not start. What it said is in \(folder.appendingPathComponent("noodled.log").path).")
    }

    // MARK: Setting up

    /// Sets the server up for the person on this PC and joins it: writes its configuration unless the person keeps
    /// one, starts it, adds the Windows user as its admin, and pairs this PC over loopback.
    static func setUp(joining hubs: HubSource) async throws {
        guard let programs else { throw ServerError("Noodle Server is not beside Noodle. Download Noodle again.") }
        if !FileManager.default.fileExists(atPath: configuration.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try generatedConfiguration().write(to: configuration, atomically: true, encoding: .utf8)
        }
        if !isSetUp { isSetUp = true }
        try await ensureRunning()
        let person = ProcessInfo.processInfo.environment["USERNAME"].flatMap { $0.isEmpty ? nil : $0 } ?? "Me"
        let added = await run(programs.noodlectl, ["user", "add", person, "--admin", "--json"])
        guard added.status == 0 else { throw ServerError(problem(added.output) ?? "Noodle Server did not add you.") }
        let invited = await run(programs.noodlectl, ["user", "invite", person, "--json"])
        guard invited.status == 0, let link = (try? JSONSerialization.jsonObject(with: Data(invited.output.utf8)) as? [String: Any])?["link"] as? String
        else { throw ServerError(problem(invited.output) ?? "Noodle Server made no invitation.") }
        let hubKey = try LinkInvitation(text: link).hubKey.x963
        if let error = await hubs.join(link) { throw ServerError(error) }
        try hubKey.write(to: setUpMark, options: .atomic)
        setStartsAtSignIn(true)
    }

    /// The error a noodlectl --json answer carries, if it does.
    private static func problem(_ output: String) -> String? {
        output.split(separator: "\n").lazy.compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["error"] as? String
        }.first
    }

    // MARK: At sign-in

    private static let runKey = #"Software\Microsoft\Windows\CurrentVersion\Run"#
    private static let runValue = "Noodle Server"

    /// Whether Windows starts the server when the person signs in: the app, started to start it and leave.
    static var startsAtSignIn: Bool {
        var size: DWORD = 0
        return RegGetValueW(HKEY_CURRENT_USER, runKey.wide, runValue.wide, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == ERROR_SUCCESS
    }

    static func setStartsAtSignIn(_ on: Bool) {
        var key: HKEY?
        guard RegOpenKeyExW(HKEY_CURRENT_USER, runKey.wide, 0, DWORD(KEY_SET_VALUE), &key) == ERROR_SUCCESS, let key else { return }
        defer { RegCloseKey(key) }
        if on {
            let command = "\"\(CommandLine.arguments[0])\" --start-server".wide
            _ = command.withUnsafeBytes { bytes in
                RegSetValueExW(key, runValue.wide, 0, DWORD(REG_SZ), bytes.baseAddress?.assumingMemoryBound(to: BYTE.self), DWORD(bytes.count))
            }
        } else {
            _ = RegDeleteValueW(key, runValue.wide)
        }
    }

    // MARK: Processes

    /// Runs noodlectl with no window and gives back its status and what it wrote.
    static func run(_ program: URL, _ arguments: [String]) async -> (status: Int32, output: String) {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("noodlectl-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: output) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return await Task.detached {
            do {
                let status = try launch(program, arguments, output: output, wait: true)
                return (status, (try? String(contentsOf: output, encoding: .utf8)) ?? "")
            } catch {
                return (-1, "\(error)")
            }
        }.value
    }

    /// CreateProcess with no console window, its output and errors going to a file; waits for it when asked.
    @discardableResult
    private static func launch(_ program: URL, _ arguments: [String], output: URL, wait: Bool) throws -> Int32 {
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil,
                                           bInheritHandle: true)
        let file = output.withUnsafeFileSystemRepresentation { path in
            String(cString: path!).wide.withUnsafeBufferPointer {
                CreateFileW($0.baseAddress, DWORD(FILE_APPEND_DATA), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), &security,
                            DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
        }
        guard let file, file != INVALID_HANDLE_VALUE else { throw ServerError("Noodle could not write \(output.path).") }
        defer { CloseHandle(file) }
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        startup.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.hStdOutput = file
        startup.hStdError = file
        var info = PROCESS_INFORMATION()
        let path = program.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        var command = ([path] + arguments).map { "\"" + $0.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }.joined(separator: " ").wide
        let folder = folder.withUnsafeFileSystemRepresentation { String(cString: $0!) }.wide
        guard CreateProcessW(nil, &command, nil, nil, true, DWORD(CREATE_NO_WINDOW), nil, folder, &startup, &info) else {
            throw ServerError("Noodle could not start \(program.lastPathComponent) (\(GetLastError())).")
        }
        defer {
            CloseHandle(info.hThread)
            CloseHandle(info.hProcess)
        }
        guard wait else { return 0 }
        WaitForSingleObject(info.hProcess, INFINITE)
        var status: DWORD = 0
        GetExitCodeProcess(info.hProcess, &status)
        return Int32(bitPattern: status)
    }

    struct ServerError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
