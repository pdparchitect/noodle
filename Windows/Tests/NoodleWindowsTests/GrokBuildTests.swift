import Foundation
@testable import NoodleCore
@testable import NoodleHarnessExecution
import NoodleRuntime
import Testing
@testable import NoodleWindowsApp

/// xAI's Grok Build on this PC, as on the Mac. Nothing here reaches the network or runs Grok: releases are stand-ins
/// served from memory, and what prints a sign-in link is Windows PowerShell.
@MainActor
struct GrokBuildTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("grok-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private static func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

    /// Grok Build is one of this PC's harnesses, found where xAI's installer for Windows puts it, which Install
    /// Manually… runs, and Noodle installs its own copy too. It is on for a new install, as on the Mac.
    @Test func grokBuildIsAHarnessOnAsOnTheMac() throws {
        defer { cleanUp() }
        let grok = try #require(LocalRuntime.harnesses.first { $0.provider == .grokBuild })
        #expect(grok.program == "grok.exe")
        #expect(grok.folder.variable == "USERPROFILE" && grok.folder.path == ".grok/bin")
        #expect(grok.vendor == "xAI")
        #expect(grok.installer?.absoluteString == "https://x.ai/cli/install.ps1")
        #expect(LocalHarnessInstaller.command(.grokBuild, installedAt: nil) == "irm https://x.ai/cli/install.ps1 | iex")
        #expect(LocalHarnessInstaller.command(.grokBuild, installedAt: #"C:\Users\Ada\.grok\bin\grok.exe"#) == "grok update")
        #expect(grok.guide.command == "irm https://x.ai/cli/install.ps1 | iex")
        #expect(HarnessProvider.grokBuild.supportsManagedInstallation)
        #expect(HarnessDistribution(.grokBuild)?.executablePath == "grok.exe")
        let suite = "GrokBuildTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        let runtime = try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                       credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults, findOwn: { [:] })
        #expect(runtime.offeredHarnesses == [.codex, .claudeCode, .muse, .grokBuild])
        #expect(runtime.harnessLogins[.grokBuild] != nil)
    }

    /// A bot's Grok Build runs as on the Mac, in the bot's own folders as Windows names them, with its own sandbox and
    /// its helper off: the bot already runs in Noodle's.
    @Test func aBotsGrokBuildRunsInItsOwnFoldersWithItsOwnSandboxOff() throws {
        defer { cleanUp() }
        let workspace = folder.appendingPathComponent("Agents/0a/workspace", isDirectory: true)
        let command = try HarnessSandbox.command(provider: .grokBuild, workspace: workspace, sessionID: UUID(), resumeSession: false,
                                                 model: "grok-build", effort: "low")
        #expect(command.arguments == ["agent", "--no-leader", "--model", "grok-build", "--reasoning-effort", "low", "stdio"])
        #expect(command.environment["GROK_SANDBOX"] == "off")
        #expect(command.environment["GROK_MEMORY"] == "0")
        #expect(command.environment["GROK_DISABLE_AUTOUPDATER"] == "1")
        let home = HarnessSandbox.home(workspace: workspace)
        #expect(command.environment["GROK_HOME"] == home.appendingPathComponent(".grok").path)
        let windows = try RestrictedTokenSandbox().environment(provider: .grokBuild, workspace: workspace)
        #expect(windows["USERPROFILE"] == Self.native(home))
        // Git for Windows stands in for the MinGit xAI's installer brings.
        #expect(windows["PATH"]?.contains(#"\Git\cmd"#) == true)
    }

    /// A bot is given its own copy of the login's auth.json in its home, where GROK_HOME points.
    @Test func aBotGetsItsOwnCopyOfTheLogin() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Agents"), withIntermediateDirectories: true)
        let layout = AgentStorageLayout(package: folder.appendingPathComponent("Agents/bot"))
        try layout.create()
        let loginHome = folder.appendingPathComponent("login", isDirectory: true)
        try FileManager.default.createDirectory(at: loginHome.appendingPathComponent(".grok"), withIntermediateDirectories: true)
        let login = Data(#"{"access_token":"stand-in"}"#.utf8)
        try login.write(to: loginHome.appendingPathComponent(".grok/auth.json"))
        try RestrictedHarnessStorage.prepare(provider: .grokBuild, workspace: layout.workspace, loginHome: loginHome, secret: { _, _ in nil })
        #expect(try Data(contentsOf: HarnessSandbox.home(workspace: layout.workspace).appendingPathComponent(".grok/auth.json")) == login)
    }

    /// Grok Build signs in with a code on xAI's page, as on the Mac: `login --device-auth`, with GROK_HOME pointed at the
    /// login so the sign-in is kept there, and the link with its code shown as soon as Grok prints it.
    @Test func grokBuildSignsInWithADeviceCode() async throws {
        defer { cleanUp() }
        #expect(try HarnessProfileSignIn.arguments(for: .grokBuild, account: folder.appendingPathComponent(".grok")) == ["login", "--device-auth"])
        let profiles = HarnessProfileStore(root: folder)
        let login = try profiles.defaultProfile(.grokBuild)
        #expect(profiles.environment(login)["GROK_HOME"] == profiles.accountHome(login).path)

        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let shownFlag = Self.native(folder.appendingPathComponent("shown"))
        let script = "[Console]::Out.WriteLine('Open this link to sign in:'); "
            + "[Console]::Out.WriteLine('https://accounts.x.ai/oauth2/device?user_code=GROK-1234'); [Console]::Out.Flush(); "
            + "for ($i = 0; $i -lt 60; $i++) { if (Test-Path '\(shownFlag)') { exit 0 }; Start-Sleep 1 }; exit 3"
        var shown: [HarnessSignInChallenge] = []
        let ran = try await HarnessCommand.run(URL(fileURLWithPath: system + #"\System32\WindowsPowerShell\v1.0\powershell.exe"#),
                                               ["-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script],
                                               environment: ProcessInfo.processInfo.environment) { text in
            guard shown.isEmpty, let challenge = HarnessProfileLogin.challenge(provider: .grokBuild, text: text) else { return }
            shown.append(challenge)
            _ = FileManager.default.createFile(atPath: shownFlag, contents: Data())
        }
        #expect(ran.status == 0, "The code was shown while the sign-in still ran.")
        #expect(shown.map(\.code) == ["GROK-1234"])
        #expect(shown.first?.url.host == "accounts.x.ai")
    }

    /// Install downloads xAI's grok.exe for this PC and publishes it once its Authenticode signature checks out: xAI
    /// publishes no checksum for it. The stand-in is a copy of ping.exe signed by the VM's test signer
    /// (NOODLE_TEST_AUTHENTICODE_SIGNED), which only this test trusts: Grok Build's own check, pinned to X Corp., refuses it.
    @Test func installChecksXCorpsSignature() async throws {
        defer { cleanUp() }
        let signed = ProcessInfo.processInfo.environment["NOODLE_TEST_AUTHENTICODE_SIGNED"].map { URL(fileURLWithPath: $0) }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let program = signed ?? URL(fileURLWithPath: system + #"\System32\PING.EXE"#)
        let name = HarnessPlatform.current == .windowsARM64 ? "windows-aarch64" : "windows-x86_64"
        let downloader = HarnessDownloader(fetchData: { url, distribution in
            #expect(url == distribution.latest)
            #expect(url.absoluteString == "https://x.ai/cli/stable")
            return Data("1.0.116\n".utf8)
        }, fetchFile: { url, destination, _, _, _ in
            #expect(url.absoluteString == "https://x.ai/cli/grok-1.0.116-\(name).exe")
            try FileManager.default.copyItem(at: program, to: destination)
        })
        let store = ManagedHarnessStore(root: folder.appendingPathComponent("Workspace", isDirectory: true))
        let staged = try #require(try await downloader.stage(.grokBuild, into: store))
        #expect(staged.version == "1.0.116")
        #expect(FileManager.default.fileExists(atPath: store.staging(staged.staging).appendingPathComponent("grok.exe").path))

        let grok = try #require(HarnessDistribution(.grokBuild))
        #expect(GrokExecutableTrust.windowsPublisher == "X Corp.")
        if let signed {
            #expect(HarnessSignatureVerification.unmetAuthenticode(signed, publisher: GrokExecutableTrust.windowsPublisher,
                                                                  checksRevocation: false) == "it is signed by “Noodle Test Signer”, not X Corp.")
            #expect(throws: (any Error).self) { try store.publish(.grokBuild, version: staged.version, staging: staged.staging) }
            // The test's own signer in place of X Corp., which Noodle never asks for.
            let testSigner = HarnessDistribution(provider: .grokBuild, executablePath: grok.executablePath, isArchive: false,
                                                 latest: grok.latest, hosts: grok.hosts, version: grok.version,
                                                 addresses: grok.addresses, expectation: grok.expectation) { _, executable in
                if let unmet = HarnessSignatureVerification.unmetAuthenticode(executable, publisher: "Noodle Test Signer", checksRevocation: false) {
                    throw HarnessSetupError(unmet)
                }
            }
            let staged = try #require(try await downloader.stage(.grokBuild, into: store))
            let published = try store.publish(.grokBuild, version: staged.version, staging: staged.staging, distribution: testSigner)
            #expect(published.lastPathComponent == "grok.exe")
            #expect(store.executable(.grokBuild)?.path == published.path)
            #expect(store.versions(.grokBuild).map(\.text) == ["1.0.116"])
        } else {
            #expect(throws: (any Error).self) { try store.publish(.grokBuild, version: staged.version, staging: staged.staging) }
            #expect(store.versions(.grokBuild).isEmpty)
        }
    }
}
