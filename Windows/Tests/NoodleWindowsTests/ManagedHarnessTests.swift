// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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

    /// A runtime in this test's folder, whose person has `own` installed, its bots on `bots` where given.
    private func runtime(own: [HarnessProvider: String] = [:], defaults: UserDefaults = .standard,
                         bots: StandInBots? = nil) throws -> LocalRuntime {
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        return try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults,
                                discovery: HarnessDiscovery(fixed: own, managedHarnesses: store),
                                makeProcess: bots.map { bots in { bots.make($0) } })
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

    /// Runs a copy of Windows's ping.exe as `executable`, standing in for a bot's harness.
    private func run(as executable: URL, pingCount: Int = 60) throws -> Process {
        try? FileManager.default.removeItem(at: executable)
        try program(at: executable)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-n", String(pingCount), "127.0.0.1"]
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

    /// Installers can add programs after Noodle starts, without changing the PATH it inherited.
    @Test func discoveryChecksInstallerFoldersBeforeTheOriginalPath() throws {
        defer { cleanUp() }
        let home = folder.resolvingSymlinksInPath()
        let local = home.appendingPathComponent("Local Data")
        let first = home.appendingPathComponent("First"), second = home.appendingPathComponent("Second")
        let discovery = HarnessDiscovery(managedHarnesses: store, environment: [
            "USERPROFILE": home.path, "LOCALAPPDATA": local.path, "Path": "\(first.path);\(second.path)"
        ])
        let programs: [(HarnessProvider, URL)] = [
            (.claudeCode, home.appendingPathComponent(".local/bin/claude.exe")),
            (.codex, local.appendingPathComponent("Programs/OpenAI/Codex/bin/codex.exe")),
            (.grokBuild, home.appendingPathComponent(".grok/bin/grok.exe")),
            (.antigravity, local.appendingPathComponent("agy/bin/agy.exe")),
            (.copilot, local.appendingPathComponent("GitHubCopilotCLI/copilot.exe")),
            (.devin, local.appendingPathComponent("devin/cli/bin/devin.exe"))
        ]
        let managed = try place(.claudeCode, "2.1.300")
        #expect(discovery.discover(.claudeCode).executablePath == managed.path)
        for (provider, installed) in programs {
            let fallback = second.appendingPathComponent(installed.lastPathComponent)
            let earlier = first.appendingPathComponent(installed.lastPathComponent)
            try program(at: fallback)
            #expect(discovery.discover(provider).executablePath == fallback.path)
            try program(at: earlier)
            #expect(discovery.ownExecutable(provider)?.path == earlier.path)
            try program(at: installed)
            #expect(discovery.discover(provider).executablePath == installed.path)
        }
        try store.setPreferred(true, for: .claudeCode)
        #expect(discovery.discover(.claudeCode).executablePath == managed.path)
        #expect(discovery.ownExecutable(.claudeCode)?.path == home.appendingPathComponent(".local/bin/claude.exe").path)
        #expect(!discovery.allowsHostDiscovery(for: .grokBuild))
    }

    @Test func discoveryUsesPathWithoutInstallerVariablesOnlyForWindowsHarnesses() throws {
        defer { cleanUp() }
        let discovery = HarnessDiscovery(environment: ["PATH": folder.path])
        for name in ["codex", "fx", "opencode", "muse"] {
            try program(at: folder.appendingPathComponent("\(name).exe"))
        }
        #expect(discovery.discover().filter(\.isAvailable).map(\.provider) == [.codex])
    }

    /// Never run a self-updating launcher, including one on the PATH.
    @Test func discoveryFollowsMusesVersionPointerEachTime() throws {
        defer { cleanUp() }
        let local = folder.resolvingSymlinksInPath()
        let muse = local.appendingPathComponent("Programs/muse")
        let discovery = HarnessDiscovery(environment: ["LOCALAPPDATA": local.path, "PATH": local.path])
        try program(at: local.appendingPathComponent("muse.exe"))
        try program(at: muse.appendingPathComponent("muse.exe"))
        #expect(discovery.ownExecutable(.muse) == nil)
        let pointer = muse.appendingPathComponent(".muse-version")
        for version in ["1.5.5-R11585.1", "1.5.6-R11586.1"] {
            try file(pointer, "\(version)\r\n")
            #expect(discovery.ownExecutable(.muse) == nil)
            let native = muse.appendingPathComponent("muse-bin-\(version).exe")
            try program(at: native)
            #expect(discovery.discover(.muse).executablePath == native.path)
        }
        try file(pointer, "../invalid")
        #expect(discovery.ownExecutable(.muse) == nil)
    }

    private func program(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        try FileManager.default.copyItem(at: URL(fileURLWithPath: system + #"\System32\PING.EXE"#), to: url)
    }

    /// The runtime uses the same discovery for Check Again and for restarting bots after an update.
    @Test func runtimeRefreshesMusesProgramBeforeReleasingBots() async throws {
        defer { cleanUp() }
        let local = folder.resolvingSymlinksInPath()
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try file(messenger)
        let runtime = try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                       credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults,
                                       discovery: HarnessDiscovery(managedHarnesses: store, environment: ["LOCALAPPDATA": local.path]))
        func found() -> String? { runtime.coordinator.installations.first { $0.provider == .muse }?.executablePath }
        func install(_ version: String) throws -> String {
            let muse = local.appendingPathComponent("Programs/muse")
            let native = muse.appendingPathComponent("muse-bin-\(version).exe")
            try program(at: native)
            try file(muse.appendingPathComponent(".muse-version"), version)
            return native.path
        }
        #expect(found() == nil)
        let first = try install("1.5.5-R11585.1")
        await runtime.coordinator.refreshInstallations()
        #expect(found() == first)
        let release = try await runtime.holdBots(on: .muse)
        let next = try install("1.5.6-R11586.1")
        release()
        #expect(found() == next)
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
        #expect(HarnessDistribution(.copilot)?.executablePath == "copilot.exe")
        #expect(HarnessDistribution(.grokBuild)?.executablePath == "grok.exe")
        #expect(HarnessDistribution(.fx) == nil, "Windows installs only the harnesses it runs.")
    }

    /// Old versions go, but never one a bot still runs, nor the tools beside its executable: Windows deletes no running
    /// program, and would let its folder be moved away. It goes at a later prune, once nothing runs from it.
    @Test func pruningLeavesARunningVersionWholeAndRemovesItLater() async throws {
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
        await bot.ended()
        try await Task.sleep(for: .milliseconds(500))
        store.prune(.codex)
        #expect(store.versions(.codex).map(\.text) == ["0.180.0", "0.181.0"])
    }

    /// Installing the version a bot runs again replaces its folder whole: Windows deletes no running program, so the old
    /// folder is moved aside, the bot keeping it, rather than deleted around the program and left half there.
    @Test func reinstallingTheVersionABotRunsReplacesItsFolderWhole() throws {
        defer { cleanUp() }
        let running = try place(.claudeCode, "2.1.300")
        let bot = try run(as: running)
        defer { if bot.isRunning { bot.terminate() } }
        let id = UUID(), again = Data("MZ the same release again".utf8)
        try FileManager.default.createDirectory(at: store.staging(id), withIntermediateDirectories: true)
        try again.write(to: store.staging(id).appendingPathComponent("claude.exe"))
        let claude = HarnessDistribution.claudeCode
        // The stand-in release passes as signed: no vendor signed it.
        let unchecked = HarnessDistribution(provider: claude.provider, executablePath: claude.executablePath, isArchive: false,
                                            latest: claude.latest, hosts: claude.hosts, version: claude.version,
                                            addresses: claude.addresses, expectation: claude.expectation, verify: { _, _ in })

        let published = try store.publish(.claudeCode, version: "2.1.300", staging: id, running: { [] }, distribution: unchecked)

        #expect(try Data(contentsOf: published) == again)
        #expect(!FileManager.default.fileExists(atPath: published.deletingLastPathComponent().appendingPathComponent("codex-path/rg.exe").path),
                "The folder is the new one only.")
        #expect(store.versions(.claudeCode).map(\.text) == ["2.1.300"])
        #expect(bot.isRunning)
    }

    /// Removing Noodle's copy, or one version of it, moves its folder aside whole before deleting it, as replacing one
    /// does: Windows deletes no running program, so deleting in place would leave half a folder, the program and no tools.
    /// Right after the program starts, Windows can refuse the move for a moment; removal tries again, off the main actor.
    @Test func removingACopyABotRunsTakesItAwayWhole() async throws {
        defer { cleanUp() }
        let older = try place(.codex, "0.170.0")
        let newer = try place(.codex, "0.180.0")
        let bot = try run(as: older)
        defer { if bot.isRunning { bot.terminate() } }

        try await store.removeWhenFree(.codex, version: "0.170.0")
        #expect(!FileManager.default.fileExists(atPath: older.deletingLastPathComponent().deletingLastPathComponent().path))
        #expect(store.versions(.codex).map(\.text) == ["0.180.0"])
        #expect(bot.isRunning)

        let other = try run(as: newer)
        defer { if other.isRunning { other.terminate() } }
        try await ManagedHarnessInstaller(store: store).remove(.codex)
        #expect(!FileManager.default.fileExists(atPath: store.folder(.codex).path))
        #expect(store.versions(.codex).isEmpty)
        #expect(other.isRunning)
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
        await tar.ended()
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

    /// Noodle's copy is checked again each time a bot starts on it, as the Mac's Agent Host does, so one changed since it
    /// was installed, here replaced by a copy of Windows's ping.exe, which carries no signature, is refused with the
    /// reason. It never runs: the check comes first.
    @Test func aManagedCopyThatNoLongerVerifiesIsRefusedAtStart() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let copy = try place(.claudeCode, "2.1.300")
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: system + #"\System32\PING.EXE"#), to: copy)
        let runtime = try runtime(defaults: defaults)
        defer { runtime.coordinator.stopAll() }
        #expect(runtime.installation(.claudeCode).executablePath == copy.path)
        let ada = try runtime.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.claudeCode.rawValue).agent

        runtime.coordinator.start(agent: ada, repository: runtime.repository)

        var detail = ""
        for _ in 0..<200 {
            detail = runtime.coordinator.snapshot(for: ada.id).detail
            if detail.contains("signature") { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(detail.contains("Claude Code’s Anthropic signature could not be verified: it is not signed"), "\(detail)")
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
                                              ownExecutable: { _ in nil }, elevated: false) { _, _, _, _ in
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

        try await installer.remove(.claudeCode)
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
                                              ownExecutable: { _ in nil }, elevated: false)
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
        let installer = LocalHarnessInstaller(managed: ManagedHarnessInstaller(store: store), ownExecutable: { _ in own.path },
                                              pauseBots: { provider in
            #expect(provider == .claudeCode)
            stopped = true
            bot.terminate()
            try await LocalRuntime.waitUntilNotRunning(own.path)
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

    /// The bots of an update are held, not stopped: HubBots' check each second, which starts again a bot whose runtime
    /// went away, leaves them waiting, each saying why, until the update ends and they start again.
    @Test func botsHeldForAnUpdateWaitUntilItEnds() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let own = folder.appendingPathComponent("home/.local/bin/claude.exe")
        try file(own)
        let bots = StandInBots()
        let runtime = try runtime(own: [.claudeCode: own.path], defaults: defaults, bots: bots)
        defer { runtime.coordinator.stopAll() }
        let ada = try runtime.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.claudeCode.rawValue).agent
        runtime.coordinator.start(agent: ada, repository: runtime.repository)
        #expect(bots.started.count == 1)

        let release = try await runtime.holdBots(on: .claudeCode)
        #expect(bots.started.first?.stops == 1)
        runtime.coordinator.reconcile(agents: try runtime.repository.loadAgents(), repository: runtime.repository, immediately: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(bots.started.count == 1, "A held bot is not started again while its harness updates.")
        #expect(runtime.coordinator.heldAgents[ada.id] == "Held while Claude Code updates")
        #expect(runtime.coordinator.snapshot(for: ada.id).detail == "Held while Claude Code updates")

        release()
        #expect(runtime.coordinator.heldAgents.isEmpty)
        #expect(bots.started.count == 2, "Once the update ends, it starts again.")
    }

    /// Updates of two harnesses at once each hold only their own bots, each saying why: the one ending first lets its bots
    /// go and leaves the other's held until that update ends too.
    @Test func overlappingUpdatesHoldEachHarnesssBotsUntilItsOwnEnds() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let claude = folder.appendingPathComponent("home/.local/bin/claude.exe"), codex = folder.appendingPathComponent("home/bin/codex.exe")
        try file(claude)
        try file(codex)
        let bots = StandInBots()
        let runtime = try runtime(own: [.claudeCode: claude.path, .codex: codex.path], defaults: defaults, bots: bots)
        defer { runtime.coordinator.stopAll() }
        let ada = try runtime.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.claudeCode.rawValue).agent
        let bob = try runtime.repository.createAgent(named: "Bob", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        runtime.coordinator.start(agent: ada, repository: runtime.repository)
        runtime.coordinator.start(agent: bob, repository: runtime.repository)
        func starts(_ id: Foundation.UUID) -> Int { bots.started.filter { $0.configuration.id == id }.count }

        let releaseClaude = try await runtime.holdBots(on: .claudeCode)
        let releaseCodex = try await runtime.holdBots(on: .codex)
        #expect(runtime.coordinator.heldAgents == [ada.id: "Held while Claude Code updates", bob.id: "Held while Codex updates"])

        releaseCodex()
        runtime.coordinator.reconcile(agents: try runtime.repository.loadAgents(), repository: runtime.repository, immediately: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(runtime.coordinator.heldAgents == [ada.id: "Held while Claude Code updates"], "Claude Code still updates.")
        #expect(runtime.coordinator.snapshot(for: ada.id).detail == "Held while Claude Code updates")
        #expect(starts(ada.id) == 1)
        #expect(starts(bob.id) == 2, "Codex's bot starts again once its update ends.")

        releaseClaude()
        #expect(runtime.coordinator.heldAgents.isEmpty)
        #expect(starts(ada.id) == 2)
        #expect(starts(bob.id) == 2)
    }

    /// Removing one harness while another updates holds each harness's bots for its own reason, and the update ending
    /// first leaves the removal's bots held.
    @Test func aRemovalDuringAnotherHarnesssUpdateKeepsItsBotsHeld() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let claude = folder.appendingPathComponent("home/.local/bin/claude.exe")
        try file(claude)
        let bots = StandInBots()
        let runtime = try runtime(own: [.claudeCode: claude.path], defaults: defaults, bots: bots)
        defer { runtime.coordinator.stopAll() }
        let ada = try runtime.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.claudeCode.rawValue).agent
        let bob = try runtime.repository.createAgent(named: "Bob", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        runtime.coordinator.start(agent: ada, repository: runtime.repository)
        runtime.coordinator.start(agent: bob, repository: runtime.repository)

        let releaseRemoval = try await runtime.holdBots(on: .codex, while: .removal, program: { _ in false })
        let releaseUpdate = try await runtime.holdBots(on: .claudeCode)
        #expect(runtime.coordinator.heldAgents == [ada.id: "Held while Claude Code updates", bob.id: "Held while Codex is removed"])

        releaseUpdate()
        #expect(runtime.coordinator.heldAgents == [bob.id: "Held while Codex is removed"], "Codex is still being removed.")
        releaseRemoval()
        #expect(runtime.coordinator.heldAgents.isEmpty)
    }

    /// A bot at work finishes its turn before its harness updates. One still at work once the wait is over keeps working,
    /// and the update does not run: the card says which bot it waited for. A turn ending in time lets the update run.
    @Test func anUpdateWaitsForABotsTurnAndDoesNotRunWhileItWorks() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let own = folder.appendingPathComponent("home/.local/bin/claude.exe")
        try file(own)
        let bots = StandInBots()
        let runtime = try runtime(own: [.claudeCode: own.path], defaults: defaults, bots: bots)
        defer { runtime.coordinator.stopAll() }
        let ada = try runtime.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.claudeCode.rawValue).agent
        runtime.coordinator.start(agent: ada, repository: runtime.repository)
        let bot = try #require(bots.started.first)
        bot.work()
        var ran = 0
        let installer = LocalHarnessInstaller(managed: ManagedHarnessInstaller(store: runtime.managedHarnesses),
                                              ownExecutable: { _ in own.path },
                                              pauseBots: { try await runtime.holdBots(on: $0) }, elevated: false) { _, _, _, _ in
            ran += 1
            return (0, "Successfully updated")
        }

        runtime.updateWait = .milliseconds(300)
        installer.byVendor = [.claudeCode]
        await #expect {
            try await installer.install(.claudeCode) { _ in }
        } throws: {
            $0.localizedDescription == "Ada is still working, so Claude Code was not updated. Try again when Ada finishes."
        }
        #expect(ran == 0)
        #expect(bot.stops == 0, "Its turn was not cut short.")
        #expect(runtime.coordinator.heldAgents.isEmpty, "Nothing holds it once the update gave up.")

        runtime.updateWait = .seconds(30)
        installer.byVendor = [.claudeCode]
        Task { try? await Task.sleep(for: .milliseconds(200)); bot.finishTurn() }
        try await installer.install(.claudeCode) { _ in }
        #expect(ran == 1)
        #expect(bot.stops == 1)
        #expect(bots.started.count == 2, "It starts again after the update.")
        #expect(runtime.coordinator.heldAgents.isEmpty)
    }

    /// Cancel on the card ends an update's wait for a bot's turn at once, rather than once the wait is over: the bots are
    /// let go, the one at work keeps working, and the update does not run.
    @Test func cancellingAnUpdateEndsItsWaitAtOnce() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let own = folder.appendingPathComponent("home/.local/bin/claude.exe")
        try file(own)
        let bots = StandInBots()
        let runtime = try runtime(own: [.claudeCode: own.path], defaults: defaults, bots: bots)
        defer { runtime.coordinator.stopAll() }
        let ada = try runtime.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.claudeCode.rawValue).agent
        runtime.coordinator.start(agent: ada, repository: runtime.repository)
        let bot = try #require(bots.started.first)
        bot.work()
        var ran = 0
        let installer = LocalHarnessInstaller(managed: ManagedHarnessInstaller(store: runtime.managedHarnesses),
                                              ownExecutable: { _ in own.path },
                                              pauseBots: { try await runtime.holdBots(on: $0) }, elevated: false) { _, _, _, _ in
            ran += 1
            return (0, "Successfully updated")
        }
        runtime.updateWait = .seconds(20)
        installer.byVendor = [.claudeCode]

        let update = Task { try await installer.install(.claudeCode) { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        #expect(runtime.coordinator.heldAgents[ada.id] == "Held while Claude Code updates")
        let clock = ContinuousClock(), cancelled = clock.now
        update.cancel()
        await #expect(throws: CancellationError.self) { try await update.value }

        #expect(clock.now - cancelled < .seconds(10), "It ends well before the wait would.")
        #expect(ran == 0)
        #expect(runtime.coordinator.heldAgents.isEmpty)
        #expect(bot.stops == 0, "Its turn was not cut short.")
        bot.finishTurn()
        runtime.coordinator.reconcile(agents: try runtime.repository.loadAgents(), repository: runtime.repository, immediately: true)
        #expect(runtime.coordinator.snapshot(for: ada.id).phase == .ready, "Nothing holds it once its turn ends.")
        #expect(bot.stops == 0)
    }

    /// Waiting for a harness's program to end stops when its task is cancelled, well before the timeout.
    @Test func cancellingTheWaitForAProgramEndsItAtOnce() async throws {
        defer { cleanUp() }
        let program = folder.appendingPathComponent("home/.local/bin/claude.exe")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Keep the stand-in alive beyond the full wait, even on a slow runner.
        let bot = try run(as: program, pingCount: 180)
        defer { if bot.isRunning { bot.terminate() } }

        let wait = Task { try await LocalRuntime.waitUntilNotRunning(program.path, timeout: .seconds(120)) }
        try await Task.sleep(for: .milliseconds(300))
        let clock = ContinuousClock(), cancelled = clock.now
        wait.cancel()
        await #expect(throws: CancellationError.self) { try await wait.value }
        #expect(clock.now - cancelled < .seconds(60))
        #expect(bot.isRunning)
    }

    /// Remove holds the harness's bots, as an update does, and waits for their turns and for its program to end before it
    /// takes Noodle's copy away; then it lets them go. One still at work once the wait is over is named, and the copy stays.
    @Test func removingWaitsForTheBotsAndNamesOneStillWorking() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let copy = try place(.claudeCode, "2.1.300")
        let bots = StandInBots()
        let runtime = try runtime(defaults: defaults, bots: bots)
        defer { runtime.coordinator.stopAll() }
        #expect(runtime.installation(.claudeCode).executablePath == copy.path)
        let ada = try runtime.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.claudeCode.rawValue).agent
        runtime.coordinator.start(agent: ada, repository: runtime.repository)
        let bot = try #require(bots.started.first)
        bot.work()
        func remove() async -> Bool {
            await withCheckedContinuation { done in runtime.removeHarness(.claudeCode) { done.resume(returning: $0) } }
        }

        runtime.updateWait = .milliseconds(300)
        #expect(await remove() == false)
        #expect(runtime.harnessSetup.errors[.claudeCode] == "Ada is still working, so Claude Code was not removed. Try again when Ada finishes.")
        #expect(runtime.managedHarnesses.versions(.claudeCode).map(\.text) == ["2.1.300"])
        #expect(bot.stops == 0, "Its turn was not cut short.")
        #expect(runtime.coordinator.heldAgents.isEmpty)

        // The bot's harness, here ping.exe run as the copy's program, ends once the bot stops.
        let harness = try run(as: copy)
        defer { if harness.isRunning { harness.terminate() } }
        runtime.updateWait = .seconds(30)
        let seen = Seen()
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            bot.finishTurn()
            while bot.stops == 0 { try? await Task.sleep(for: .milliseconds(20)) }
            seen.held = runtime.coordinator.heldAgents[ada.id]
            seen.stillThere = FileManager.default.fileExists(atPath: copy.path)
            harness.terminate()
        }
        #expect(await remove())
        #expect(seen.held == "Held while Claude Code is removed")
        #expect(seen.stillThere, "Nothing is removed before its bots are held.")
        #expect(!FileManager.default.fileExists(atPath: runtime.managedHarnesses.folder(.claudeCode).path))
        #expect(runtime.harnessSetup.errors[.claudeCode] == nil)
        #expect(runtime.harnessSetup.activity[.claudeCode] == nil)
        #expect(runtime.coordinator.heldAgents.isEmpty)
    }

    /// Cancel on the card while Remove waits for a bot's turn ends the wait at once: the copy stays and the bots go free.
    @Test func cancellingARemovalLeavesTheCopy() async throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = try place(.claudeCode, "2.1.300")
        let bots = StandInBots()
        let runtime = try runtime(defaults: defaults, bots: bots)
        defer { runtime.coordinator.stopAll() }
        let ada = try runtime.repository.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.claudeCode.rawValue).agent
        runtime.coordinator.start(agent: ada, repository: runtime.repository)
        let bot = try #require(bots.started.first)
        bot.work()
        runtime.updateWait = .seconds(20)
        let clock = ContinuousClock(), seen = Seen()

        let removed = await withCheckedContinuation { done in
            runtime.removeHarness(.claudeCode) { done.resume(returning: $0) }
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                #expect(runtime.harnessSetup.activity[.claudeCode] != nil, "The card offers Cancel.")
                seen.cancelled = clock.now
                runtime.harnessSetup.cancel(.claudeCode)
            }
        }

        #expect(!removed)
        #expect(clock.now - (seen.cancelled ?? clock.now) < .seconds(10))
        #expect(runtime.managedHarnesses.versions(.claudeCode).map(\.text) == ["2.1.300"])
        #expect(runtime.harnessSetup.errors[.claudeCode] == nil)
        #expect(runtime.harnessSetup.activity[.claudeCode] == nil)
        #expect(runtime.coordinator.heldAgents.isEmpty)
        #expect(bot.stops == 0)
    }

    /// Install Manually… or Update that does not start leaves no vendor install waiting: the next install, such as an
    /// automatic update of Noodle's copy, would otherwise run the vendor's script unasked. FX cannot be installed on
    /// Windows, so nothing starts and nothing runs.
    @Test func aVendorInstallThatDidNotStartIsForgotten() throws {
        defer { cleanUp() }
        let suite = "ManagedHarnessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = try runtime(defaults: defaults)

        runtime.installHarness(.fx, byVendor: true)

        #expect(runtime.harnessSetup.activity[.fx] == nil)
        #expect(runtime.harnessInstaller.byVendor.isEmpty)
    }
}

