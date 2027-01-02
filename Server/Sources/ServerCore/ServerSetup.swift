// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif
import Foundation
import HubWire
import NoodleCore
import NoodleHarnessExecution

/// Who `noodled setup` talks to: it says what it does and asks before doing anything.
public protocol SetupConversation {
    func say(_ text: String)
    /// The answer, or `default` when none is given.
    func ask(_ question: String, default: String?) -> String
    func confirm(_ question: String, default: Bool) -> Bool
}

/// What `noodled setup` does to the machine and learns about it.
public protocol SetupSystem {
    /// Runs `command`, showing its output, and returns how it ended.
    func run(_ command: [String], interactive: Bool) -> Int32
    /// Where a program is, if it is installed.
    func program(_ name: String) -> String?
    /// Where noodled, as the service, finds a harness itself, so the file need not say.
    func noodledFinds(_ provider: HarnessProvider) -> String?
    /// Whether `path` is a program that can be run.
    func isProgram(_ path: String) -> Bool
    func hasPackage(_ name: String) -> Bool
    func hasUser(_ name: String) -> Bool
    /// Why bubblewrap cannot make a bot's sandbox here, or nil.
    func sandboxProblem() -> String?
    /// Only the installed daemon, running as the service account, knows whether it needs the profile.
    func shouldProbeInstalledSandbox(_ installed: URL) -> Bool
    func hostName() -> String
    /// The program the service runs at this moment, also once its file is replaced; nil when it does not run.
    func runningServer() -> String?
    /// What a server's program says of its version and build, asked as the service's account; nil when it says nothing.
    func version(of program: String) -> String?
    /// Waits for the server to answer on its socket after starting.
    func waitForServer(_ socket: URL) -> Bool
}

/// Where setup puts things: the file, the service, and noodled itself.
public struct SetupPaths: Sendable {
    public var configuration: URL
    public var service: URL
    /// Where the service runs noodled from.
    public var installed: URL
    /// The noodled running setup, which may be in a download's folder.
    public var running: URL
    var profile = URL(fileURLWithPath: "/etc/apparmor.d/noodled")

    public init(configuration: URL, service: URL, installed: URL, running: URL) {
        self.configuration = configuration
        self.service = service
        self.installed = installed
        self.running = running
    }

    public static func standard(running: URL) -> SetupPaths {
        SetupPaths(configuration: URL(fileURLWithPath: "/etc/noodled/noodled.yaml"),
                   service: URL(fileURLWithPath: "/etc/systemd/system/noodled.service"),
                   installed: URL(fileURLWithPath: "/usr/local/bin/noodled"), running: running)
    }
}

/// The service noodled runs as. The download carries the same file, which a test keeps identical.
public enum ServerService {
    #if os(Linux)
    // The packaged file, embedded like the service unit. Never load policy from a writable download folder.
    static let profile = """
    abi <abi/4.0>,
    include <tunables/global>

    profile noodled /usr/local/bin/noodled flags=(unconfined) {
      userns,
    }

    """
    public static let profileNeeded: Int32 = 78
    public static let probeReportedFailure: Int32 = 65
    #endif

    /// Where the system service keeps its data and answers noodlectl, as systemd makes them for it.
    public static let data = "/var/lib/noodled"
    public static let socket = "/run/noodled/noodled.sock"
    public static let unit = """
    [Unit]
    Description=Noodle Server
    Documentation=https://github.com/pdparchitect/noodle/blob/main/Server/README.md
    Wants=network-online.target
    After=network-online.target

    [Service]
    User=noodled
    Group=noodled
    ExecStart=/usr/local/bin/noodled run --config /etc/noodled/noodled.yaml
    Restart=on-failure
    RestartSec=5
    # The data folder, kept for noodled alone.
    StateDirectory=noodled
    StateDirectoryMode=0700
    # Where noodlectl reaches it, kept for noodled alone.
    RuntimeDirectory=noodled
    RuntimeDirectoryMode=0700
    UMask=0077
    # Optional: supplied from systemd’s credential store; absent keys disable tool sign-in.
    LoadCredential=noodle-tool-key
    NoNewPrivileges=yes
    # Lets noodled hold its bots to the limits in its file, in groups of their own.
    Delegate=memory pids
    PrivateTmp=yes
    ProtectSystem=full

    [Install]
    WantedBy=multi-user.target

    """
}

