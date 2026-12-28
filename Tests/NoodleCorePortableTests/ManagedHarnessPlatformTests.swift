// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
import XCTest

/// The copies of Claude Code and Codex Noodle installs, for each processor a vendor builds for, and how they stand beside
/// the person's own installation where a host names it, as Windows does. Nothing here reaches the network.
final class ManagedHarnessPlatformTests: XCTestCase {
    private let sha = String(repeating: "a", count: 64)

    /// Claude Code for Windows is the manifest's win32-x64 or win32-arm64 entry and one claude.exe, as Anthropic's
    /// bootstrap.ps1 reads them.
    func testClaudeCodeForEachWindowsProcessor() throws {
        for (platform, name) in [(HarnessPlatform.windowsX64, "win32-x64"), (.windowsARM64, "win32-arm64")] {
            let claude = HarnessDistribution.claudeCode(for: platform)
            XCTAssertEqual(claude.executablePath, "claude.exe")
            XCTAssertFalse(claude.isArchive)
            let release = try XCTUnwrap(claude.release(from: Data("2.1.300\n".utf8)))
            XCTAssertEqual(release.artifact.absoluteString, "https://downloads.claude.ai/claude-code-releases/2.1.300/\(name)/claude.exe")
            XCTAssertEqual(release.checksums?.absoluteString, "https://downloads.claude.ai/claude-code-releases/2.1.300/manifest.json")
            let other = name == "win32-x64" ? "win32-arm64" : "win32-x64"
            let manifest = Data(#"{"platforms":{"\#(name)":{"checksum":"\#(sha)","size":42},"\#(other)":{"checksum":"\#(String(repeating: "b", count: 64))"}}}"#.utf8)
            XCTAssertEqual(claude.expectation(release, manifest), .init(algorithm: .sha256, digest: sha, byteCount: 42))
            XCTAssertNil(claude.expectation(release, Data(#"{"platforms":{"darwin-arm64":{"checksum":"\#(sha)"}}}"#.utf8)),
                         "Another platform's checksum is not this one's.")
            XCTAssertTrue(claude.allows(release.artifact))
        }
    }

    /// Codex for Windows is OpenAI's package for the processor, checked against its SHA256SUMS, with bin\codex.exe in it,
    /// as OpenAI's install.ps1 reads them.
    func testCodexForEachWindowsProcessor() throws {
        for (platform, name) in [(HarnessPlatform.windowsX64, "x86_64-pc-windows-msvc"), (.windowsARM64, "aarch64-pc-windows-msvc")] {
            let codex = HarnessDistribution.codex(for: platform)
            XCTAssertEqual(codex.executablePath, "bin/codex.exe")
            XCTAssertTrue(codex.isArchive)
            let release = try XCTUnwrap(codex.release(from: Data(#"{"tag_name":"rust-v0.180.0"}"#.utf8)))
            XCTAssertEqual(release.version, "0.180.0")
            XCTAssertEqual(release.artifact.absoluteString,
                           "https://releases.openai.com/codex/releases/0.180.0/codex-package-\(name).tar.gz")
            XCTAssertEqual(release.checksums?.absoluteString, "https://releases.openai.com/codex/releases/0.180.0/codex-package_SHA256SUMS")
            let sums = Data("\(String(repeating: "c", count: 64))  codex-package-aarch64-apple-darwin.tar.gz\n\(sha)  codex-package-\(name).tar.gz\n".utf8)
            XCTAssertEqual(codex.expectation(release, sums)?.digest, sha)
            XCTAssertTrue(codex.allows(release.artifact))
        }
    }

    /// Copilot for Windows is GitHub's zip for the processor, checked against the release's SHA256SUMS.txt, with one
    /// copilot.exe in it, as GitHub's releases list them.
    func testCopilotForEachWindowsProcessor() throws {
        for (platform, name) in [(HarnessPlatform.windowsX64, "win32-x64"), (.windowsARM64, "win32-arm64")] {
            let copilot = HarnessDistribution.copilot(for: platform)
            XCTAssertEqual(copilot.executablePath, "copilot.exe")
            XCTAssertTrue(copilot.isArchive)
            let release = try XCTUnwrap(copilot.release(from: Data(#"{"tag_name":"v1.0.129"}"#.utf8)))
            XCTAssertEqual(release.version, "1.0.129")
            XCTAssertEqual(release.artifact.absoluteString,
                           "https://github.com/github/copilot-cli/releases/download/v1.0.129/copilot-\(name).zip")
            XCTAssertEqual(release.checksums?.absoluteString,
                           "https://github.com/github/copilot-cli/releases/download/v1.0.129/SHA256SUMS.txt")
            let sums = Data("\(String(repeating: "c", count: 64))  copilot-\(name).msi\n\(sha)  copilot-\(name).zip\n".utf8)
            XCTAssertEqual(copilot.expectation(release, sums)?.digest, sha)
            XCTAssertNil(copilot.expectation(release, Data("\(sha)  copilot-darwin-arm64.tar.gz\n".utf8)))
            XCTAssertTrue(copilot.allows(release.artifact))
        }
        XCTAssertEqual(HarnessPlatform.windowsARM64.copilotName, "win32-arm64")
    }

    /// Grok Build for Windows is xAI's grok-<version>-windows-<processor>.exe, one program as xAI's install.ps1 reads it.
    /// xAI publishes no checksum for it, so its Authenticode signature, from X Corp. as xAI's own unified installer for
    /// Windows requires, is the check.
    func testGrokBuildForEachWindowsProcessor() throws {
        for (platform, name) in [(HarnessPlatform.windowsX64, "windows-x86_64"), (.windowsARM64, "windows-aarch64")] {
            let grok = HarnessDistribution.grokBuild(for: platform)
            XCTAssertEqual(grok.executablePath, "grok.exe")
            XCTAssertFalse(grok.isArchive)
            let release = try XCTUnwrap(grok.release(from: Data("1.0.116\n".utf8)))
            XCTAssertEqual(release.version, "1.0.116")
            XCTAssertEqual(release.artifact.absoluteString, "https://x.ai/cli/grok-1.0.116-\(name).exe")
            XCTAssertNil(release.checksums)
            XCTAssertTrue(grok.allows(release.artifact))
        }
        XCTAssertEqual(GrokExecutableTrust.windowsPublisher, "X Corp.")
    }

    /// The Mac's downloads are as they were, and are what a Mac or Linux build picks.
    func testTheMacsReleasesAreUnchanged() throws {
        #if !os(Windows)
        XCTAssertEqual(HarnessPlatform.current, .macARM64)
        #endif
        let claude = HarnessDistribution.claudeCode(for: .macARM64)
        XCTAssertEqual(claude.executablePath, "claude")
        XCTAssertEqual(try XCTUnwrap(claude.release(from: Data("2.1.300".utf8))).artifact.absoluteString,
                       "https://downloads.claude.ai/claude-code-releases/2.1.300/darwin-arm64/claude")
        let codex = HarnessDistribution.codex(for: .macARM64)
        XCTAssertEqual(codex.executablePath, "bin/codex")
        XCTAssertEqual(try XCTUnwrap(codex.release(from: Data(#"{"tag_name":"rust-v0.180.0"}"#.utf8))).artifact.absoluteString,
                       "https://releases.openai.com/codex/releases/0.180.0/codex-package-aarch64-apple-darwin.tar.gz")
        let copilot = HarnessDistribution.copilot(for: .macARM64)
        XCTAssertEqual(copilot.executablePath, "copilot")
        XCTAssertEqual(try XCTUnwrap(copilot.release(from: Data(#"{"tag_name":"v1.0.129"}"#.utf8))).artifact.absoluteString,
                       "https://github.com/github/copilot-cli/releases/download/v1.0.129/copilot-darwin-arm64.tar.gz")
        let grok = HarnessDistribution.grokBuild(for: .macARM64)
        XCTAssertEqual(grok.executablePath, "grok")
        XCTAssertEqual(try XCTUnwrap(grok.release(from: Data("1.0.116\n".utf8))).artifact.absoluteString,
                       "https://x.ai/cli/grok-1.0.116-macos-aarch64")
    }

    #if !os(Windows)
    /// Copilot unpacks its package under the platform it was built for, which on Windows may be x64 emulated on an ARM PC
    /// or on Linux neither Mac nor Windows: the folder of the version it reports is found whichever it is.
    func testCopilotsPackageIsFoundUnderThePlatformItWasBuiltFor() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copilot-unpack-\(UUID())").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("copilot")
        try Data(#"""
        #!/bin/sh
        mkdir -p "$COPILOT_CACHE_HOME/pkg/linux-x64/1.0.129" "$COPILOT_CACHE_HOME/pkg/linux-x64/1.0.128"
        touch "$COPILOT_CACHE_HOME/pkg/linux-x64/1.0.129/index.js"
        echo 'GitHub Copilot CLI 1.0.129.'
        """#.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let cache = CopilotLaunch.cacheHome(root: root)
        XCTAssertEqual(try CopilotLaunch.package(executable: executable, cacheHome: cache, environment: [:]),
                       cache.appendingPathComponent("pkg/linux-x64/1.0.129", isDirectory: true))
    }
    #endif

    /// Where a host names the person's own installation, as Windows does, Noodle's copy stands beside it by the Mac's
    /// rules: the person's own wins, Noodle's runs where they have none or chose it, and a named path is kept as given.
    func testNoodlesCopyBesideANamedInstallation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ManagedHarnessStore(root: root)
        let distribution = try XCTUnwrap(HarnessDistribution(.claudeCode))
        let copy = store.folder(.claudeCode).appendingPathComponent("2.1.300").appendingPathComponent(distribution.executablePath)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: copy)
        #if !os(Windows)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.path)
        #endif
        let own = "/home/ada/.local/bin//claude"

        XCTAssertEqual(HarnessDiscovery(fixed: [.claudeCode: own]).discover(.claudeCode).executablePath, own)
        XCTAssertNil(HarnessDiscovery(fixed: [:]).discover(.claudeCode).executablePath, "Without a store nothing else is found.")
        XCTAssertEqual(HarnessDiscovery(fixed: [.claudeCode: own], managedHarnesses: store).discover(.claudeCode).executablePath, own)
        let none = HarnessDiscovery(fixed: [:], managedHarnesses: store).discover(.claudeCode)
        XCTAssertEqual(none.executablePath, store.executable(.claudeCode)?.path)
        XCTAssertTrue(store.manages(none))

        try store.setPreferred(true, for: .claudeCode)
        let chosen = HarnessDiscovery(fixed: [.claudeCode: own], managedHarnesses: store).discover(.claudeCode)
        XCTAssertEqual(chosen.executablePath, store.executable(.claudeCode)?.path)
        HarnessDiscovery(fixed: [.claudeCode: own], managedHarnesses: store).removeSupersededManagedHarnesses()
        XCTAssertNotNil(store.executable(.claudeCode), "A chosen copy is kept beside the person's own.")

        try store.setPreferred(false, for: .claudeCode)
        HarnessDiscovery(fixed: [.claudeCode: own], managedHarnesses: store).removeSupersededManagedHarnesses()
        XCTAssertNil(store.executable(.claudeCode), "Unchosen, it goes once the person has their own, as on a Mac.")
    }
}