/// What a test's own task saw, for the test to check once it is done.
@MainActor private final class Seen {
    var held: String?
    var stillThere = false
    var cancelled: ContinuousClock.Instant?
}

/// Bots' harnesses that run nothing, made by the runtime's own coordinator in place of the real ones.
@MainActor final class StandInBots {
    private(set) var started: [StandInBot] = []
    func make(_ launch: AgentRuntimeLaunch) -> any AgentRuntimeProcess {
        let bot = StandInBot(launch)
        started.append(bot)
        return bot
    }
}

/// Ready as soon as it starts; at work from `work()` until `finishTurn()`.
@MainActor final class StandInBot: @MainActor AgentRuntimeProcess {
    private let launch: AgentRuntimeLaunch
    var configuration: AgentRecord { launch.agent }
    private(set) var snapshot: AgentRuntimeSnapshot
    private(set) var isAlive = false
    var hasInterruptedWork: Bool { false }
    /// Whether it takes heartbeats while ready, and how many came.
    var takesHeartbeats = false
    private(set) var heartbeats = 0
    var canReceiveHeartbeat: Bool { takesHeartbeats && snapshot.phase == .ready }
    private(set) var stops = 0
    init(_ launch: AgentRuntimeLaunch) {
        self.launch = launch
        snapshot = AgentRuntimeSnapshot(agentID: launch.agent.id, phase: .offline, detail: "Stand-in")
    }
    func start() { isAlive = true; report(.ready) }
    func work() { report(.working) }
    func finishTurn() { report(.ready) }
    private func report(_ phase: AgentRuntimePhase) { snapshot.phase = phase; launch.onSnapshot(snapshot) }
    func stop(completion: @escaping (Bool) -> Void) { stops += 1; isAlive = false; completion(true) }
    func notify(immediately: Bool) -> UUID { UUID() }
    func promoteNotification(_ id: UUID) {}
    func heartbeat() { heartbeats += 1 }
    func wake() {}
    func organize() {}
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
