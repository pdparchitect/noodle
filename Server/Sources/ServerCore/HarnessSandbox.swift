#if canImport(Glibc)
import Glibc
import CLinuxSandbox
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation
import NoodleCore
import NoodleRuntime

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
    /// the server's own folder, for its messenger. The person's shared folders and the silo's egress are for later;
    /// every backend renders them already.
    public static func policy(workspace: URL, program: URL) -> HarnessSandboxPolicy {
        HarnessSandboxPolicy(workspace: workspace,
                             readable: [AgentStorageLayout(workspace: workspace).package.path, installation(of: program).path]
                                + (messenger.map { [$0.deletingLastPathComponent().path] } ?? []),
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
    public func problem() -> String? {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("noodled-check-\(UUID().uuidString)/bot/workspace", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace.deletingLastPathComponent().deletingLastPathComponent()) }
        guard FileManager.default.isExecutableFile(atPath: bubblewrap.path) else {
            return "bubblewrap is not installed at \(bubblewrap.path); install the bubblewrap package."
        }
        let probe = Process()
        let program = URL(fileURLWithPath: "/bin/true").resolvingSymlinksInPath()
        let errors = Pipe()
        probe.standardError = errors
        probe.standardOutput = FileHandle.nullDevice
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let plan = try launch(policy: Self.policy(workspace: workspace, program: program), program: program,
                                  command: [], environment: [:])
            probe.executableURL = plan.executable
            probe.arguments = plan.arguments
            try probe.run()
        } catch {
            return "bubblewrap cannot make a sandbox for bots here (\(error.localizedDescription))."
        }
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        probe.waitUntilExit()
        guard probe.terminationStatus != 0 else { return nil }
        return "bubblewrap cannot make a sandbox for bots here (\(detail.isEmpty ? "status \(probe.terminationStatus)" : detail)). "
            + "noodled needs a Linux machine or virtual machine, or a privileged container."
    }
    #endif

    /// The bot's private home, where its harness keeps settings and its login.
    static func home(workspace: URL) -> URL { workspace.appendingPathComponent(".noodle/home", isDirectory: true) }

    /// What runs for `provider`: its fixed arguments and its whole environment.
    static func command(provider: HarnessProvider, workspace: URL, sessionID: UUID?, resumeSession: Bool,
                        model: String?, effort: String?,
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
        default:
            throw HarnessSetupError("noodled runs only Claude Code and Codex.")
        }
    }

    /// Where a bot's commands are looked for. On a Mac, where Noodle's own restricted bots look: the developer
    /// tools' come first.
    static func searchPath(home: URL) -> String {
        #if os(macOS)
        RestrictedAgentSandbox.searchPath(home: home)
        #elseif os(Windows)
        RestrictedTokenSandbox.searchPath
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

#if os(Linux) || os(macOS) || os(Windows)
/// A bot's harness run by the server itself, in this machine's isolation, in place of the Mac's Agent Host.
/// Its output arrives in order, and it is reported gone only once all of it has.
@MainActor public final class SandboxedHarnessConnection: HarnessRuntimeConnection {
    public var onData: ((Data, Bool) -> Void)?
    public var onExit: ((Int32) -> Void)?
    public var onFailure: ((String) -> Void)?
    private let workspace: URL
    private let logins: ServerLogins
    /// A login the bot runs on for now, in place of its own, as when its own ran out.
    private let profileOverride: UUID?
    private let isolation: any HarnessIsolation
    var makeLauncher: () -> any HarnessLauncher = { PlatformHarnessLauncher() }
    private var launcher: (any HarnessLauncher)?
    private var lock: Int32?
    /// The pipes still open and whether the process ended, before its exit is reported.
    private var open = 0
    private var status: Int32?
    private var stopping = false
    /// Between being asked to start and starting, while a login is renewed.
    private var starting = false
    private var stopReplies: [(Bool) -> Void] = []

    public init(workspace: URL, logins: ServerLogins, profileOverride: UUID? = nil,
                isolation: any HarnessIsolation = PlatformHarnessIsolation()) {
        self.workspace = workspace
        self.logins = logins
        self.profileOverride = profileOverride
        self.isolation = isolation
    }

    public func startHarness(provider: HarnessProvider, agentID: UUID, executablePath: String,
                             extendedAccess: Bool, appsEnabled: Bool, sessionID: UUID?, resumeSession: Bool,
                             modelIdentifier: String?, effortIdentifier: String?,
                             reply: @escaping (Int32, String?) -> Void) {
        guard launcher == nil, !starting, !stopping else { return reply(0, "Runtime already started or stopping.") }
        do {
            var command = try HarnessSandbox.command(provider: provider, workspace: workspace, sessionID: sessionID,
                                                     resumeSession: resumeSession, model: modelIdentifier, effort: effortIdentifier)
            let program = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
            guard FileManager.default.isExecutableFile(atPath: program.path) else {
                throw HarnessSetupError("\(provider.displayName) is not at \(executablePath).")
            }
            let home = HarnessSandbox.home(workspace: workspace)
            for folder in [home.appendingPathComponent(provider.accountFolder ?? ".codex"),
                           workspace.appendingPathComponent(".noodle/tmp")] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            // The bot's own login, or the one it runs on for now; a copy of it goes into the bot's home.
            guard let login = try logins.profiles.selected(workspace: workspace, provider: provider, override: profileOverride) else {
                throw HarnessSetupError("\(provider.displayName) has no login on this server.")
            }
            let loginHome = logins.profiles.loginHome(login)
            // A login due for renewal is renewed first, away from the main thread: renewing runs the harness, whose
            // answers come to the main thread, which would otherwise be waiting for them, as on the Mac's Agent Host.
            // On a thread of its own, not Dispatch's or a Swift task's: on Linux what those start begins with nearly
            // every signal blocked, and could not be ended.
            let environment = logins.environment(login), workspace = workspace
            starting = true
            Task { @MainActor [weak self] in
                await withCheckedContinuation { (renewed: CheckedContinuation<Void, Never>) in
                    Thread {
                        if provider == .codex {
                            SharedLogins.shared.refreshCodexIfDue(loginHome: loginHome, executable: program, environment: environment)
                        }
                        // Where the bot's copy holds no refresh token, a login about to expire is renewed before it starts on it.
                        if provider == .claudeCode {
                            SharedLogins.shared.refreshClaudeIfDue(workspace: workspace, loginHome: loginHome, executable: program)
                        }
                        renewed.resume()
                    }.start()
                }
                guard let self else { return reply(0, "Runtime stopped while it started.") }
                self.starting = false
                guard !self.stopping else { return reply(0, "Runtime stopped while it started.") }
                self.launch(provider: provider, program: program, login: login, loginHome: loginHome, command: command, reply: reply)
            }
        } catch {
            reply(0, error.localizedDescription)
        }
    }

    /// Starts the harness on `login`, renewed where it was due.
    private func launch(provider: HarnessProvider, program: URL, login: HarnessProfile, loginHome: URL,
                        command: (arguments: [String], environment: [String: String]), reply: @escaping (Int32, String?) -> Void) {
        var command = command
        do {
            // A login the harness refused is not tried again until someone signs in, or a while has passed.
            if RestrictedHarnessStorage.refusedAgain(provider: provider, workspace: workspace, loginHome: loginHome, secret: { _, _ in nil }) {
                throw RestrictedHarnessStorage.refused(provider)
            }
            try logins.prepare(provider, login: login, workspace: workspace)
            command.environment.merge(try isolation.environment(provider: provider, workspace: workspace)) { _, isolation in isolation }
            let plan = try isolation.launch(policy: HarnessSandbox.policy(workspace: workspace, program: program), program: program,
                                            command: command.arguments, environment: command.environment)
            // Held until the harness is gone, so no second server runs this bot.
            let lock = try AgentRuntimeLock.acquire(layout: AgentStorageLayout(workspace: workspace))
            let launcher = makeLauncher()
            let identifier: Int32
            do {
                identifier = try launcher.run(plan, received: { [weak self] data, isError in self?.onData?(data, isError) },
                                              closed: { [weak self] in self?.closed() },
                                              // Invalidation discards the runtime transport before the child exits.
                                              // Keep its owner alive to release the bot lock on confirmed exit.
                                              exited: { [self] status in terminated(status) })
            } catch {
                close(lock)
                throw HarnessSetupError("\(plan.name) could not start: \(error.localizedDescription)")
            }
            self.lock = lock
            open = 2
            self.launcher = launcher
            // A login the bot renews goes back to be shared, and one renewed elsewhere comes to the bot.
            SharedLogins.shared.add(self, provider: provider, workspace: workspace, loginHome: loginHome, secret: { _, _ in nil },
                                    writeSecret: nil, restricted: true, executable: program, environment: logins.environment(login))
            reply(identifier, nil)
        } catch {
            reply(0, error.localizedDescription)
        }
    }

    public func write(_ data: Data) {
        guard !stopping else { return }
        launcher?.write(data)
    }

    /// The harness is asked to end, and ended after 5 seconds if it has not. Its tools end with it: bubblewrap
    /// ends everything in its sandbox, and elsewhere the launcher ends them.
    public func stop(reply: @escaping (Bool) -> Void) {
        // Asked while its login is renewed, it does not start once that is done.
        if starting { stopping = true; return reply(true) }
        guard let launcher, status == nil else { return reply(true) }
        stopReplies.append(reply)
        guard !stopping else { return }
        stopping = true
        launcher.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.status == nil, let launcher = self.launcher else { return }
                launcher.kill()
            }
        }
    }

    public func invalidate() {
        stopping = true
        if let launcher, status == nil { launcher.kill() }
    }

    private func closed() {
        open -= 1
        finish()
    }

    private func terminated(_ status: Int32) {
        self.status = status
        launcher = nil
        SharedLogins.shared.remove(self)
        if let lock { close(lock) }
        lock = nil
        finish()
    }

    private func finish() {
        guard let status, open == 0 else { return }
        if stopping {
            let replies = stopReplies
            stopReplies = []
            replies.forEach { $0(true) }
        } else {
            onExit?(status)
        }
    }
}
#endif