public struct SetupError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// `noodled setup`: what the README's manual route does, asked for step by step. It checks the machine,
/// writes the file or keeps the one there, installs the account, folder and service, signs in, starts
/// the server and prints an invitation for its admin. Nothing is installed without a yes.
public struct ServerSetup {
    let conversation: any SetupConversation
    let system: any SetupSystem
    let paths: SetupPaths
    let now: Date

    public init(conversation: any SetupConversation, system: any SetupSystem, paths: SetupPaths, now: Date = Date()) {
        self.conversation = conversation
        self.system = system
        self.paths = paths
        self.now = now
    }

    /// Each harness setup can install, with the npm package it comes in.
    private static let installable: [(provider: HarnessProvider, program: String, package: String)] = [
        (.claudeCode, "claude", "@anthropic-ai/claude-code"),
        (.codex, "codex", "@openai/codex"),
    ]

    public func run() throws {
        try checkMachine()
        let (configuration, admin, alerts) = try configure()
        try install(configuration)
        #if os(Linux)
        if system.shouldProbeInstalledSandbox(paths.installed) {
            let probe = Self.asService + [paths.installed.path, "--probe-sandbox"]
            switch system.run(probe, interactive: false) {
            case 0, ServerService.probeReportedFailure: break
            case ServerService.profileNeeded: installProfile()
            case let status:
                conversation.say("Could not check the installed sandbox (probe exit \(status)). Check the service log after startup.")
            }
        }
        #endif
        signIn(configuration)
        guard try start(new: admin != nil, configuration) else { return }
        try welcome(admin: admin, alerts: alerts)
    }

    // MARK: The machine

    /// The package manager this machine has: how setup installs with it without asking, and how a person would.
    private var manager: (installs: [String], byHand: String)? {
        if system.program("apt-get") != nil { return (["apt-get", "install", "-y"], "sudo apt-get install") }
        if system.program("dnf") != nil { return (["dnf", "install", "-y"], "sudo dnf install") }
        if system.program("zypper") != nil { return (["zypper", "--non-interactive", "install"], "sudo zypper install") }
        if system.program("pacman") != nil { return (["pacman", "-S", "--needed", "--noconfirm"], "sudo pacman -S") }
        return nil
    }

    private func checkMachine() throws {
        if !system.hasPackage("bubblewrap") {
            guard let manager,
                  conversation.confirm("Noodle Server keeps each bot in a sandbox made by bubblewrap. Install bubblewrap?", default: true) else {
                throw SetupError("Noodle Server needs bubblewrap. Install it with"
                                 + (manager.map { ": \($0.byHand) bubblewrap" } ?? " your distribution's packages."))
            }
            try runOrFail(manager.installs + ["bubblewrap"])
        }
        if let problem = system.sandboxProblem() { throw SetupError(problem) }
    }

    // MARK: The file

