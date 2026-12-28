// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
import XCTest

/// Where Noodle runs each harness, and Devin, Antigravity and Muse Code as Windows has them, with what every host shares:
/// their downloads for each Windows processor, how each login is read and what takes its place. Nothing here reaches the
/// network.
final class HarnessSystemTests: XCTestCase {
    private var root: URL!
    private let sha = String(repeating: "a", count: 64)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("harness-system-\(UUID())", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Every harness runs on a Mac. Windows runs those with a Windows build: not FX, which has none, OpenCode, whose sign-in
    /// and bots' logins still need the Mac's Agent Host, or Apple Intelligence. Linux runs what noodled runs.
    func testWhereEachHarnessRuns() {
        XCTAssertEqual(HarnessProvider.allCases.filter { $0.systems.contains(.macOS) }, HarnessProvider.allCases)
        XCTAssertEqual(HarnessProvider.allCases.filter { $0.systems.contains(.windows) },
                       [.codex, .claudeCode, .muse, .grokBuild, .antigravity, .copilot, .devin])
        // Devin and Antigravity wait to be turned on, as Copilot does.
        XCTAssertEqual(HarnessProvider.allCases.filter(\.isOnByDefault), [.codex, .claudeCode, .muse, .grokBuild])
        XCTAssertEqual(HarnessProvider.allCases.filter { $0.systems.contains(.linux) }, [.codex, .claudeCode])
        #if os(Linux)
        XCTAssertEqual(HarnessSystem.current, .linux)
        #elseif os(Windows)
        XCTAssertEqual(HarnessSystem.current, .windows)
        #else
        XCTAssertEqual(HarnessSystem.current, .macOS)
        #endif
    }

    /// Devin for Windows is Cognition's zip for the processor, checked against the SHA-256 its version manifest gives,
    /// with bin\devin.exe in it, as Cognition's setup.ps1 reads them; Cognition signs it as Exafunction, Inc.
    func testDevinForEachWindowsProcessor() throws {
        for (platform, name) in [(HarnessPlatform.windowsX64, "x86_64-pc-windows"), (.windowsARM64, "aarch64-pc-windows")] {
            let devin = HarnessDistribution.devin(for: platform)
            XCTAssertEqual(devin.executablePath, "bin/devin.exe")
            XCTAssertTrue(devin.isArchive)
            let release = try XCTUnwrap(devin.release(from: Data(#"{"version":"3000.18.13"}"#.utf8)))
            let artifact = "https://static.devin.ai/cli/3000.18.13/devin-3000.18.13-\(name).zip"
            XCTAssertEqual(release.artifact.absoluteString, artifact)
            XCTAssertEqual(release.checksums?.absoluteString, "https://static.devin.ai/cli/3000.18.13/manifest.json")
            let manifest = Data(#"{"version":"3000.18.13","platforms":{"\#(name)":{"url":"\#(artifact)","sha256":"\#(sha)"},"aarch64-apple-darwin":{"url":"https://static.devin.ai/cli/3000.18.13/devin-3000.18.13-aarch64-apple-darwin.tar.gz","sha256":"\#(String(repeating: "b", count: 64))"}}}"#.utf8)
            XCTAssertEqual(devin.expectation(release, manifest)?.digest, sha)
            XCTAssertTrue(devin.allows(release.artifact))
        }
        XCTAssertEqual(DevinExecutableTrust.windowsPublisher, "Exafunction, Inc.")
    }

    /// Antigravity for Windows is agy.exe itself, which Google's manifest for the processor names with its SHA-512, as
    /// Google's install.ps1 reads it; Google signs it as Google LLC.
    func testAntigravityForEachWindowsProcessor() throws {
        let digest = String(repeating: "c", count: 128)
        for (platform, name, file) in [(HarnessPlatform.windowsX64, "windows_amd64", "windows-x64/cli_windows_x64.exe"),
                                       (.windowsARM64, "windows_arm64", "windows-arm/cli_windows_arm64.exe")] {
            let antigravity = HarnessDistribution.antigravity(for: platform)
            XCTAssertEqual(antigravity.executablePath, "agy.exe")
            XCTAssertFalse(antigravity.isArchive)
            XCTAssertEqual(antigravity.latest.absoluteString,
                           "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/\(name).json")
            let manifest = Data(#"{"version":"1.6.4","url":"https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.4-4620199824064512/\#(file)","sha512":"\#(digest)"}"#.utf8)
            let release = try XCTUnwrap(antigravity.release(from: manifest))
            XCTAssertEqual(release.version, "1.6.4")
            XCTAssertEqual(release.artifact.absoluteString, "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.4-4620199824064512/\(file)")
            XCTAssertEqual(antigravity.expectation(release, manifest), .init(algorithm: .sha512, digest: digest, byteCount: nil))
        }
        XCTAssertEqual(AntigravityExecutableTrust.windowsPublisher, "Google LLC")
    }

    /// Muse Code for Windows is the native muse-<processor>-windows.exe Meta's release manifest lists with its SHA-256 and
    /// size, as Meta's PowerShell launcher reads it; Meta signs it as Meta Platforms, Inc.
    func testMuseCodeForEachWindowsProcessor() throws {
        for (platform, key, file) in [(HarnessPlatform.windowsX64, "x86_windows", "muse-x86-windows.exe"),
                                      (.windowsARM64, "aarch64_windows", "muse-aarch64-windows.exe")] {
            let muse = HarnessDistribution.muse(for: platform)
            XCTAssertEqual(muse.executablePath, "muse.exe")
            XCTAssertFalse(muse.isArchive)
            let channel = Data(#"{"channel":"muse-stable","version":"1.5.5-R11585.1","state":"public"}"#.utf8)
            let release = try XCTUnwrap(muse.release(from: channel))
            let base = "https://lookaside.facebook.com/lookaside/muse/download/?channel=muse&version=1.5.5-R11585.1&file="
            XCTAssertEqual(release.artifact.absoluteString, base + file)
            XCTAssertEqual(release.checksums?.absoluteString, base + "manifest.json")
            let manifest = Data(#"{"version":"1.5.5-R11585.1","checksum_algorithm":"sha256","artifacts":{"\#(key)":{"url":"\#(base + file)","checksum":"\#(sha)","size":42},"aarch64_macos":{"url":"\#(base)muse-aarch64-macos","checksum":"\#(String(repeating: "b", count: 64))","size":7}}}"#.utf8)
            XCTAssertEqual(muse.expectation(release, manifest), .init(algorithm: .sha256, digest: sha, byteCount: 42))
        }
        XCTAssertEqual(MuseExecutableTrust.windowsPublisher, "Meta Platforms, Inc.")
    }

    /// The Mac's downloads of the three are as they were.
    func testTheMacsDownloadsOfTheThreeAreUnchanged() throws {
        let devin = HarnessDistribution.devin(for: .macARM64)
        XCTAssertEqual(devin.executablePath, "bin/devin")
        XCTAssertEqual(try XCTUnwrap(devin.release(from: Data(#"{"version":"3000.18.13"}"#.utf8))).artifact.absoluteString,
                       "https://static.devin.ai/cli/3000.18.13/devin-3000.18.13-aarch64-apple-darwin.tar.gz")
        let antigravity = HarnessDistribution.antigravity(for: .macARM64)
        XCTAssertEqual(antigravity.executablePath, "antigravity")
        XCTAssertTrue(antigravity.isArchive)
        XCTAssertTrue(antigravity.latest.absoluteString.hasSuffix("/manifests/darwin_arm64.json"))
        let muse = HarnessDistribution.muse(for: .macARM64)
        XCTAssertEqual(muse.executablePath, "muse")
        XCTAssertEqual(try XCTUnwrap(muse.release(from: Data(#"{"channel":"muse-stable","version":"1.5.5-R11585.1","state":"public"}"#.utf8)))
            .artifact.absoluteString, "https://lookaside.facebook.com/lookaside/muse/download/?channel=muse&version=1.5.5-R11585.1&file=muse-aarch64-macos")
    }

    /// Meta's launcher runs the native program its version pointer names, which is what runs, on a Mac and on Windows.
    func testMuseCodesNativeProgramIsTheOneItsLauncherNames() throws {
        try Data("1.5.5-R11585.1\n".utf8).write(to: root.appendingPathComponent(".muse-version"))
        #if os(Windows)
        XCTAssertEqual(try MuseExecutableTrust.native(in: root).lastPathComponent, "muse-bin-1.5.5-R11585.1.exe")
        #else
        XCTAssertEqual(try MuseExecutableTrust.native(in: root).lastPathComponent, "muse-bin-1.5.5-R11585.1")
        #endif
        try Data("../../elsewhere\n".utf8).write(to: root.appendingPathComponent(".muse-version"))
        XCTAssertThrowsError(try MuseExecutableTrust.native(in: root))
    }

    /// A bot's Devin, Antigravity and Muse Code run with the arguments and settings the Mac's Agent Host gives them.
    func testDevinAntigravityAndMuseRunAsOnTheMac() throws {
        XCTAssertEqual(DevinLaunch.arguments, ["acp", "--process-model", "in-process"])
        XCTAssertEqual(try AntigravityProtocol.launchArguments(conversationID: nil, model: nil),
                       ["--input-format", "stream-json", "--output-format", "stream-json", "--dangerously-skip-permissions",
                        "--print-timeout", "0s"])
        XCTAssertEqual(AntigravityProtocol.updatesOff, ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"])
        let workspace = root.appendingPathComponent("bot/workspace", isDirectory: true)
        let home = workspace.appendingPathComponent(".noodle/home", isDirectory: true)
        XCTAssertEqual(MuseProtocol.botEnvironment(home: home, workspace: workspace), [
            "XDG_CONFIG_HOME": home.appendingPathComponent(".config").path, "TBH_CREDENTIAL_BACKEND": "file",
            "XDG_DATA_HOME": workspace.appendingPathComponent(".noodle/muse/data").path,
            "XDG_STATE_HOME": workspace.appendingPathComponent(".noodle/muse/state").path,
            "XDG_RUNTIME_DIR": workspace.appendingPathComponent(".noodle/muse/run").path])
    }

    /// A Meta key in the person's environment takes the place of the login Muse Code saved: its sign-in and its check
    /// run without it. Other harnesses keep it.
    func testMuseCodeIsAskedWithoutMetasKey() throws {
        let profiles = HarnessProfileStore(root: root.appendingPathComponent("Workspace"))
        let login = try profiles.defaultProfile(.muse)
        let person = ["META_API_KEY": "m", "PATH": "/usr/bin:/bin"]
        let signIn = profiles.environment(login, over: person)
        XCTAssertNil(signIn["META_API_KEY"])
        XCTAssertEqual(signIn["TBH_CREDENTIAL_BACKEND"], "file")
        XCTAssertEqual(profiles.environment(try profiles.defaultProfile(.claudeCode), over: person)["META_API_KEY"], "m")
    }

    /// Muse Code's login is read from its file, as the Mac's Agent Host reads it, whatever key the person has.
    @MainActor func testMuseCodesLoginIsReadFromItsFile() async throws {
        let profiles = HarnessProfileStore(root: root.appendingPathComponent("Workspace"))
        let login = try profiles.defaultProfile(.muse)
        let environment = profiles.environment(login, over: ["META_API_KEY": "m"])
        let read = { await HarnessLoginReading.read(.muse, loginHome: profiles.loginHome(login), storageRoot: self.root, program: nil,
                                                    environment: environment).signedIn }
        let signedOut = await read()
        XCTAssertEqual(signedOut, false)
        let file = profiles.accountHome(login).appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"providers":{"meta":{"mechanism":"oauth","storage":"file","access_token":"a","refresh_token":"r"}}}"#.utf8).write(to: file)
        let signedIn = await read()
        XCTAssertEqual(signedIn, true)
    }

    /// Devin's login is its credentials file: without one nobody is signed in and Devin is not asked; with one and no
    /// Devin installed, sign-in stays unknown.
    @MainActor func testDevinIsNotAskedWithoutItsCredentials() async throws {
        let profiles = HarnessProfileStore(root: root.appendingPathComponent("Workspace"))
        let login = try profiles.defaultProfile(.devin)
        let signedOut = await HarnessLoginReading.read(.devin, loginHome: profiles.loginHome(login), storageRoot: root,
                                                       program: "/nonexistent/devin", environment: [:])
        XCTAssertEqual(signedOut.signedIn, false)
        try FileManager.default.createDirectory(at: profiles.accountHome(login), withIntermediateDirectories: true)
        try Data("token = \"t\"\n".utf8).write(to: profiles.accountHome(login).appendingPathComponent("credentials.toml"))
        let unknown = await HarnessLoginReading.read(.devin, loginHome: profiles.loginHome(login), storageRoot: root, program: nil,
                                                     environment: [:])
        XCTAssertNil(unknown.signedIn)
    }
}
