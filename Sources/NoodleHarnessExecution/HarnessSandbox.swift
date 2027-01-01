// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
import CLinuxSandbox
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation
import NoodleCore

/// How a bot's harness runs under bubblewrap: the system read-only, the harness's installation read-only,
/// the bot's package read-only and its workspace writable. The rest of the server's data, the admin's home
/// and every other bot are not there at all. The network is shared; nothing else is.
public struct HarnessSandbox: Sendable {
    public var bubblewrap: URL
    /// The control group the bot joins before anything of it runs: its person's, which holds it to their plan's
    /// limits and the server's. Nil where the file sets none.
    public var group: URL?
    /// Why the bot may not run at all, such as when it could not be held to its limits.
    public var refusal: String?

    public init(bubblewrap: URL = URL(fileURLWithPath: "/usr/bin/bwrap"), group: URL? = nil, refusal: String? = nil) {
        self.bubblewrap = bubblewrap
        self.group = group
        self.refusal = refusal
    }

    /// What in `/etc` programs need to resolve names, check certificates, know the time and find users.
    private static let settings = ["resolv.conf", "hosts", "nsswitch.conf", "gai.conf", "host.conf", "passwd", "group",
                                   "localtime", "ssl", "ca-certificates", "pki", "alternatives", "ld.so.cache", "ld.so.conf",
                                   "ld.so.conf.d", "mime.types"]

    /// What a bot's harness may reach on the server: its workspace, its package, the harness's installation and
    /// the server's own folder, for its messenger, and `package`, code the harness runs from outside its own file,
    /// as Copilot's unpacked package. The person's shared folders and the silo's egress are for later; every backend
    /// renders them already.
    public static func policy(workspace: URL, program: URL, messenger: URL? = HarnessSandbox.messenger,
                              package: URL? = nil) -> HarnessSandboxPolicy {
        HarnessSandboxPolicy(workspace: workspace,
                             readable: [AgentStorageLayout(workspace: workspace).package.path, installation(of: program).path]
                                + (messenger.map { [$0.deletingLastPathComponent().path] } ?? []) + (package.map { [$0.path] } ?? []),
                             executable: program.path)
    }

    /// A built noodled for tests to run as a bot's messenger, since noodled is not what runs them.
    nonisolated(unsafe) static var messengerForTests: URL?

    /// What each bot's workspace links its messenger to: noodled itself, which is the messenger when started under
    /// that name. Nil when something else is running, such as tests.
    public static var messenger: URL? {
        if let messengerForTests { return messengerForTests }
        guard let program = Bundle.main.executableURL, program.deletingPathExtension().lastPathComponent == "noodled" else { return nil }
        return program
    }

