// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation
import NoodleCore
import NoodleRuntime

#if os(Linux) || os(macOS) || os(Windows)
/// A bot's harness run inside the host process's runtime, in this machine's isolation.
/// Its output arrives in order, and it is reported gone only once all of it has.
@MainActor public final class SandboxedHarnessConnection: HarnessRuntimeConnection, MuseRuntimeConnection {
    public var onData: ((Data, Bool) -> Void)?
    public var onExit: ((Int32) -> Void)?
    public var onFailure: ((String) -> Void)?
    private let workspace: URL
    private let profiles: HarnessProfileStore
    private let loginEnvironment: (HarnessProfile) -> [String: String]
    private let prepareLogin: (HarnessProvider, HarnessProfile, URL) throws -> Void
    private let missingLogin: (HarnessProvider) -> HarnessSetupError
    /// Throws when nobody has signed in to a login, in the host's words, such as how to sign in there.
    private let requireLogin: (HarnessProvider, HarnessProfile) throws -> Void
    /// A login the bot runs on for now, in place of its own, as when its own ran out.
    private let profileOverride: UUID?
    /// Checks the program before each start, as the Mac's Agent Host does, throwing why it may not run.
    private let trustProgram: (@Sendable (HarnessProvider, URL) throws -> Void)?
    private let messenger: URL?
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
    /// What runs meanwhile before the harness, such as Copilot unpacking its package, which stopping ends with
    /// everything it started.
    private var unpacking: StartingProcess?
    /// Why this host does not run a harness the sandbox could, in its words, or nil where it does.
    private let refusal: (HarnessProvider) -> HarnessSetupError?
    private var stopReplies: [(Bool) -> Void] = []

    public init(workspace: URL, profiles: HarnessProfileStore, profileOverride: UUID? = nil,
                messenger: URL? = HarnessSandbox.messenger, isolation: any HarnessIsolation = PlatformHarnessIsolation(),
                loginEnvironment: @escaping (HarnessProfile) -> [String: String],
                prepareLogin: @escaping (HarnessProvider, HarnessProfile, URL) throws -> Void,
                missingLogin: @escaping (HarnessProvider) -> HarnessSetupError,
                requireLogin: @escaping (HarnessProvider, HarnessProfile) throws -> Void = { _, _ in },
                trustProgram: (@Sendable (HarnessProvider, URL) throws -> Void)? = nil,
                refusal: @escaping (HarnessProvider) -> HarnessSetupError? = { _ in nil }) {
        self.workspace = workspace
        self.refusal = refusal
        self.profiles = profiles
        self.loginEnvironment = loginEnvironment
        self.prepareLogin = prepareLogin
        self.missingLogin = missingLogin
        self.requireLogin = requireLogin
        self.trustProgram = trustProgram
        self.profileOverride = profileOverride
        self.messenger = messenger
        self.isolation = isolation
    }

