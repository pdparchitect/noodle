// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CryptoKit
import XCTest
@testable import NoodleCore
@testable import NoodleRuntime

private final class PublishingHost: AgentHostServiceFixture {
    let store: ManagedHarnessStore
    let rejection: String?

    init(store: ManagedHarnessStore, rejection: String? = nil) {
        self.store = store
        self.rejection = rejection
    }

    @objc func publishHarness(harnessIdentifier: String, version: String, stagingID: String,
                              withReply reply: @escaping (String?, String?) -> Void) {
        do {
            XCTAssertEqual(harnessIdentifier, HarnessProvider.claudeCode.rawValue)
            XCTAssertEqual(version, "1.2.3")
            let staged = store.staging(try XCTUnwrap(UUID(uuidString: stagingID)))
            XCTAssertEqual(try Data(contentsOf: staged.appendingPathComponent("claude")), Data("fixture".utf8))
            if let rejection { reply(nil, rejection); return }
            // Stand in for the signed host after it accepts the staged release.
            let destination = store.folder(.claudeCode).appendingPathComponent(version)
            try FileManager.default.createDirectory(at: store.folder(.claudeCode), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: staged, to: destination)
            reply(destination.appendingPathComponent("claude").path, nil)
        } catch { reply(nil, error.localizedDescription) }
    }
}

@MainActor final class ManagedHarnessInstallerTests: XCTestCase {
    private func temporaryStore() -> ManagedHarnessStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return ManagedHarnessStore(root: root)
    }

    private var downloader: HarnessDownloader {
        HarnessDownloader(fetchData: { url, _ in
            if url.lastPathComponent == "latest" { return Data("1.2.3".utf8) }
            let digest = SHA256.hash(data: Data("fixture".utf8)).map { String(format: "%02x", $0) }.joined()
            return Data(#"{"platforms":{"darwin-arm64":{"checksum":"\#(digest)","size":7}}}"#.utf8)
        }, fetchFile: { _, url, _, _, progress in
            try Data("fixture".utf8).write(to: url)
            progress(7, 7)
        })
    }

    func testInstallPublishesStagedVersionOnceAndSelectionAndRemovalUseIt() async throws {
        let store = temporaryStore()
        let host = PublishingHost(store: store)
        var publications = 0
        let installer = ManagedHarnessInstaller(store: store, downloader: downloader) {
            publications += 1
            return host.connect(in: self)
        }
        var phases: [HarnessDownloadProgress.Phase] = []
        try await installer.install(.claudeCode) { phases.append($0.phase) }
        XCTAssertTrue(phases.contains(.installing))
        XCTAssertEqual(installer.versions(.claudeCode), ["1.2.3"])
        XCTAssertTrue(installer.manages(.init(provider: .claudeCode, executablePath: try XCTUnwrap(store.executable(.claudeCode)).path)))
        try installer.setPreferred(true, for: .claudeCode)
        XCTAssertTrue(installer.isPreferred(.claudeCode))
        try await installer.install(.claudeCode) { _ in XCTFail("Installed version should be reused") }
        XCTAssertEqual(publications, 1)
        try await installer.remove(.claudeCode, version: "1.2.3")
        XCTAssertEqual(installer.versions(.claudeCode), [])
        try await installer.remove(.claudeCode)
        XCTAssertFalse(installer.isPreferred(.claudeCode))
    }

    func testSecondDownloadPreservesAPackageAwaitingPublication() async throws {
        let store = temporaryStore()
        let firstResult = try await downloader.stage(.claudeCode, into: store)
        let first = try XCTUnwrap(firstResult)
        let secondResult = try await downloader.stage(.claudeCode, into: store)
        let second = try XCTUnwrap(secondResult)
        XCTAssertNotEqual(first.staging, second.staging)
        store.removeAbandonedStaging()
        for package in [first, second] {
            XCTAssertEqual(try Data(contentsOf: store.staging(package.staging).appendingPathComponent("claude")), Data("fixture".utf8))
        }
    }

    func testCleanupReclaimsAbandonedPackagesWhenTheLastDownloadReleasesThem() async throws {
        let store = temporaryStore()
        var staged = try await downloader.stage(.claudeCode, into: store)
        let folder = store.staging(try XCTUnwrap(staged?.staging))
        store.removeAbandonedStaging()
        withExtendedLifetime(staged) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        }
        staged = nil
        store.removeAbandonedStaging()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testHostRejectionRemovesStagingAndPreservesInstalledVersion() async throws {
        let store = temporaryStore()
        let previous = store.folder(.claudeCode).appendingPathComponent("1.0.0")
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        let executable = previous.appendingPathComponent("claude")
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let host = PublishingHost(store: store, rejection: "Host rejected the package")
        let installer = ManagedHarnessInstaller(store: store, downloader: downloader) { host.connect(in: self) }
        do {
            try await installer.install(.claudeCode) { _ in }
            XCTFail("Rejected release was accepted")
        } catch { XCTAssertEqual(error.localizedDescription, host.rejection) }
        XCTAssertEqual(installer.versions(.claudeCode), ["1.0.0"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.staging(UUID()).deletingLastPathComponent().path), [])
    }

    func testCancellationBeforeDownloadAvoidsFetchingRelease() async {
        let store = temporaryStore()
        let downloader = HarnessDownloader(fetchData: { _, _ in
            XCTFail("Cancelled installation contacted the vendor")
            throw HarnessSetupError("Unexpected download")
        }, fetchFile: { _, _, _, _, _ in XCTFail("Unexpected file download") })
        let installer = ManagedHarnessInstaller(store: store, downloader: downloader) { throw HarnessSetupError("Unexpected publish") }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await installer.install(.claudeCode) { _ in }
        }
        do { try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError, error.localizedDescription) }
    }

    func testCancellationAfterStagingDiscardsDownloadWithoutPublishing() async throws {
        let store = temporaryStore()
        let installer = ManagedHarnessInstaller(store: store, downloader: downloader) {
            XCTFail("Cancelled installation requested publication")
            throw HarnessSetupError("Unexpected publish")
        }
        let task = Task {
            try await installer.install(.claudeCode) {
                if $0.phase == .installing { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError, error.localizedDescription) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.staging(UUID()).deletingLastPathComponent().path), [])
    }
}