    /// bubblewrap's arguments for running `program`, already resolved, with `command` in `policy`'s workspace.
    func arguments(policy: HarnessSandboxPolicy, program: URL, command: [String], environment: [String: String]) throws -> [String] {
        // bubblewrap shares the network or takes it away; it cannot keep it to one local port.
        if policy.egressPort != nil { throw HarnessSetupError("noodled cannot keep a bot to the silo on Linux yet.") }
        let workspace = policy.workspace
        // No namespaces of the bot's own, where it would be root and reach more of the kernel; and every system
        // call it makes passes the filter on descriptor 9, which `launch` opens.
        var arguments = ["--seccomp", "9", "--unshare-all", "--unshare-user", "--disable-userns", "--share-net",
                         "--die-with-parent", "--new-session", "--cap-drop", "ALL", "--clearenv", "--ro-bind", "/usr", "/usr"]
        // Merged-/usr systems link these into /usr; older ones keep them as folders.
        for name in ["bin", "sbin", "lib", "lib32", "lib64", "libx32"] {
            let path = "/" + name
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                arguments += ["--symlink", target, path]
            } else {
                arguments += ["--ro-bind-try", path, path]
            }
        }
        arguments += ["--ro-bind-try", "/opt", "/opt"]
        for name in Self.settings { arguments += ["--ro-bind-try", "/etc/" + name, "/etc/" + name] }
        arguments += ["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp"]
        for path in policy.readable { arguments += ["--ro-bind", path, path] }
        for folder in policy.folders { arguments += [folder.writable ? "--bind" : "--ro-bind", folder.path, folder.path] }
        // Last, so it stays writable inside the package, which is read-only.
        arguments += ["--bind", workspace.path, workspace.path]
        for (key, value) in environment.sorted(by: { $0.key < $1.key }) { arguments += ["--setenv", key, value] }
        arguments += ["--chdir", workspace.path, "--", program.path] + command
        return arguments
    }

    /// Where the harness at `program` is installed: the program's folder, or the folder above a `bin`.
    static func installation(of program: URL) -> URL {
        let installation = program.deletingLastPathComponent()
        return installation.lastPathComponent == "bin" ? installation.deletingLastPathComponent() : installation
    }

    #if os(Linux)
    /// Why bubblewrap cannot make a bot's sandbox on this machine, or nil when it can: a bot's whole sandbox
    /// is made around a program that does nothing.
    public func problem() -> String? { probeFailure()?.message }

    public struct ProbeFailure {
        public let message: String
        public let appArmor: Bool

        init(_ message: String, appArmor: Bool = false) {
            self.message = message
            self.appArmor = appArmor
        }
    }

    /// A container can see the host's namespace setting but still lack permission to make its
    /// own namespaces. Only diagnose Ubuntu's restriction for its specific unconfined UID-map failure.
    static func failure(_ detail: String, restricted: Bool, unconfined: Bool, container: Bool) -> ProbeFailure {
        let reason = "Bubblewrap cannot make a sandbox for bots (\(detail)). "
        if restricted && unconfined && !container && detail == "bwrap: setting up uid map: Permission denied" {
            return ProbeFailure(reason + "AppArmor restricts user namespaces. Install the packaged noodled.apparmor profile "
                + "for /usr/local/bin/noodled and restart the service. See AppArmor on Ubuntu 24.04 in the Server README.", appArmor: true)
        }
        return ProbeFailure(reason + "Check user namespace and mount support. In a container that blocks these, run noodled on a Linux host or virtual machine.")
    }

    public func probeFailure(messenger: URL? = HarnessSandbox.messenger) -> ProbeFailure? {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("noodled-check-\(UUID().uuidString)/bot/workspace", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace.deletingLastPathComponent().deletingLastPathComponent()) }
        guard FileManager.default.isExecutableFile(atPath: bubblewrap.path) else {
            return ProbeFailure("bubblewrap is not installed at \(bubblewrap.path); install the bubblewrap package.")
        }
        let probe = Process()
        let program = URL(fileURLWithPath: "/bin/true").resolvingSymlinksInPath()
        let errors = Pipe()
        probe.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { _, value in value }
        probe.standardError = errors
        probe.standardOutput = FileHandle.nullDevice
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let plan = try launch(policy: Self.policy(workspace: workspace, program: program, messenger: messenger), program: program,
                                  command: [], environment: [:])
            probe.executableURL = plan.executable
            probe.arguments = plan.arguments
            // Setup can run this as the service account from a private download directory.
            // Start the probe from the same accessible directory as the system service.
            probe.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
            try probe.run()
        } catch {
            return ProbeFailure("bubblewrap cannot make a sandbox for bots here (\(error.localizedDescription)).")
        }
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        probe.waitUntilExit()
        guard probe.terminationStatus != 0 else { return nil }
        func read(_ path: String) -> String? {
            (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let container = ["/.dockerenv", "/run/.containerenv", "/run/systemd/container"].contains {
            FileManager.default.fileExists(atPath: $0)
        } || ProcessInfo.processInfo.environment["container"] != nil
        return Self.failure(detail.isEmpty ? "status \(probe.terminationStatus)" : detail,
                            restricted: read("/proc/sys/kernel/apparmor_restrict_unprivileged_userns") == "1",
                            unconfined: read("/proc/self/attr/apparmor/current") == "unconfined", container: container)
    }
    #endif

    /// The bot's private home, where its harness keeps settings and its login.
    public static func home(workspace: URL) -> URL { workspace.appendingPathComponent(".noodle/home", isDirectory: true) }

    /// What runs for `provider`: its fixed arguments and its whole environment. `package` is Copilot's package,
    /// unpacked once for every bot.
    public static func command(provider: HarnessProvider, workspace: URL, sessionID: UUID?, resumeSession: Bool,
                        model: String?, effort: String?, package: URL? = nil,
                        inherited: [String: String] = ProcessInfo.processInfo.environment) throws -> (arguments: [String], environment: [String: String]) {
        let home = home(workspace: workspace)
        let temporary = workspace.appendingPathComponent(".noodle/tmp", isDirectory: true)
        var environment = [
            "HOME": home.path, "PATH": searchPath(home: home), "LANG": "C.UTF-8", "TMPDIR": temporary.path,
            "NOODLE_AGENT_ID": AgentStorageLayout(workspace: workspace).package.lastPathComponent,
            "NOODLE_WORKSPACE": workspace.path,
        ].merging(provider.reportingOffEnvironment) { own, _ in own }
        // How Swift reports a crash, as the admin set it for the server: the bot's messenger is noodled too.
        if let backtrace = inherited["SWIFT_BACKTRACE"] { environment["SWIFT_BACKTRACE"] = backtrace }
        switch provider {
        case .claudeCode:
            environment["CLAUDE_CONFIG_DIR"] = home.appendingPathComponent(HarnessProvider.claudeCode.accountFolder!).path
            environment["CLAUDE_CODE_TMPDIR"] = temporary.path
            // The admin updates the harness; a copy updating itself would write where the bot cannot.
            environment["DISABLE_AUTOUPDATER"] = "1"
            environment.merge(ClaudeLaunch.environment) { _, label in label }
            let arguments = try ClaudeLaunch.arguments(sessionID: sessionID, resumeSession: resumeSession, model: model,
                                                       effort: effort, restricted: true)
            return (arguments, environment)
        case .codex:
            environment["CODEX_HOME"] = home.appendingPathComponent(HarnessProvider.codex.accountFolder!).path
            return (CodexLaunch.appServerArguments(), environment)
        case .copilot:
            // As the Mac's Agent Host runs it. The model is chosen in the session, where Copilot refuses one its plan
            // does not offer.
            guard effort == nil, model.map(FxProtocol.validIdentifier) ?? true else {
                throw HarnessSetupError("Copilot takes no effort, and this model name is not one it uses.")
            }
            environment["COPILOT_HOME"] = home.appendingPathComponent(HarnessProvider.copilot.accountFolder!).path
            environment.merge(CopilotLaunch.environment) { _, fixed in fixed }
            if let package { environment["COPILOT_CLI_DIST_DIR"] = package.path }
            return (CopilotLaunch.arguments, environment)
        case .grokBuild:
            // As the Mac's Agent Host runs it, with its own sandbox off as a Mac's restricted bots run it: the bot is
            // already in this one.
            guard let arguments = GrokProtocol.arguments(model: model, effort: effort) else {
                throw HarnessSetupError("Grok Build does not take this model or effort.")
            }
            environment["GROK_HOME"] = home.appendingPathComponent(HarnessProvider.grokBuild.accountFolder!).path
            environment.merge(GrokProtocol.environment.merging(GrokProtocol.sandboxOff) { $1 }) { _, fixed in fixed }
            return (arguments, environment)
        case .devin:
            // As the Mac's Agent Host runs it, in its own process. The model is chosen in the session, where Devin
            // refuses one its account does not offer.
            guard effort == nil, model.map(FxProtocol.validIdentifier) ?? true else {
                throw HarnessSetupError("Devin takes no effort, and this model name is not one it uses.")
            }
            return (DevinLaunch.arguments, environment)
        case .antigravity:
            // As the Mac's Agent Host runs it: headless, resuming its own conversation, which is the session.
            guard effort == nil else { throw HarnessSetupError("Antigravity takes no effort.") }
            environment.merge(AntigravityProtocol.updatesOff) { _, fixed in fixed }
            return (try AntigravityProtocol.launchArguments(conversationID: resumeSession ? sessionID : nil, model: model), environment)
        case .muse:
            // As the Mac's Agent Host runs it, with its own sandbox off: the bot is already in this one.
            guard model.map(FxProtocol.validIdentifier) ?? true, effort.map(MuseProtocol.efforts.contains) ?? true else {
                throw HarnessSetupError("Muse Code does not take this model or effort.")
            }
            environment.merge(MuseProtocol.botEnvironment(home: home, workspace: workspace)) { _, fixed in fixed }
            return (MuseProtocol.serveArguments, environment)
        default:
            throw HarnessSetupError("\(provider.displayName) does not run in this sandbox.")
        }
    }

    /// Copilot's package, unpacked from `program` once for every bot into the caches of the storage at `root`, outside
    /// any bot's reach, as on a Mac: a bot reads it in place of unpacking its own copy of about 300 MB. Nil for other
    /// harnesses. `run` starts the unpacking.
    static func package(provider: HarnessProvider, program: URL, root: URL, environment: [String: String],
                        run: (Process) throws -> Void) throws -> URL? {
        guard provider == .copilot else { return nil }
        return try CopilotLaunch.package(executable: program, cacheHome: CopilotLaunch.cacheHome(root: root), environment: environment,
                                         run: run)
    }

    /// Where a bot's commands are looked for. On a Mac, where Noodle's own restricted bots look: the developer
    /// tools' come first.
    static func searchPath(home: URL) -> String {
        #if os(macOS)
        RestrictedAgentSandbox.searchPath(home: home)
        #elseif os(Windows)
        RestrictedTokenSandbox.searchPath(messenger: messenger)
        #else
        "/usr/local/bin:/usr/bin:/bin"
        #endif
    }
}