    /// The file, and the admin's name when this run wrote it.
    private func configure() throws -> (ServerConfiguration, admin: String?, alerts: Bool) {
        let file = paths.configuration
        if FileManager.default.fileExists(atPath: file.path) {
            conversation.say("\(file.path) is already there.")
            let answer = conversation.ask("Keep it, or start over with a new one? (keep/start over)", default: "keep")
            if !answer.lowercased().hasPrefix("start") {
                let configuration = try ServerConfiguration(contentsOf: file)
                let problems = configuration.problems(isProgram: system.isProgram)
                guard problems.isEmpty else {
                    throw SetupError("\(file.path) has problems to fix first:\n" + problems.map { "  \($0)" }.joined(separator: "\n"))
                }
                return (configuration, nil, false)
            }
            let aside = file.deletingLastPathComponent().appendingPathComponent("noodled.yaml.\(Self.stamp(now))")
            try FileManager.default.moveItem(at: file, to: aside)
            conversation.say("The old file is now \(aside.path).")
        }

        let name = conversation.ask("What should devices call this server?", default: system.hostName())
        let interface = conversation.ask("Which interface or IP should accept devices? Use all for every interface, or 127.0.0.1 for this machine only.", default: "127.0.0.1")
        let address = conversation.ask("How do devices away from this network reach it, such as a domain name? Leave it empty for none.",
                                       default: "")
        var harnesses: [(HarnessProvider, String?)] = []
        // Where noodled finds a harness itself, the file leaves the path out, so it is found again wherever it goes.
        func found(_ provider: HarnessProvider, at path: String) -> (HarnessProvider, String?) {
            (provider, system.noodledFinds(provider) == path ? nil : path)
        }
        var hasNode = system.program("npm") != nil
        for harness in Self.installable {
            if let path = system.program(harness.program) {
                conversation.say("Found \(harness.provider.displayName) at \(path).")
                harnesses.append(found(harness.provider, at: path))
                continue
            }
            guard conversation.confirm("Install \(harness.provider.displayName)\(hasNode ? "" : ", with Node.js")?", default: true) else { continue }
            if !hasNode {
                guard let manager else {
                    throw SetupError("Install Node.js and npm with your distribution's packages, then run setup again.")
                }
                try runOrFail(manager.installs + ["nodejs", "npm"])
                hasNode = true
            }
            try runOrFail(["npm", "install", "-g", harness.package])
            guard let path = system.program(harness.program) else {
                throw SetupError("\(harness.provider.displayName) was installed, but \(harness.program) is not where noodled can find it.")
            }
            harnesses.append(found(harness.provider, at: path))
        }
        guard !harnesses.isEmpty else {
            throw SetupError("Noodle Server needs Claude Code or Codex. Install either, then run noodled setup again.")
        }
        var admin = ""
        while admin.isEmpty {
            admin = conversation.ask("Your name, as the server's admin:", default: nil).trimmingCharacters(in: .whitespaces)
        }

        #if os(Linux)
        let callPush = harnesses.contains { $0.0 == .codex } && conversation.confirm(
            "Wake sleeping phones for calls through Noodle Push, which sees the server address, device identifiers and call timing but cannot read caller details or hear audio?", default: false)
        #else
        let callPush = false
        #endif
        let alerts = conversation.confirm(
            "Alert sleeping phones about new replies through Noodle Push, which sees the server address, device identifiers and timing but not who wrote or what?", default: false)
        let text = Self.yaml(name: name, address: address, harnesses: harnesses, interface: interface, callPush: callPush)
        let configuration = try ServerConfiguration(yaml: text)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        conversation.say("Wrote \(file.path). Edit it to change plans; people are added with noodlectl user add.")
        return (configuration, admin, alerts)
    }

