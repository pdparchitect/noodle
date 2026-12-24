import Foundation
@testable import NoodleCore
@testable import NoodleRuntime
import Testing
@testable import NoodleWindowsApp

/// The copies of Claude Code and Codex Noodle installs and keeps updated on this PC, as on the Mac. Nothing here reaches
/// the network or runs a harness: releases are stand-ins served from memory, the vendors' installers are never run, and
/// what runs while a version is replaced is a copy of Windows's own ping.exe.
@MainActor
struct ManagedHarnessTests {
    private let folder: URL
    private var store: ManagedHarnessStore { ManagedHarnessStore(root: folder.appendingPathComponent("Workspace", isDirectory: true)) }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("managed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    /// A runtime in this test's folder, whose person has `own` installed.
    private func runtime(own: [HarnessProvider: String] = [:], defaults: UserDefaults = .standard) throws -> LocalRuntime {
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        return try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults, findOwn: { own })
    }

    private func file(_ url: URL, _ text: String = "MZ stand-in") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// A version of Noodle's copy, with a tool beside its executable, as Codex's package has.
    private func place(_ provider: HarnessProvider, _ version: String) throws -> URL {
        let package = store.folder(provider).appendingPathComponent(version, isDirectory: true)
        let executable = package.appendingPathComponent(try #require(HarnessDistribution(provider)).executablePath)
        try file(executable)
        try file(package.appendingPathComponent("codex-path/rg.exe"))
        return executable
    }

    /// Runs a copy of Windows's ping.exe as `executable` for a minute, standing in for a bot's harness.
    private func run(as executable: URL) throws -> Process {
        try? FileManager.default.removeItem(at: executable)
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        try FileManager.default.copyItem(at: URL(fileURLWithPath: system + #"\System32\PING.EXE"#), to: executable)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-n", "60", "127.0.0.1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    /// A stand-in release: Claude Code `version`, its executable `content`, and its manifest's checksum for this PC.
    private func downloader(_ version: String, content: String = "MZ stand-in release") -> HarnessDownloader {
        let platform = HarnessPlatform.current == .windowsARM64 ? "win32-arm64" : "win32-x64"
        let digest = SHA256Digest.of(Data(content.utf8))
        return HarnessDownloader(fetchData: { url, _ in
            if url.lastPathComponent == "latest" { return Data(version.utf8) }
            #expect(url.absoluteString.hasSuffix("/\(version)/manifest.json"))
            return Data(#"{"platforms":{"\#(platform)":{"checksum":"\#(digest)","size":\#(content.utf8.count)}}}"#.utf8)
        }, fetchFile: { url, destination, _, _, progress in
            #expect(url.absoluteString == "https://downloads.claude.ai/claude-code-releases/\(version)/\(platform)/claude.exe")
            try Data(content.utf8).write(to: destination)
            progress(Int64(content.utf8.count), Int64(content.utf8.count))
        })
    }

    /// Stands in for the Authenticode check of the stand-in release, which no vendor signed, and publishes as the store
    /// does: into a folder of its own, the versions before it left as they are.
    private func publishUnchecked(_ store: ManagedHarnessStore) -> ManagedHarnessInstaller.Publish {
        { staged in
            let destination = store.folder(staged.provider).appendingPathComponent(staged.version, isDirectory: true)
            try FileManager.default.createDirectory(at: store.folder(staged.provider), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: store.staging(staged.staging), to: destination)
            store.prune(staged.provider)
            return destination.appendingPathComponent("claude.exe").path
        }
    }

    // MARK: The store

    /// A version is one whose executable is an .exe, Windows having no mode bits, and the newest is the one found.
    @Test func versionsAreTheirExecutablesAndTheNewestIsFound() throws {
        defer { cleanUp() }
        let older = try place(.codex, "0.170.0")
        let newer = try place(.codex, "0.180.0")
        try file(store.folder(.codex).appendingPathComponent("0.190.0/bin/codex"))
        try FileManager.default.createDirectory(at: store.folder(.codex).appendingPathComponent("not-a-version"), withIntermediateDirectories: true)
        #expect(store.versions(.codex).map(\.text) == ["0.170.0", "0.180.0"])
        #expect(store.executable(.codex) == newer)
        #expect(store.manages(.init(provider: .codex, executablePath: older.path)))
        // Windows spells the same file with either separator and in any case.
        #expect(store.manages(.init(provider: .codex, executablePath: older.path.replacingOccurrences(of: "/", with: "\\").uppercased())))
        #expect(!store.manages(.init(provider: .codex, executablePath: #"C:\Users\Ada\AppData\Local\Programs\OpenAI\Codex\bin\codex.exe"#)))
        #expect(HarnessDistribution(.claudeCode)?.executablePath == "claude.exe")
        #expect(HarnessDistribution(.copilot) == nil, "Windows installs only the harnesses it runs.")
    }

    /// Old versions go, but never one a bot still runs, nor the tools beside its executable: Windows deletes no running
    /// program, and would let its folder be moved away. It goes at a later prune, once nothing runs from it.
    @Test func pruningLeavesARunningVersionWholeAndRemovesItLater() throws {
        defer { cleanUp() }
        let running = try place(.codex, "0.170.0")
        for version in ["0.171.0", "0.180.0", "0.181.0"] { _ = try place(.codex, version) }
        let bot = try run(as: running)
        defer { if bot.isRunning { bot.terminate() } }

        store.prune(.codex)
        #expect(store.versions(.codex).map(\.text) == ["0.170.0", "0.180.0", "0.181.0"], "0.171.0 is idle and old; 0.170.0 runs.")
        #expect(ManagedHarnessStore.runningExecutables().contains { ManagedHarnessStore.comparable($0) == ManagedHarnessStore.comparable(running.path) })
        #expect(FileManager.default.fileExists(atPath: running.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("codex-path/rg.exe").path))

        bot.terminate()
        bot.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.5)
        store.prune(.codex)
        #expect(store.versions(.codex).map(\.text) == ["0.180.0", "0.181.0"])
    }

    /// Downloads in progress share Windows's lock on the staging folder, so a second one, or cleaning up, leaves theirs;
    /// once the last has let go, what was abandoned is swept.
    @Test func stagingLocksAcrossDownloads() async throws {
        defer { cleanUp() }
        var downloads = [try await downloader("2.1.300").stage(.claudeCode, into: store),
                         try await downloader("2.1.300").stage(.claudeCode, into: store)]
        let folders = downloads.compactMap { $0.map { store.staging($0.staging) } }
        #expect(folders.count == 2)
        store.removeAbandonedStaging()
        for staged in folders { #expect(FileManager.default.fileExists(atPath: staged.appendingPathComponent("claude.exe").path)) }
        downloads.removeAll()
        store.removeAbandonedStaging()
        for staged in folders { #expect(!FileManager.default.fileExists(atPath: staged.path)) }
    }

    /// Codex's package is unpacked with Windows's own tar after its checksum is checked.
    @Test func codexsPackageIsCheckedAndUnpackedWithWindowsTar() async throws {
        defer { cleanUp() }
        let source = folder.appendingPathComponent("package", isDirectory: true)
        try file(source.appendingPathComponent("bin/codex.exe"))
        try file(source.appendingPathComponent("codex-resources/codex-command-runner.exe"))
        let archive = folder.appendingPathComponent("codex.tar.gz")
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: system + #"\System32\tar.exe"#)
        tar.arguments = ["-czf", archive.withUnsafeFileSystemRepresentation { String(cString: $0!) }, "-C",
                         source.withUnsafeFileSystemRepresentation { String(cString: $0!) }, "bin", "codex-resources"]
        try tar.run()
        tar.waitUntilExit()
        #expect(tar.terminationStatus == 0)
        let digest = try HarnessDownloader.digest(archive, .sha256)
        func downloader(_ listed: String) -> HarnessDownloader {
            HarnessDownloader(fetchData: { url, distribution in
                if url == distribution.latest { return Data(#"{"tag_name":"rust-v0.180.0"}"#.utf8) }
                let name = distribution.release(from: Data(#"{"tag_name":"rust-v0.180.0"}"#.utf8))!.artifact.lastPathComponent
                #expect(name.hasSuffix("-pc-windows-msvc.tar.gz"))
                return Data("\(listed)  \(name)\n".utf8)
            }, fetchFile: { _, destination, _, _, _ in try FileManager.default.copyItem(at: archive, to: destination) })
        }
        let staged = try #require(try await downloader(digest).stage(.codex, into: store))
        let unpacked = store.staging(staged.staging)
        #expect(FileManager.default.fileExists(atPath: unpacked.appendingPathComponent("bin/codex.exe").path))
        #expect(FileManager.default.fileExists(atPath: unpacked.appendingPathComponent("codex-resources/codex-command-runner.exe").path))
        await #expect(throws: (any Error).self) { try await downloader(String(repeating: "0", count: 64)).stage(.codex, into: store) }
    }

    // MARK: Authenticode

    /// An executable no one signed is refused, by each vendor's check and by publishing, which discards the download.
    @Test func anUnsignedExecutableIsRefused() throws {
        defer { cleanUp() }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let unsigned = folder.appendingPathComponent("claude.exe")
        // Windows signs its own programs in a catalog, not in the file: a copy carries no signature.
        try FileManager.default.copyItem(at: URL(fileURLWithPath: system + #"\System32\PING.EXE"#), to: unsigned)
        #expect(HarnessSignatureVerification.unmetAuthenticode(unsigned, publisher: "Anthropic, PBC", checksRevocation: false)?
            .contains("not signed") == true)
        #expect(throws: (any Error).self) { try ClaudeExecutableTrust.verifySignature(unsigned) }
        #expect(throws: (any Error).self) { try CodexExecutableTrust.verifySignature(unsigned, identifier: "codex") }

        let id = UUID()
        try FileManager.default.createDirectory(at: store.staging(id), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: unsigned, to: store.staging(id).appendingPathComponent("claude.exe"))
        #expect(throws: (any Error).self) { try store.publish(.claudeCode, version: "2.1.300", staging: id) }
        #expect(store.versions(.claudeCode).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.staging(id).path), "A refused download is discarded.")
    }

    /// A program signed by someone else, with a chain Windows trusts, is refused by each vendor's check, which names who
    /// signed it; it passes only a check for its own signer, as a test can ask and Noodle never does. Microsoft Edge's
    /// signature stands in where Edge is installed, and so does a test signature where the VM's set-up made one
    /// (NOODLE_TEST_AUTHENTICODE_SIGNED, signed as Noodle Test Signer by a certificate trusted for the test only).
    @Test func aProgramSignedBySomeoneElseIsRefused() throws {
        var signed: [(URL, String)] = []
        let edge = URL(fileURLWithPath: #"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#)
        if FileManager.default.fileExists(atPath: edge.path) { signed.append((edge, "Microsoft Corporation")) }
        if let path = ProcessInfo.processInfo.environment["NOODLE_TEST_AUTHENTICODE_SIGNED"] {
            signed.append((URL(fileURLWithPath: path), "Noodle Test Signer"))
        }
        for (program, signer) in signed {
            #expect(HarnessSignatureVerification.unmetAuthenticode(program, publisher: signer, checksRevocation: false) == nil)
            let anthropic = HarnessSignatureVerification.unmetAuthenticode(program, publisher: ClaudeExecutableTrust.windowsPublisher,
                                                                          checksRevocation: false)
            #expect(anthropic == "it is signed by “\(signer)”, not Anthropic, PBC.")
            #expect(HarnessSignatureVerification.unmetAuthenticode(program, publisher: CodexExecutableTrust.windowsPublisher,
                                                                  checksRevocation: false) != nil)
        }
        #expect(ClaudeExecutableTrust.windowsPublisher == "Anthropic, PBC")
        #expect(CodexExecutableTrust.windowsPublisher == "OpenAI OpCo, LLC")
    }

    // MARK: Installing and choosing

    /// Install downloads the vendor's release into Noodle's copy, in the app itself, with no Agent Host. The person's own
    /// installation stays the one found until they choose Noodle's, and the choice holds once Noodle's is removed.
    @Test func installPublishesAndTheChosenCopyIsFound() async throws {
        defer { cleanUp() }
        let own = #"C:\Users\Ada\.local\bin\claude.exe"#
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = try runtime(own: [.claudeCode: own], defaults: defaults)
        let store = runtime.managedHarnesses
        let installer = LocalHarnessInstaller(managed: ManagedHarnessInstaller(store: store, downloader: downloader("2.1.300"),
                                                                                publish: publishUnchecked(store)),
                                              rescan: { [:] }, elevated: false) { _, _, _, _ in
            Issue.record("Install runs no vendor installer.")
            return (1, "")
        }
        var phases: [HarnessDownloadProgress.Phase] = []
        try await installer.install(.claudeCode) { phases.append($0.phase) }
        #expect(phases.contains(.installing))
        #expect(installer.versions(.claudeCode) == ["2.1.300"])
        let copy = try #require(store.executable(.claudeCode))

        #expect(runtime.installation(.claudeCode).executablePath == own, "The person's own wins, as on a Mac.")
        try installer.setPreferred(true, for: .claudeCode)
        let chosen = runtime.installation(.claudeCode)
        #expect(chosen.executablePath == copy.path)
        #expect(installer.manages(chosen))
        let found = await runtime.coordinator.rediscover(.claudeCode)
        #expect(found.executablePath == copy.path, "Bots start on the copy chosen.")

        try installer.remove(.claudeCode)
        #expect(runtime.installation(.claudeCode).executablePath == own)
        #expect(!installer.isPreferred(.claudeCode))
    }

    /// Without a stand-in, publishing checks the download's Authenticode signature in the app, and the stand-in release,
    /// which no one signed, is refused and leaves nothing behind.
    @Test func installRefusesAnUnsignedRelease() async throws {
        defer { cleanUp() }
        let store = store
        let installer = ManagedHarnessInstaller(store: store, downloader: downloader("2.1.300"),
                                                publish: ManagedHarnessInstaller.publishHere(store))
        do {
            try await installer.install(.claudeCode) { _ in }
            Issue.record("An unsigned release was installed.")
        } catch {
            #expect(error.localizedDescription.hasPrefix("Claude Code’s Anthropic signature could not be verified"))
        }
        #expect(store.versions(.claudeCode).isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: store.staging(UUID()).deletingLastPathComponent().path)) ?? []).isEmpty)
    }

    /// Keeping Noodle's copy updated installs the newer release beside the one a bot runs, which is left as it is until
    /// the bot restarts, and the harness is then found at the new one.
    @Test func keepingUpdatedReplacesAnOlderCopyBesideARunningOne() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let older = try place(.claudeCode, "2.1.200")
        let bot = try run(as: older)
        defer { if bot.isRunning { bot.terminate() } }
        let runtime = try runtime(defaults: defaults)
        #expect(runtime.coordinator.installations.first { $0.provider == .claudeCode }?.executablePath == older.path)

        let store = runtime.managedHarnesses
        let installer = LocalHarnessInstaller(managed: ManagedHarnessInstaller(store: store, downloader: downloader("2.1.300"),
                                                                                publish: publishUnchecked(store)),
                                              rescan: { [:] }, elevated: false)
        // The PC's own sign-in check, which finds this test's profile signed out; the version is checked all the same.
        let setup = HarnessSetupController(providers: runtime.harnessLogins, defaults: defaults,
                                           versionChecker: Versions(latest: "2.1.300"), installer: installer)
        await setup.updateManagedHarnesses(runtime.coordinator)
        for _ in 0..<100 where setup.activity[.claudeCode] != nil { try await Task.sleep(for: .milliseconds(50)) }

        let newer = store.folder(.claudeCode).appendingPathComponent("2.1.300/claude.exe")
        #expect(runtime.coordinator.installations.first { $0.provider == .claudeCode }?.executablePath == newer.path)
        #expect(store.versions(.claudeCode).map(\.text) == ["2.1.200", "2.1.300"])
        #expect(bot.isRunning, "The running copy was neither replaced nor stopped.")
        #expect(setup.errors[.claudeCode] == nil)
        #expect(setup.snapshots[.claudeCode]?.version?.installedVersion == "2.1.300")
    }

    /// Updating the person's own installation the vendor's way replaces its program in place, which Windows refuses while
    /// a bot runs it, as it would refuse such an update from the person themselves. So its bots stop for the update and
    /// start again after it; the stand-in update here copies over the program as a vendor's script would.
    @Test func updatingTheirOwnStopsTheBotsRunningIt() async throws {
        defer { cleanUp() }
        let own = folder.appendingPathComponent("home/.local/bin/claude.exe")
        try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bot = try run(as: own)
        defer { if bot.isRunning { bot.terminate() } }
        let update = Data("MZ the vendor's newer release".utf8)
        // What happens without pausing: Windows will not let the running program be replaced.
        #expect(throws: (any Error).self) { try update.write(to: own) }

        var stopped = false, started = false
        let installer = LocalHarnessInstaller(managed: ManagedHarnessInstaller(store: store), rescan: { [.claudeCode: own.path] },
                                              pauseBots: { provider in
            #expect(provider == .claudeCode)
            stopped = true
            bot.terminate()
            await LocalRuntime.waitUntilNotRunning(own.path)
            return { started = true }
        }, elevated: false) { _, _, _, command in
            #expect(command == "claude update")
            #expect(stopped && !started)
            do { try update.write(to: own); return (0, "Successfully updated") } catch { return (1, error.localizedDescription) }
        }
        installer.byVendor = [.claudeCode]
        try await installer.install(.claudeCode) { _ in }
        #expect(started)
        #expect(try Data(contentsOf: own) == update)
        #expect(installer.byVendor.isEmpty)
    }
}

/// The installed version is the copy's folder, and the vendor's latest is `latest`, with no harness run and nothing asked.
@MainActor private struct Versions: HarnessVersionChecking {
    let latest: String
    func check(_ installation: HarnessInstallation, previous: HarnessVersionReport?, forceLatest: Bool) async throws -> HarnessVersionReport {
        let version = URL(fileURLWithPath: try #require(installation.executablePath)).deletingLastPathComponent().lastPathComponent
        return HarnessVersionReport(installedVersion: version, latestVersion: latest)
    }
}

private enum SHA256Digest {
    static func of(_ data: Data) -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return (try? HarnessDownloader.digest(url, .sha256)) ?? ""
    }
}
