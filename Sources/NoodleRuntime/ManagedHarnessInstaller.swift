// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import ProductIdentity

/// The sandboxed app downloads and unpacks. It cannot make the result runnable:
/// the Agent Host checks the vendor's signature and moves it into place. Where the
/// app has no separate host, as on Windows, it checks and publishes the download itself.
@MainActor public final class ManagedHarnessInstaller: HarnessInstalling {
    /// Checks a staged download's signature and moves it into place, answering the executable's path.
    typealias Publish = @MainActor (StagedHarness) async throws -> String
    private let store: ManagedHarnessStore
    private let log = ProductLog(.runtime, .lifecycle)
    private let downloader: HarnessDownloader
    private let publish: Publish
    public convenience init(store: ManagedHarnessStore) {
        #if os(macOS)
        self.init(store: store, downloader: HarnessDownloader(), connect: { try ExtendedAgentConnection() })
        #else
        self.init(store: store, downloader: HarnessDownloader(), publish: Self.publishHere(store))
        #endif
    }
    convenience init(store: ManagedHarnessStore, downloader: HarnessDownloader, connect: @escaping () throws -> ExtendedAgentConnection) {
        self.init(store: store, downloader: downloader) { try await HarnessPublishOperation(connection: connect()).run($0) }
    }
    init(store: ManagedHarnessStore, downloader: HarnessDownloader, publish: @escaping Publish) {
        self.store = store
        self.downloader = downloader
        self.publish = publish
    }

    /// The Agent Host's step, in this process and off the main thread: a signature check reads the whole executable.
    static func publishHere(_ store: ManagedHarnessStore) -> Publish {
        { staged in
            try await Task.detached {
                try store.publish(staged.provider, version: staged.version, staging: staged.staging).path
            }.value
        }
    }

    public func manages(_ installation: HarnessInstallation) -> Bool { store.manages(installation) }

    public func install(_ provider: HarnessProvider, progress: @escaping @MainActor (HarnessDownloadProgress) -> Void) async throws {
        let store = store, log = log, downloader = downloader
        log.notice("install \(provider.rawValue, privacy: .public): staging into \(store.directory.path)")
        let staged: StagedHarness?
        do {
            staged = try await downloader.stage(provider, into: store) { update in Task { @MainActor in progress(update) } }
        } catch {
            log.error("install \(provider.rawValue, privacy: .public): staging failed: \(error.localizedDescription)")
            throw error
        }
        guard let staged else {
            log.notice("install \(provider.rawValue, privacy: .public): current release already installed")
            return
        }
        defer { withExtendedLifetime(staged) {} }
        progress(.init(phase: .installing, completedBytes: 0, totalBytes: 0))
        do {
            try Task.checkCancellation()
            let published = try await publish(staged)
            let found = store.executable(provider)?.path ?? "nothing"
            log.notice("install \(provider.rawValue, privacy: .public): published \(published); discovery sees \(found)")
        } catch {
            log.error("install \(provider.rawValue, privacy: .public): publish failed: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: store.staging(staged.staging))
            throw error
        }
    }

    public func remove(_ provider: HarnessProvider) async throws {
        #if os(Windows)
        try await store.removeWhenFree(provider)
        #else
        try store.remove(provider)
        #endif
    }
    public func versions(_ provider: HarnessProvider) -> [String] { store.versions(provider).map(\.text) }
    public func remove(_ provider: HarnessProvider, version: String) async throws {
        #if os(Windows)
        try await store.removeWhenFree(provider, version: version)
        #else
        try store.remove(provider, version: version)
        #endif
    }
    public func isPreferred(_ provider: HarnessProvider) -> Bool { store.isPreferred(provider) }
    public func setPreferred(_ preferred: Bool, for provider: HarnessProvider) throws { try store.setPreferred(preferred, for: provider) }
}

@MainActor private final class HarnessPublishOperation {
    private let connection: ExtendedAgentConnection
    private var continuation: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?
    init(connection: ExtendedAgentConnection) { self.connection = connection }

    /// The published executable's path, as the Agent Host reports it.
    func run(_ staged: StagedHarness) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            connection.onFailure = { [weak self] error in
                Task { @MainActor in self?.finish(.failure(HarnessSetupError(error))) }
            }
            connection.publishHarness(staged) { [weak self] path, error in
                Task { @MainActor in
                    self?.finish(path.map { .success($0) } ?? .failure(HarnessSetupError(error ?? "The harness could not be installed.")))
                }
            }
            // Signature checks read every page of a large executable.
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled else { return }
                self?.finish(.failure(HarnessSetupError("Installing the harness timed out.")))
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        connection.invalidate()
        continuation.resume(with: result)
    }
}