    /// When a file was moved aside, to the minute, in the server's time zone.
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter.string(from: date)
    }

    /// A first file: the harnesses found, and one plan lending all of them, which the admin is put on.
    static func yaml(name: String, address: String, harnesses: [(HarnessProvider, String?)], interface: String = "127.0.0.1", callPush: Bool = false) -> String {
        var lines = ["# Noodle Server's configuration, written by noodled setup. After changing it, run",
                     "# `noodlectl check`, then `sudo systemctl restart noodled`. The README explains every setting.", "",
                     "name: \(quoted(name))",
                     // The system service's own places, whoever runs setup: the service runs as noodled.
                     "data: \(ServerService.data)", "socket: \(ServerService.socket)"]
        lines += ["network:", "  bindings:", "    - interface: \(quoted(interface))", "      port: 38415", "      open-router-port: false"]
        if !address.isEmpty {
            let endpoint = LinkEndpoint(text: address, defaultPort: LinkEndpoint.defaultPort)
                ?? LinkEndpoint(host: address, port: LinkEndpoint.defaultPort)
            lines += ["  addresses:", "    - host: \(quoted(endpoint.host))", "      port: \(endpoint.port)"]
        }
        if callPush { lines += ["", "calls:", "  push: true"] }
        lines += ["", "harnesses:"] + harnesses.map { "  \($0.0.rawValue):" + ($0.1.map { " " + quoted($0) } ?? "") }
        lines += ["", "plans:", "  Everyone:", "    harnesses: [\(harnesses.map(\.0.rawValue).joined(separator: ", "))]", ""]
        return lines.joined(separator: "\n")
    }

    /// Text YAML reads back exactly, whatever it holds.
    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Installing and starting

    #if os(Linux)
    /// Keep standalone installs working. Never pair a new daemon with a stale helper
    /// from an incomplete upgrade, or follow a link in place of a shipped file.
    private func installCallHelper() throws {
        let download = paths.running.deletingLastPathComponent()
        let bin = paths.installed.deletingLastPathComponent()
        let files = [("webrtc-helper.NOTICE", "644"), ("webrtc-helper", "755")]
        let manager = FileManager.default
        func present(_ folder: URL, _ name: String) -> Bool {
            var info = stat()
            return lstat(folder.appendingPathComponent(name).path, &info) == 0
        }
        let incomplete = SetupError("Use the complete Linux download with webrtc-helper and webrtc-helper.NOTICE beside noodled.")
        guard files.contains(where: { present(download, $0.0) }) else {
            if files.contains(where: { present(bin, $0.0) }) { throw incomplete }
            return
        }
        for (name, _) in files {
            let source = download.appendingPathComponent(name)
            let attributes = try? manager.attributesOfItem(atPath: source.path)
            guard attributes?[.type] as? FileAttributeType == .typeRegular,
                  (attributes?[.size] as? NSNumber)?.intValue ?? 0 > 0 else { throw incomplete }
        }
        if !system.hasPackage("libopus0") {
            let package = ["dnf", "pacman"].contains(self.manager?.installs.first ?? "") ? "opus" : "libopus0"
            if let installer = self.manager, conversation.confirm("Calls need Opus. Install \(package)?", default: true) {
                try runOrFail(installer.installs + [package])
            } else {
                conversation.say("Calls are unavailable until you install \(package) and restart noodled.")
            }
        }
        guard paths.running.standardizedFileURL != paths.installed.standardizedFileURL else { return }

        // Stage both files on the destination filesystem first. A running call keeps
        // its executable until it exits. A failed copy leaves the previous pair intact.
        var staged: [(URL, URL)] = []
        defer { for (temporary, _) in staged { try? manager.removeItem(at: temporary) } }
        for (name, mode) in files {
            let temporary = bin.appendingPathComponent(".\(name).\(UUID().uuidString)")
            staged.append((temporary, bin.appendingPathComponent(name)))
            try runOrFail(["/usr/bin/install", "-T", "-o", "root", "-g", "root", "-m", mode,
                           download.appendingPathComponent(name).path, temporary.path])
        }
        for (temporary, destination) in staged {
            try runOrFail(["/usr/bin/mv", "-fT", temporary.path, destination.path])
        }
    }
    #endif

    private func install(_ configuration: ServerConfiguration) throws {
        #if os(Linux)
        try installCallHelper()
        #endif
        if paths.running.standardizedFileURL != paths.installed.standardizedFileURL {
            try runOrFail(["install", "-m", "755", paths.running.path, paths.installed.path])
            // The admin's noodlectl, which the download carries beside noodled.
            let tool = paths.running.deletingLastPathComponent().appendingPathComponent("noodlectl")
            if FileManager.default.fileExists(atPath: tool.path) {
                try runOrFail(["install", "-m", "755", tool.path, paths.installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path])
                let prefix = paths.installed.deletingLastPathComponent().deletingLastPathComponent()
                for path in ["share/bash-completion/completions/noodlectl", "share/zsh/site-functions/_noodlectl",
                             "share/fish/vendor_completions.d/noodlectl.fish"] {
                    let source = tool.deletingLastPathComponent().appendingPathComponent(path)
                    if FileManager.default.fileExists(atPath: source.path) {
                        try runOrFail(["install", "-D", "-m", "644", source.path, prefix.appendingPathComponent(path).path])
                    }
                }
            }
        }
        if !system.hasUser("noodled") {
            try runOrFail(["useradd", "--system", "--no-create-home", "--shell", "/usr/sbin/nologin", "noodled"])
        }
        try runOrFail(["install", "-d", "-m", "700", "-o", "noodled", "-g", "noodled", configuration.data.path])
        let current = try? String(contentsOf: paths.service, encoding: .utf8)
        if current != ServerService.unit {
            try FileManager.default.createDirectory(at: paths.service.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(ServerService.unit.utf8).write(to: paths.service)
        }
    }

    #if os(Linux)
    private func installProfile() {
        let path = paths.profile.path
        let contents = Data(ServerService.profile.utf8)
        let help = "See AppArmor on Ubuntu 24.04 in the Server README."
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
                  info.st_size == contents.count, (try? Data(contentsOf: paths.profile)) == contents else {
                conversation.say("Left \(path) alone. Ask your administrator to check the existing profile. \(help)")
                return
            }
        } else {
            do {
                // Never follow a replacement symlink or make policy writable by the caller's group.
                let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                try file.write(contentsOf: contents)
                try file.close()
            } catch {
                conversation.say("Could not install \(path): \(error.localizedDescription) \(help)")
                return
            }
        }
        // Add only. Do not replace another policy already loaded under the same name.
        guard system.run(["/usr/sbin/apparmor_parser", "-a", path], interactive: false) == 0 else {
            conversation.say("Could not load \(path). Check for an existing profile and load it by hand before starting noodled. \(help)")
            return
        }
        conversation.say("Loaded the AppArmor profile for \(paths.installed.path) so Bubblewrap can sandbox bots.")
    }
    #endif

    /// Each login nobody signed in to, as the noodled account, so the server can read what it writes.
    private func signIn(_ configuration: ServerConfiguration) {
        let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data))
        for provider in configuration.harnesses.keys.filter(ServerConfiguration.supported.contains).sorted(by: { $0.rawValue < $1.rawValue }) {
            for profile in [nil] + (configuration.profiles[provider] ?? []).map(Optional.some) {
                if let login = try? logins.login(provider, profile: profile), logins.isSignedIn(login) { continue }
                let name = profile.map { "\(provider.displayName)'s \($0) profile" } ?? provider.displayName
                guard conversation.confirm("Sign in to \(name) now?", default: true) else {
                    conversation.say("Later: sudo -u noodled noodlectl harness login \(provider.rawValue)" + (profile.map { "/\($0)" } ?? ""))
                    continue
                }
                var command = noodlectl(["harness", "login", provider.rawValue])
                if let profile { command.insert(contentsOf: ["--profile", profile], at: command.count - 2) }
                if system.run(command, interactive: true) != 0 { conversation.say("\(name) is not signed in yet.") }
            }
        }
    }

    /// Starts the server. One that ran before goes on with its old version, or its old file when this run wrote a `new` one,
    /// until it starts again: that interrupts bots, so it asks. Returns whether what was set up now runs.
    private func start(new: Bool, _ configuration: ServerConfiguration) throws -> Bool {
        try runOrFail(["systemctl", "daemon-reload"])
        try runOrFail(["systemctl", "enable", "noodled"])
        if let running = system.runningServer() {
            let old = system.version(of: running) ?? "an older version", installed = system.version(of: paths.installed.path) ?? "the new one"
            if new || old != installed {
                // Two builds of one version differ only in what is in brackets.
                let short = { (text: String) in text.components(separatedBy: " (")[0] }
                let (before, after) = short(old) == short(installed) ? (old, installed) : (short(old), short(installed))
                conversation.say(old == installed ? "The server still runs with its old file." : "The server still runs \(before). \(after) is installed.")
                guard conversation.confirm("Restart it now? Bots that are working are interrupted, and continue afterwards.", default: true) else {
                    conversation.say("It goes on as it is until you run: sudo systemctl restart noodled")
                    return false
                }
                try runOrFail(["systemctl", "restart", "noodled"])
            }
        } else {
            try runOrFail(["systemctl", "start", "noodled"])
        }
        guard system.waitForServer(configuration.socket) else {
            throw SetupError("noodled did not start. See why with: journalctl -u noodled")
        }
        return true
    }

    /// Adds the admin this run asked for, as noodlectl adds anyone, and invites them.
    private func welcome(admin: String?, alerts: Bool) throws {
        if alerts { try runOrFail(noodlectl(["alerts", "on"])) }
        guard let admin else {
            conversation.say("Noodle Server is running. Add people with: sudo -u noodled noodlectl user add <name>, then invite them with noodlectl user invite <name>.")
            return
        }
        // Safe to repeat: someone already added with the same settings is left as they are.
        try runOrFail(noodlectl(["user", "add", admin, "--plan", "Everyone", "--admin"]))
        conversation.say("Noodle Server is running. Pair your first device:")
        _ = system.run(noodlectl(["user", "invite", admin, "--qr"]), interactive: true)
    }

    // A private download directory may be inaccessible after switching accounts. Change directory
    // first, for the installed sandbox probe, harness sign-in, adding the admin and the invitation.
    private static let asService = ["/usr/bin/env", "-C", "/", "/usr/sbin/runuser", "-u", "noodled", "--"]

    /// noodlectl, installed beside noodled, run as noodled's account with this file.
    private func noodlectl(_ arguments: [String]) -> [String] {
        Self.asService + [paths.installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path]
            + arguments + ["--config", paths.configuration.path]
    }

    private func runOrFail(_ command: [String]) throws {
        guard system.run(command, interactive: true) == 0 else {
            throw SetupError("This did not work: \(command.joined(separator: " "))")
        }
    }
}