    public func startHarness(provider: HarnessProvider, agentID: UUID, executablePath: String,
                             extendedAccess: Bool, appsEnabled: Bool, sessionID: UUID?, resumeSession: Bool,
                             modelIdentifier: String?, effortIdentifier: String?,
                             reply: @escaping (Int32, String?) -> Void) {
        guard launcher == nil, !starting, !stopping else { return reply(0, "Runtime already started or stopping.") }
        if let refused = refusal(provider) { return reply(0, refused.localizedDescription) }
        let program = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: program.path) else {
            return reply(0, HarnessSetupError("\(provider.displayName) is not at \(executablePath).").localizedDescription)
        }
        guard let trustProgram else {
            return prepare(provider: provider, program: program, sessionID: sessionID, resumeSession: resumeSession,
                           modelIdentifier: modelIdentifier, effortIdentifier: effortIdentifier, reply: reply)
        }
        // The program is checked first, away from the main thread: the check reads all of it.
        starting = true
        Task { @MainActor [weak self] in
            let refusal = await withCheckedContinuation { (checked: CheckedContinuation<String?, Never>) in
                Thread {
                    do { try trustProgram(provider, program); checked.resume(returning: nil) } catch {
                        checked.resume(returning: error.localizedDescription)
                    }
                }.start()
            }
            guard let self else { return reply(0, "Runtime stopped while it started.") }
            self.starting = false
            if self.stoppedWhileStarting(reply) { return }
            if let refusal { return reply(0, refusal) }
            self.prepare(provider: provider, program: program, sessionID: sessionID, resumeSession: resumeSession,
                         modelIdentifier: modelIdentifier, effortIdentifier: effortIdentifier, reply: reply)
        }
    }

    /// Muse Code, in this machine's isolation as any other harness: its own protocol runs over the same pipes.
    public func startMuse(agentID: UUID, executablePath: String, modelIdentifier: String?, effortIdentifier: String?,
                          extendedAccess: Bool, reply: @escaping (Int32, String?) -> Void) {
        startHarness(provider: .muse, agentID: agentID, executablePath: executablePath, extendedAccess: extendedAccess,
                     appsEnabled: false, sessionID: nil, resumeSession: false, modelIdentifier: modelIdentifier,
                     effortIdentifier: effortIdentifier, reply: reply)
    }

    /// Readies the bot's home and login for `program`, then starts it.
    private func prepare(provider: HarnessProvider, program: URL, sessionID: UUID?, resumeSession: Bool,
                         modelIdentifier: String?, effortIdentifier: String?, reply: @escaping (Int32, String?) -> Void) {
        do {
            let command = { [workspace] (package: URL?) in
                try HarnessSandbox.command(provider: provider, workspace: workspace, sessionID: sessionID, resumeSession: resumeSession,
                                           model: modelIdentifier, effort: effortIdentifier, package: package)
            }
            // A harness that cannot run here is refused before its login is touched.
            _ = try command(nil)
            let home = HarnessSandbox.home(workspace: workspace)
            for folder in [home.appendingPathComponent(provider.accountFolder ?? ".codex"),
                           workspace.appendingPathComponent(".noodle/tmp")] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            // The bot's own login, or the one it runs on for now; a copy of it goes into the bot's home.
            guard let login = try profiles.selected(workspace: workspace, provider: provider, override: profileOverride) else {
                throw missingLogin(provider)
            }
            let loginHome = profiles.loginHome(login)
            // A login due for renewal is renewed first, away from the main thread: renewing runs the harness, whose
            // answers come to the main thread, which would otherwise be waiting for them, as on the Mac's Agent Host.
            // On a thread of its own, not Dispatch's or a Swift task's: on Linux what those start begins with nearly
            // every signal blocked, and could not be ended.
            let environment = loginEnvironment(login), workspace = workspace
            let root = profiles.directory.deletingLastPathComponent()
            let unpacking = StartingProcess()
            self.unpacking = unpacking
            starting = true
            Task { @MainActor [weak self] in
                // Copilot's package is unpacked here too, the first time a version runs, which takes a while.
                let package = await withCheckedContinuation { (renewed: CheckedContinuation<Result<URL?, any Error>, Never>) in
                    Thread {
                        if provider == .codex {
                            SharedLogins.shared.refreshCodexIfDue(loginHome: loginHome, executable: program, environment: environment)
                        }
                        // Where the bot's copy holds no refresh token, a login about to expire is renewed before it starts on it.
                        if provider == .claudeCode {
                            SharedLogins.shared.refreshClaudeIfDue(workspace: workspace, loginHome: loginHome, executable: program)
                        }
                        renewed.resume(returning: Result {
                            defer { unpacking.finish() }
                            return try HarnessSandbox.package(provider: provider, program: program, root: root, environment: environment,
                                                              run: unpacking.run)
                        })
                    }.start()
                }
                guard let self else { return reply(0, "Runtime stopped while it started.") }
                self.starting = false
                self.unpacking = nil
                if self.stoppedWhileStarting(reply) { return }
                do {
                    let package = try package.get()
                    self.launch(provider: provider, program: program, login: login, loginHome: loginHome,
                                command: try command(package), package: package, reply: reply)
                } catch { reply(0, error.localizedDescription) }
            }
        } catch {
            reply(0, error.localizedDescription)
        }
    }

    /// Starts the harness on `login`, renewed where it was due.
    private func launch(provider: HarnessProvider, program: URL, login: HarnessProfile, loginHome: URL,
                        command: (arguments: [String], environment: [String: String]), package: URL?,
                        reply: @escaping (Int32, String?) -> Void) {
        var command = command
        do {
            // A login nobody has signed in to is reported first, so the host can say how to sign in.
            try requireLogin(provider, login)
            // A login the harness refused is not tried again until someone signs in, or a while has passed.
            if let issue = RestrictedHarnessStorage.launchIssue(provider: provider, workspace: workspace, loginHome: loginHome, secret: { _, _ in nil }) {
                throw issue
            }
            try prepareLogin(provider, login, workspace)
            command.environment.merge(try isolation.environment(provider: provider, workspace: workspace)) { _, isolation in isolation }
            let plan = try isolation.launch(policy: HarnessSandbox.policy(workspace: workspace, program: program, messenger: messenger,
                                                                          package: package), program: program,
                                            command: command.arguments, environment: command.environment)
            // Held until the harness is gone, so a second host cannot run this bot.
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
                                    writeSecret: nil, restricted: true, executable: program, environment: loginEnvironment(login))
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
        // Asked while its login is renewed or its package unpacked, it does not start once that is done, and says it
        // stopped then: an update or removal could otherwise find the harness still in use. The unpacking is ended.
        if starting {
            stopping = true
            stopReplies.append(reply)
            unpacking?.end()
            return
        }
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
        unpacking?.end()
        if let launcher, status == nil { launcher.kill() }
    }

    /// Whether it was stopped while it started: then the start is refused, and stopping answered, as nothing of it
    /// runs any more.
    private func stoppedWhileStarting(_ reply: (Int32, String?) -> Void) -> Bool {
        guard stopping else { return false }
        reply(0, "Runtime stopped while it started.")
        let replies = stopReplies
        stopReplies = []
        replies.forEach { $0(true) }
        return true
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

/// A program a start runs before the harness, which stopping ends, before or after it began, with every process it
/// started: Copilot's `--version` unpacks in a second copy of copilot.exe, which ending the first would leave running.
private final class StartingProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var tree: ProcessTree?
    private var ended = false

    func run(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { throw HarnessSetupError("Runtime stopped while it started.") }
        try process.run()
        self.process = process
        // Where its tree cannot be held, only it is ended.
        tree = try? ProcessTree(process)
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        ended = true
        if let tree { tree.end() } else if let process, process.isRunning { process.terminate() }
    }

    /// Once the start is done with it: whatever it left running is ended, and waited for, so that nothing of it is
    /// still in use when stopping answers.
    func finish() {
        lock.lock()
        let tree = self.tree
        lock.unlock()
        tree?.endAndWait()
    }
}
#endif
