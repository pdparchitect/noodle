import Foundation
@testable import NoodleCore
@testable import NoodleHarnessExecution
import NoodleRuntime
import Testing
import WinSDK
@testable import NoodleWindowsApp

/// GitHub Copilot on this PC, as on the Mac. Nothing here reaches the network or runs Copilot: releases are stand-ins
/// served from memory, and what prints a sign-in code is Windows's own Command Prompt.
@MainActor
struct CopilotTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("copilot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private static func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

    /// Copilot is one of this PC's harnesses, found where GitHub's installer for Windows puts it, and off for a new
    /// install as on the Mac, while Claude Code, Codex and Grok Build stay on.
    @Test func copilotIsAHarnessOffUntilTurnedOn() throws {
        defer { cleanUp() }
        let copilot = try #require(LocalRuntime.harnesses.first { $0.provider == .copilot })
        #expect(copilot.program == "copilot.exe")
        #expect(copilot.folder.variable == "LOCALAPPDATA" && copilot.folder.path == "GitHubCopilotCLI")
        #expect(copilot.vendor == "GitHub")
        #expect(copilot.installer == nil, "GitHub has no installer script for Windows; Noodle installs its release.")
        #expect(HarnessProvider.copilot.supportsManagedInstallation)
        let suite = "CopilotTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        let runtime = try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                       credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults, findOwn: { [:] })
        #expect(runtime.offeredHarnesses == [.codex, .claudeCode, .muse, .grokBuild])
        #expect(runtime.harnessLogins[.copilot] != nil)
    }

    /// A bot's Copilot runs as on the Mac, in the bot's own folders as Windows names them: its home for the account's
    /// folders, Copilot's own folder inside it, and the package Noodle unpacked once, read where it is.
    @Test func aBotsCopilotRunsInItsOwnFolders() throws {
        defer { cleanUp() }
        let workspace = folder.appendingPathComponent("Agents/0a/workspace", isDirectory: true)
        let package = folder.appendingPathComponent("Caches/copilot/pkg/win32-arm64/1.0.129", isDirectory: true)
        let command = try HarnessSandbox.command(provider: .copilot, workspace: workspace, sessionID: UUID(), resumeSession: false,
                                                 model: nil, effort: nil, package: package)
        #expect(command.arguments == ["--acp", "--sync-session=off", "--disable-builtin-mcps"])
        #expect(command.environment["COPILOT_AUTO_UPDATE"] == "false")
        #expect(command.environment["COPILOT_CLI_DIST_DIR"] == package.path)
        let home = HarnessSandbox.home(workspace: workspace)
        #expect(command.environment["COPILOT_HOME"] == home.appendingPathComponent(".copilot").path)
        let windows = try RestrictedTokenSandbox().environment(provider: .copilot, workspace: workspace)
        #expect(windows["USERPROFILE"] == Self.native(home))
        #expect(windows["LOCALAPPDATA"] == Self.native(home.appendingPathComponent("AppData/Local", isDirectory: true)))
        #expect(HarnessSandbox.policy(workspace: workspace, program: URL(fileURLWithPath: #"C:\copilot\copilot.exe"#), messenger: nil,
                                      package: package).readable.contains(package.path))
    }

    /// Copilot signs in with a code on GitHub's page, as on the Mac: `login --device-code`, with its home pointed at the
    /// login so the sign-in is kept there.
    @Test func copilotSignsInWithADeviceCode() throws {
        defer { cleanUp() }
        #expect(try HarnessProfileSignIn.arguments(for: .copilot, account: folder.appendingPathComponent(".copilot")) == ["login", "--device-code"])
        let profiles = HarnessProfileStore(root: folder)
        let login = try profiles.defaultProfile(.copilot)
        #expect(profiles.environment(login)["COPILOT_HOME"] == profiles.accountHome(login).path)
    }

    /// What a sign-in prints arrives while it still runs, so the code is shown before the person has entered it: here
    /// Windows PowerShell prints Copilot's line, then waits, as Copilot waits for the person, until the code was shown,
    /// and ends with status 3 if it never is.
    @Test func theSignInCodeArrivesWhileTheSignInRuns() async throws {
        defer { cleanUp() }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let shownFlag = Self.native(folder.appendingPathComponent("shown"))
        let script = "[Console]::Out.WriteLine('To authenticate, visit https://github.com/login/device and enter code ABCD-1234'); "
            + "[Console]::Out.Flush(); for ($i = 0; $i -lt 60; $i++) { if (Test-Path '\(shownFlag)') { exit 0 }; Start-Sleep 1 }; exit 3"
        var shown: [HarnessSignInChallenge] = []
        let ran = try await HarnessCommand.run(URL(fileURLWithPath: system + #"\System32\WindowsPowerShell\v1.0\powershell.exe"#),
                                               ["-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script],
                                               environment: ProcessInfo.processInfo.environment) { text in
            guard shown.isEmpty, let challenge = HarnessProfileLogin.challenge(provider: .copilot, text: text) else { return }
            shown.append(challenge)
            _ = FileManager.default.createFile(atPath: shownFlag, contents: Data())
        }
        #expect(ran.status == 0, "The code was shown while the sign-in still ran.")
        #expect(shown.map(\.code) == ["ABCD-1234"])
        #expect(shown.first?.url.absoluteString == "https://github.com/login/device")
    }

    /// Install downloads GitHub's zip for this PC, checks it against the release's SHA256SUMS.txt, unpacks it with
    /// Windows's own tar and publishes copilot.exe once its Authenticode signature checks out. The stand-in is a copy of
    /// ping.exe signed by the VM's test signer (NOODLE_TEST_AUTHENTICODE_SIGNED), which only this test trusts: Copilot's
    /// own check, pinned to GitHub, refuses it.
    @Test func installUnpacksGitHubsZipAndChecksItsSignature() async throws {
        defer { cleanUp() }
        let signed = ProcessInfo.processInfo.environment["NOODLE_TEST_AUTHENTICODE_SIGNED"].map { URL(fileURLWithPath: $0) }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let source = folder.appendingPathComponent("zip", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: signed ?? URL(fileURLWithPath: system + #"\System32\PING.EXE"#),
                                         to: source.appendingPathComponent("copilot.exe"))
        let archive = folder.appendingPathComponent("copilot.zip")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: system + #"\System32\tar.exe"#)
        tar.arguments = ["-a", "-cf", Self.native(archive), "-C", Self.native(source), "copilot.exe"]
        try tar.run()
        await tar.ended()
        #expect(tar.terminationStatus == 0)
        // A zip, not a gzip: what GitHub publishes for Windows.
        #expect(try Data(contentsOf: archive).prefix(2) == Data("PK".utf8))
        let digest = try HarnessDownloader.digest(archive, .sha256)
        let platform = HarnessPlatform.current.copilotName
        let downloader = HarnessDownloader(fetchData: { url, distribution in
            if url == distribution.latest { return Data(#"{"tag_name":"v1.0.129"}"#.utf8) }
            #expect(url.absoluteString == "https://github.com/github/copilot-cli/releases/download/v1.0.129/SHA256SUMS.txt")
            return Data("\(String(repeating: "0", count: 64))  copilot-\(platform).msi\n\(digest)  copilot-\(platform).zip\n".utf8)
        }, fetchFile: { url, destination, _, _, _ in
            #expect(url.absoluteString == "https://github.com/github/copilot-cli/releases/download/v1.0.129/copilot-\(platform).zip")
            try FileManager.default.copyItem(at: archive, to: destination)
        })
        let store = ManagedHarnessStore(root: folder.appendingPathComponent("Workspace", isDirectory: true))
        let staged = try #require(try await downloader.stage(.copilot, into: store))
        #expect(FileManager.default.fileExists(atPath: store.staging(staged.staging).appendingPathComponent("copilot.exe").path))

        let copilot = try #require(HarnessDistribution(.copilot))
        #expect(CopilotExecutableTrust.windowsPublisher == "GitHub, Inc.")
        if let signed {
            #expect(HarnessSignatureVerification.unmetAuthenticode(signed, publisher: CopilotExecutableTrust.windowsPublisher,
                                                                  checksRevocation: false) == "it is signed by “Noodle Test Signer”, not GitHub, Inc.")
            // The test's own signer in place of GitHub's, which Noodle never asks for.
            let testSigner = HarnessDistribution(provider: .copilot, executablePath: copilot.executablePath, isArchive: true,
                                                 latest: copilot.latest, hosts: copilot.hosts, version: copilot.version,
                                                 addresses: copilot.addresses, expectation: copilot.expectation) { _, executable in
                if let unmet = HarnessSignatureVerification.unmetAuthenticode(executable, publisher: "Noodle Test Signer", checksRevocation: false) {
                    throw HarnessSetupError(unmet)
                }
            }
            let published = try store.publish(.copilot, version: staged.version, staging: staged.staging, distribution: testSigner)
            #expect(published.lastPathComponent == "copilot.exe")
            #expect(store.executable(.copilot)?.path == published.path)
            #expect(store.versions(.copilot).map(\.text) == ["1.0.129"])
        } else {
            #expect(throws: (any Error).self) { try store.publish(.copilot, version: staged.version, staging: staged.staging) }
            #expect(store.versions(.copilot).isEmpty)
        }
    }

    /// copilot.exe's `--version` unpacks in a second copy of itself, started apart from its output, which ending the
    /// first leaves running with copilot.exe in use. Stopping meanwhile ends that copy too, so once stopping answers,
    /// an update or removal can replace copilot.exe. The stand-in is built by .NET's own C# compiler, which Windows has.
    @Test func stoppingWhileCopilotUnpacksEndsTheCopyThatUnpacks() async throws {
        defer { cleanUp() }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let compiler = try #require([#"\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#, #"\Microsoft.NET\Framework\v4.0.30319\csc.exe"#]
            .map { system + $0 }.first { FileManager.default.fileExists(atPath: $0) }, "Windows has .NET's C# compiler")
        let install = folder.appendingPathComponent("Install", isDirectory: true)
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("copilot.cs"), program = install.appendingPathComponent("copilot.exe")
        let started = install.appendingPathComponent("unpacking")
        try Data("""
        using System; using System.Diagnostics; using System.IO; using System.Threading;
        class Copilot { static int Main(string[] arguments) {
            string self = Process.GetCurrentProcess().MainModule.FileName;
            if (arguments.Length > 0 && arguments[0] == "--no-auto-update") {
                // What it unpacks, about 300 MB, is in memory meanwhile, which Windows takes a moment to let go of
                // once it is ended, after it has already left the job.
                byte[] package = new byte[256 << 20];
                for (int i = 0; i < package.Length; i += 4096) package[i] = 1;
                File.WriteAllText(Path.Combine(Path.GetDirectoryName(self), "unpacking"), Process.GetCurrentProcess().Id.ToString());
                // Well past the 10 seconds stopping may take, and short, so a failure holds up nothing for long.
                Thread.Sleep(15000);
                GC.KeepAlive(package);
                return 0;
            }
            var unpacking = new ProcessStartInfo(self, "--no-auto-update --version");
            unpacking.UseShellExecute = true;
            unpacking.WindowStyle = ProcessWindowStyle.Hidden;
            Process.Start(unpacking).WaitForExit();
            Console.WriteLine("1.0.129");
            return 0;
        } }
        """.utf8).write(to: source)
        let csc = Process()
        csc.executableURL = URL(fileURLWithPath: compiler)
        csc.arguments = ["/nologo", "/out:" + Self.native(program), Self.native(source)]
        csc.standardOutput = FileHandle.nullDevice
        try csc.run()
        await csc.ended()
        #expect(csc.terminationStatus == 0)

        let repository = WorkspaceRepository(rootURL: folder.appendingPathComponent("Workspace", isDirectory: true))
        let bot = try repository.createAgent(named: "James", harnessIdentifier: "copilot").agent
        let connection = SandboxedHarnessConnection(workspace: repository.directory(for: bot), profiles: repository.harnessProfiles,
                                                    messenger: nil, loginEnvironment: { _ in ProcessInfo.processInfo.environment },
                                                    prepareLogin: { _, _, _ in },
                                                    missingLogin: { HarnessSetupError("No login for \($0.displayName).") })
        var startReply: String?
        connection.startHarness(provider: .copilot, agentID: bot.id, executablePath: program.path, extendedAccess: false,
                                appsEnabled: false, sessionID: nil, resumeSession: false, modelIdentifier: nil,
                                effortIdentifier: nil) { _, error in startReply = error }
        var pid: DWORD?
        for _ in 0..<400 where pid == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            pid = (try? String(contentsOf: started, encoding: .utf8)).flatMap { DWORD($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let unpacking = try #require(pid, "Copilot's second copy began unpacking")
        let handle = try #require(OpenProcess(DWORD(SYNCHRONIZE | PROCESS_TERMINATE), false, unpacking),
                                  "Copilot's second copy still unpacked")
        defer { TerminateProcess(handle, 1); CloseHandle(handle) }
        let begun = Date()
        let (stillRunning, inUse): (Bool, Bool) = await withCheckedContinuation { done in
            connection.stop { _ in
                let running = WaitForSingleObject(handle, 0) == DWORD(WAIT_TIMEOUT)
                done.resume(returning: (running, (try? FileManager.default.removeItem(at: program)) == nil))
            }
        }
        #expect(!stillRunning, "Stopping answered while Copilot's second copy still unpacked")
        #expect(!inUse, "copilot.exe could be removed once stopping answered")
        #expect(Date().timeIntervalSince(begun) < 10, "The unpacking was ended, not waited out")
        #expect(startReply == "Runtime stopped while it started.")
    }
}
