// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import BrowserBridge
import BrowserExternal
import BrowserService
import Darwin
import WebKit

extension SurfaceStreamer: @retroactive BrowserLiveViewing {}
extension ExternalGate: @retroactive BrowserLending {
    public func lend(to caller: UUID, from browsers: [BrowserProfile]) async throws -> UUID {
        try await borrow(for: caller, from: browsers.map { ExternalItem(id: $0.id, name: $0.name, symbol: $0.symbol) })
    }
}

/// This Mac's own part around the dispatcher: its sockets and who may call on them, WebKit's pages and their data,
/// and what the person does in the app's windows. What a request does is the dispatcher's, the same on every host.
@MainActor public final class BrowserRuntime: NSObject, ObservableObject, WKDownloadDelegate, BrowserEngine {
    public let library: BrowserLibrary
    public let dispatcher: BrowserDispatcher
    @Published public var failure: String?
    public var tabs: [UUID: BrowserTab] { dispatcher.tabs.compactMapValues { $0 as? BrowserTab } }
    /// The icons of the open tabs' pages, kept for pages that stopped; a tab sends
    /// `objectWillChange` when its icon changes.
    public var favicons: [UUID: NSImage] { stoppedIcons.merging(tabs.compactMapValues(\.favicon)) { $1 } }
    private var stoppedIcons: [UUID: NSImage] = [:]
    /// Only the memory-cache type is passed here: cookies, site storage and the current document stay intact.
    public var removeWebsiteData: (WKWebsiteDataStore, Set<String>, @escaping @MainActor @Sendable () -> Void) -> Void = { store, types, completion in
        store.removeData(ofTypes: types, modifiedSince: .distantPast, completionHandler: completion)
    }
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var trimmedCaches: Set<UUID> = []
    private var trimmingCaches: Set<UUID> = []
    public func startMemoryPressureMonitoring() {
        guard memoryPressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        memoryPressure = source
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let events = self.memoryPressure?.data else { return }
                self.handleMemoryPressure(events)
            }
        }
        source.activate()
    }
    /// Trim once per pressure episode so a busy Mac does not repeatedly throw away freshly fetched resources.
    /// WebKit may reload a previous document when going Back after this; the document currently in use stays alive.
    public func handleMemoryPressure(_ events: DispatchSource.MemoryPressureEvent) {
        if events.contains(.normal) { trimmedCaches.removeAll() }
        guard !events.intersection([.warning, .critical]).isEmpty else { return }
        // Reuse the stores of live pages. Opening a store for an unloaded profile could start another network process.
        for tab in Array(tabs.values) where !trimmingCaches.contains(tab.browserID) && !trimmedCaches.contains(tab.browserID) {
            let id = tab.browserID
            trimmingCaches.insert(id); trimmedCaches.insert(id)
            removeWebsiteData(tab.web.configuration.websiteDataStore, [WKWebsiteDataTypeMemoryCache]) { [weak self] in
                self?.trimmingCaches.remove(id)
            }
        }
    }
    public var willRemoveBrowser: ((UUID) -> Void)? {
        get { dispatcher.willRemoveBrowser }
        set { dispatcher.willRemoveBrowser = newValue }
    }
    private var server: BrowserConnectionServer?
    private let transferRoot: URL?
    /// What apps outside Noodle may use, when the person allows them.
    public let external: ExternalGate?
    private var externalServer: ExternalConnectionServer?
    public init(library: BrowserLibrary, transferRoot: URL? = nil, external: ExternalGate? = nil) {
        self.library = library; self.transferRoot = transferRoot; self.external = external
        dispatcher = BrowserDispatcher(library: library, hub: BrowserBuildIdentity.current.hubID,
                                       transferRoot: { try transferRoot ?? BrowserConnection.socketURL().deletingLastPathComponent() })
        super.init()
        dispatcher.engine = self
        dispatcher.lending = external
        dispatcher.tabsWillChange = { [weak self] in self?.objectWillChange.send() }
        dispatcher.failed = { [weak self] in self?.failure = $0 }
        dispatcher.liveView = { [unowned self] id in
            let view = BrowserLiveView(browserID: id, runtime: self)
            return SurfaceStreamer(fullSize: true, capture: { try await view.picture() }, canPaste: { true }, apply: { try await view.apply($0) })
        }
    }
    public func startServer(socket: URL? = nil) {
        do {
            server = try BrowserConnectionServer(socket: socket ?? BrowserConnection.socketURL(), team: BrowserConnection.signingTeam(),
                                                 handler: { [weak self] request, caller in
                guard let self else { return .init(error: "Browser stopped.") }
                do { return try await self.perform(request, caller: caller) }
                catch { return .init(error: error.localizedDescription) }
            }, surface: { [weak self] request, caller, socket in
                guard let self else { return .init(error: "Browser stopped.") }
                do { return try await self.perform(request, caller: caller, surface: socket) }
                catch { return .init(error: error.localizedDescription) }
            })
        } catch { failure = error.localizedDescription }
    }
    /// Listens for apps outside Noodle while Settings allows them.
    public func startExternalServer() {
        guard let external else { return }
        external.enabledChanged = { [weak self] _ in self?.updateExternalServer() }
        if library.failure == nil { external.prune(keeping: Set(library.profiles.map(\.id))) }
        updateExternalServer()
    }
    private func updateExternalServer() {
        guard external?.enabled == true else { externalServer = nil; return }
        guard externalServer == nil else { return }
        do {
            let build = BrowserBuildIdentity.current, team = try BrowserConnection.signingTeam()
            externalServer = try ExternalConnectionServer(socket: BrowserExternal.socketURL(), verify: { fd in
                // Only this app's own command-line tool, which names the app that runs it.
                try ExternalConnection.requireSigned(fd, identifier: build.cliID, team: team)
            }, handler: { [weak self] data in
                await self?.answerExternal(data) ?? ExternalConnection.failure("Browser stopped.")
            })
        } catch { failure = error.localizedDescription }
    }
    private func answerExternal(_ data: Data) async -> Data {
        var response: BrowserResponse
        do {
            let envelope: ExternalEnvelope<BrowserRequest>
            do { envelope = try JSONDecoder().decode(ExternalEnvelope<BrowserRequest>.self, from: data) }
            catch { throw BrowserError("This needs a newer \(BrowserBuildIdentity.current.appName). Update it.") }
            response = try await performExternal(envelope.request, launcher: envelope.launcher)
        } catch { response = BrowserResponse(error: error.localizedDescription) }
        return (try? JSONEncoder().encode(response)) ?? ExternalConnection.failure("Could not answer.")
    }
    func performExternal(_ request: BrowserRequest, launcher: ExternalLauncher) async throws -> BrowserResponse {
        try await dispatcher.performExternal(request, from: launcher.name, stagingRoot: { try transferRoot ?? BrowserExternal.root() },
                                             // Asked only where there is a gate.
                                             admit: { try await external!.admit(launcher).id })
    }
    /// `caller` is the signed app asking, when it came over the connection.
    /// `stagingRoot` is where file transfers wait, when not beside the companion socket.
    public func perform(_ request: BrowserRequest, caller: String? = nil, surface: SurfaceSocket? = nil, stagingRoot: URL? = nil) async throws -> BrowserResponse {
        try await dispatcher.perform(request, caller: caller, surface: surface, stagingRoot: stagingRoot)
    }

    // MARK: What the app's windows do

    @discardableResult public func makeTab(browserID: UUID) throws -> BrowserTab { try webKit(dispatcher.makeTab(browserID: browserID)) }
    public func tab(browserID: UUID, tabID: UUID) throws -> BrowserTab { try webKit(dispatcher.tab(browserID: browserID, tabID: tabID)) }
    private func webKit(_ tab: any BrowserEngineTab) throws -> BrowserTab {
        guard let tab = tab as? BrowserTab else { throw BrowserError("Browser stopped.") }
        return tab
    }
    public func openBrowser(_ id: UUID) throws { try dispatcher.openBrowser(id) }
    public func selectTab(browserID: UUID, tabID: UUID) throws { try dispatcher.selectTab(browserID: browserID, tabID: tabID) }
    public func closeTab(browserID: UUID, tabID: UUID) throws { try dispatcher.closeTab(browserID: browserID, tabID: tabID) }
    public func isWatched(_ browser: UUID) -> Bool { dispatcher.isWatched(browser) }
    public func setMuted(_ value: Bool, browserID: UUID) async throws { try dispatcher.setMuted(value, browserID: browserID) }
    public func setPaused(_ value: Bool, browserID: UUID) throws { try dispatcher.setPaused(value, browserID: browserID) }
    public func removeBrowser(_ id: UUID) async throws { try await dispatcher.removeBrowser(id) }
    public func downloadURL(browserID: UUID, record: BrowserDownloadInfo) throws -> URL { try dispatcher.downloadURL(browserID: browserID, record: record) }
    public func removeDownload(browserID: UUID, downloadID: UUID) throws { try dispatcher.removeDownload(browserID: browserID, downloadID: downloadID) }
    public func exportUserFile(_ sourceURL: URL, to destinationURL: URL) async throws {
        let access = destinationURL.startAccessingSecurityScopedResource()
        defer { if access { destinationURL.stopAccessingSecurityScopedResource() } }
        try await Task.detached {
            let source = try BrowserTransferFiles.openSource(sourceURL); defer { Darwin.close(source) }
            // NSSavePanel has already obtained human consent to replace this file.
            let destination = Darwin.open(destinationURL.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard destination >= 0 else { throw BrowserError("Cannot save to the selected file.") }
            defer { Darwin.close(destination) }
            var original = stat(); _ = fstat(source, &original)
            var info = stat()
            guard fstat(destination, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  !(original.st_dev == info.st_dev && original.st_ino == info.st_ino) else {
                throw BrowserError("Choose a writable regular file.")
            }
            let timestamp = String(Int(Date().timeIntervalSince1970), radix: 16)
            let quarantine = Array("0001;\(timestamp);Noodle Browser;".utf8)
            let result = quarantine.withUnsafeBytes {
                fsetxattr(destination, "com.apple.quarantine", $0.baseAddress, $0.count, 0, XATTR_CREATE)
            }
            if result != 0, errno != EEXIST { throw BrowserError("Could not mark the file as a download.") }
            guard ftruncate(destination, 0) == 0 else { throw BrowserError("Choose a writable regular file.") }
            _ = try BrowserTransferFiles.copy(source: source, destination: destination)
        }.value
    }
    func stageUserFile(_ source: URL, browserID: UUID) async throws -> URL {
        let access = source.startAccessingSecurityScopedResource(); defer { if access { source.stopAccessingSecurityScopedResource() } }
        return try await dispatcher.stageUpload(source, browserID: browserID, filename: source.lastPathComponent).url
    }
    /// How many days a tab may go unused before it closes, from Settings > General. None never closes them.
    static func tabExpiry(_ defaults: UserDefaults) -> TimeInterval? {
        let days = defaults.object(forKey: "BrowserTabExpiryDays") as? Int ?? 7
        return days > 0 ? TimeInterval(days) * 86_400 : nil
    }
    public func startTabExpiry(defaults: UserDefaults = .standard) {
        dispatcher.startUpkeep(tabExpiry: { Self.tabExpiry(defaults) })
    }
    public func shutdown() {
        server = nil
        externalServer = nil
        memoryPressure?.cancel(); memoryPressure = nil
        trimmedCaches.removeAll()
        dispatcher.shutdown()
    }

    // MARK: WebKit as the dispatcher's engine

    public func makeTab(browserID: UUID, info: BrowserTabInfo) throws -> any BrowserEngineTab {
        BrowserTab(browserID: browserID, info: info, runtime: self)
    }
    public func pageWillStop(_ tab: any BrowserEngineTab) {
        if let icon = (tab as? BrowserTab)?.favicon { stoppedIcons[tab.id] = icon }
    }
    public func tabClosed(_ tabID: UUID) { stoppedIcons.removeValue(forKey: tabID) }
    public func removeWebsiteData(of browserID: UUID) async throws {
        // Let the native library unmount its selected tab before WebKit removes
        // the profile's data store. SwiftUI can retain it through this update.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        try await Self.removeWebsiteDataStore(browserID)
    }
    static func removeWebsiteDataStore(_ id: UUID) async throws {
        // Initialize WebKit's main run loop before deleting a store in a fresh
        // process. Some system WebKit versions crash if removal is the first API
        // used. The bootstrap view has no window and no persistent website data.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let bootstrap = WKWebView(frame: .zero, configuration: configuration)
        defer { withExtendedLifetime(bootstrap) {} }
        // WebKit releases the page and its network-process store asynchronously.
        // Retry only its explicit in-use condition; disk errors are not retried.
        // https://webkit.org/blog/14423/building-profiles-with-new-webkit-api/
        for attempt in 0..<20 {
            do { try await WKWebsiteDataStore.remove(forIdentifier: id); return }
            catch {
                guard attempt < 19, error.localizedDescription.localizedCaseInsensitiveContains("data store is in use") else { throw error }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    func receive(_ download: WKDownload, browserID: UUID) {
        dispatcher.track(ObjectIdentifier(download), browserID: browserID, cancel: { _ = await download.cancel() })
        download.delegate = self
    }
    public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        dispatcher.downloadDestination(for: ObjectIdentifier(download), suggestedFilename: suggestedFilename)
    }
    public func downloadDidFinish(_ download: WKDownload) { dispatcher.downloadFinished(ObjectIdentifier(download), error: nil) }
    public func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        dispatcher.downloadFinished(ObjectIdentifier(download), error: error)
    }
}
