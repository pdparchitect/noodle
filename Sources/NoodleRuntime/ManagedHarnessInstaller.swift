import Foundation
import NoodleCore
import ProductIdentity

/// The sandboxed app downloads and unpacks. It cannot make the result runnable:
/// the Agent Host checks the vendor's signature and moves it into place.
@MainActor public final class ManagedHarnessInstaller: HarnessInstalling {
    private let store: ManagedHarnessStore
    private let log = ProductLog(.runtime, .lifecycle)
    private let downloader: HarnessDownloader
    private let connect: () throws -> ExtendedAgentConnection
    public convenience init(store: ManagedHarnessStore) {
        self.init(store: store, downloader: HarnessDownloader(), connect: { try ExtendedAgentConnection() })
    }
    init(store: ManagedHarnessStore, downloader: HarnessDownloader, connect: @escaping () throws -> ExtendedAgentConnection) {
        self.store = store
        self.downloader = downloader
        self.connect = connect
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
            let published = try await HarnessPublishOperation(connection: connect()).run(staged)
            let found = store.executable(provider)?.path ?? "nothing"
            log.notice("install \(provider.rawValue, privacy: .public): published \(published); discovery sees \(found)")
        } catch {
            log.error("install \(provider.rawValue, privacy: .public): publish failed: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: store.staging(staged.staging))
            throw error
        }
    }

    public func remove(_ provider: HarnessProvider) throws { try store.remove(provider) }
    public func versions(_ provider: HarnessProvider) -> [String] { store.versions(provider).map(\.text) }
    public func remove(_ provider: HarnessProvider, version: String) throws { try store.remove(provider, version: version) }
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