#if os(Linux)
extension HarnessSandbox: HarnessIsolation {
    /// bubblewrap itself, with the harness's whole environment in its arguments. Ending it ends everything in
    /// the sandbox.
    ///
    /// bubblewrap reads the system call filter from an open descriptor, which Process cannot hand it, so a shell
    /// opens the filter, written beside the bot where it can only read it, and becomes bubblewrap. Before that, it
    /// joins the bot's group, so nothing of the bot ever runs outside it; a bot that cannot join does not run.
    public func launch(policy: HarnessSandboxPolicy, program: URL, command: [String], environment: [String: String]) throws -> HarnessLaunchPlan {
        if let refusal { throw HarnessSetupError(refusal) }
        let arguments = try arguments(policy: policy, program: program, command: command, environment: environment)
        var bytes = [UInt8](repeating: 0, count: 4096)
        let size = noodle_bot_syscall_filter(&bytes, bytes.count)
        guard size > 0 else { throw HarnessSetupError("noodled has no system call filter for this processor.") }
        let folder = AgentStorageLayout(workspace: policy.workspace).runtime
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let filter = folder.appendingPathComponent("syscalls.bpf")
        try Data(bytes[..<size]).write(to: filter, options: .atomic)
        let script = #"""
        f=$1; b=$2; g=$3; shift 3
        if [ -n "$g" ] && ! echo $$ 2>/dev/null > "$g/cgroup.procs"; then
            echo "noodled could not hold this bot to its limits, in $g." >&2; exit 70
        fi
        exec "$b" "$@" 9<"$f"
        """#
        return HarnessLaunchPlan(name: "bubblewrap", executable: URL(fileURLWithPath: "/bin/sh"),
                                 arguments: ["-c", script, "sh", filter.path, bubblewrap.path, group?.path ?? ""] + arguments,
                                 environment: [:], directory: nil, endsGroup: false)
    }
}
#endif