/// Setup's questions in the terminal it was started in.
public struct ConsoleConversation: SetupConversation {
    public init() {}

    public func say(_ text: String) { print(text) }

    public func ask(_ question: String, default value: String?) -> String {
        print(question + (value.map { $0.isEmpty ? " " : " [\($0)] " } ?? " "), terminator: "")
        let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces)
        return answer.isEmpty ? value ?? "" : answer
    }

    public func confirm(_ question: String, default value: Bool) -> Bool {
        let answer = ask(question + (value ? " (Y/n)" : " (y/N)"), default: nil).lowercased()
        return answer.isEmpty ? value : answer.hasPrefix("y")
    }
}

/// The machine setup runs on.
public struct LiveSetupSystem: SetupSystem {
    public init() {}

    public func run(_ command: [String], interactive: Bool) -> Int32 {
        print("$ " + command.joined(separator: " "))
        return (try? TerminalCommand.run("/usr/bin/env", arguments: command)) ?? -1
    }

    public func program(_ name: String) -> String? {
        let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return folders.map { "\($0)/\(name)" }.first(where: isProgram)
    }

    public func isProgram(_ path: String) -> Bool { ServerConfiguration.isProgram(path) }

    /// The service's account has no home of its own, and systemd gives it this PATH.
    public func noodledFinds(_ provider: HarnessProvider) -> String? {
        ServerConfiguration.find(provider, home: URL(fileURLWithPath: "/nonexistent"), path: "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin")
    }

    public func hasPackage(_ name: String) -> Bool {
        switch name {
        case "bubblewrap": return program("bwrap") != nil
        #if os(Linux)
        case "libopus0":
            return ["/usr/lib/x86_64-linux-gnu", "/usr/lib/aarch64-linux-gnu", "/usr/lib64", "/usr/lib"].contains {
                FileManager.default.fileExists(atPath: $0 + "/libopus.so.0")
            }
        #endif
        default: return false
        }
    }

    public func hasUser(_ name: String) -> Bool {
        #if os(Windows)
        var sidSize: DWORD = 0, domainSize: DWORD = 0
        var use = SID_NAME_USE(0)
        _ = name.withCString(encodedAs: UTF16.self) { LookupAccountNameW(nil, $0, nil, &sidSize, nil, &domainSize, &use) }
        return sidSize > 0
        #else
        getpwnam(name) != nil
        #endif
    }

    public func runningServer() -> String? {
        guard let id = Self.output(["systemctl", "show", "-p", "MainPID", "--value", "noodled"]).flatMap({ Int32($0) }), id > 0 else { return nil }
        return "/proc/\(id)/exe"
    }

    /// Never as root: what runs there is the service account's to choose.
    public func version(of program: String) -> String? {
        Self.output(["runuser", "-u", "noodled", "--", program, "--version"]).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func output(_ command: [String]) -> String? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["-C", "/"] + command
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return process.terminationStatus == 0 ? said.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    public func sandboxProblem() -> String? {
        #if os(Linux)
        Self.preflight(HarnessSandbox())
        #else
        "Noodle Server runs its bots on Linux."
        #endif
    }

    #if os(Linux)
    static func preflight(_ sandbox: HarnessSandbox) -> String? {
        // The download may be private to the installer. Only the installed daemon serves as a bot's
        // messenger, and setup probes that executable as the service account after installation.
        let failure = sandbox.probeFailure(messenger: nil)
        return failure?.appArmor == true ? nil : failure?.message
    }
    #endif

    public func shouldProbeInstalledSandbox(_ installed: URL) -> Bool {
        #if os(Linux)
        return installed.path == "/usr/local/bin/noodled"
            && (try? String(contentsOfFile: "/proc/sys/kernel/apparmor_restrict_unprivileged_userns",
                            encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
        #else
        return false
        #endif
    }

    public func hostName() -> String {
        String(ProcessInfo.processInfo.hostName.split(separator: ".").first ?? "Noodle Server")
    }

    public func waitForServer(_ socket: URL) -> Bool {
        for _ in 0..<60 {
            if FileManager.default.fileExists(atPath: socket.path) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }
}
