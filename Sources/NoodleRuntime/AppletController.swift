// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Noodle Applet runs on a Mac.
#if os(macOS)
import AppKit
import AppletBridge
import Foundation
import NoodleCore
import Observation
import ProductIdentity

/// Noodle's side of Noodle Applet: opening noodlets for the person, and the requests the applet
/// tool sends for bots. Noodle Applet trusts this signed process to name the bot a request is for.
@MainActor @Observable public final class AppletController {
    @ObservationIgnored private var agents: [UUID] = []
    @ObservationIgnored private var installed = false
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private let provider = AppletProvider(
        missing: "Install \(AppletBuildIdentity.current.appName) to run noodlets. See \(ProductIdentity.current.name) Settings → Companion Apps.")
    @ObservationIgnored private let isInstalled: @Sendable () -> Bool
    @ObservationIgnored private let connection:
        (@Sendable (AppletRequest) async throws -> AppletResponse)?
    /// A host whose applets stay on this Mac grants its personal Hub only a live connection.
    @ObservationIgnored private let liveHub: (@Sendable (AppletRequest) async throws -> AppletResponse)?
    public var streamOnly: Bool { liveHub != nil }
    @ObservationIgnored private let surface: (@Sendable (AppletRequest) async throws -> SurfaceSocket)?
    /// The bots granted the applet tool: every one of them while Noodle Applet is installed.
    @ObservationIgnored public var onGrantsChange: (([UUID: Set<String>]) -> Void)?
    /// Hands on noodlets bots opened and then left running unused, so each bot is asked to close its own.
    @ObservationIgnored public var onIdle: (([AppletIdleNotice]) -> Void)?
    @ObservationIgnored private var questionsChanged: (([AppletPermissionQuestion]) -> Void)?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var openings = 0
    /// The questions open now, as last read.
    @ObservationIgnored public private(set) var permissionQuestions = [AppletPermissionQuestion]()
    @ObservationIgnored private var generation = 0

    public func observePermissionQuestions(_ changed: @escaping ([AppletPermissionQuestion]) -> Void) {
        questionsChanged = changed
        changed(permissionQuestions)
        watchQuestions()
    }

    /// Read the running companion only. A previous Applet has no such request.
    public func refreshPermissionQuestions() async {
        generation += 1
        let reading = generation
        let current = await answer(AppletRequest(.permissionQuestions))?.permissionQuestions ?? []
        guard reading == generation, current != permissionQuestions else { return }
        permissionQuestions = current
        questionsChanged?(current)
        if !current.isEmpty { watchQuestions() }
    }

    /// No polling over HubLink. Only check locally while a bot opens a noodlet or a sheet is up.
    private func watchQuestions() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            repeat {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                await self?.refreshPermissionQuestions()
            } while (self?.openings ?? 0) > 0 || self?.permissionQuestions.isEmpty == false
            self?.watching = nil
        }
    }

    /// `connection` and `surface` reach Noodle Applet on this Mac unless given; one given is there unless `isInstalled` says no.
    public init(
        connection: (@Sendable (AppletRequest) async throws -> AppletResponse)? = nil,
        surface: (@Sendable (AppletRequest) async throws -> SurfaceSocket)? = nil,
        liveHub: (@Sendable (AppletRequest) async throws -> AppletResponse)? = nil,
        isInstalled: (@Sendable () -> Bool)? = nil
    ) {
        self.liveHub = liveHub
        self.connection = connection
        self.surface = surface
        self.isInstalled = isInstalled ?? { connection != nil || AppletApplication.isInstalled(at: AppletApplication.locate()) }
    }
    public func start(agents: [AgentRecord]) { start(agents: agents, monitoring: true) }
    public func start(agents: [AgentRecord], monitoring: Bool) {
        self.agents = agents.map(\.id)
        refreshSkills(force: true)
        guard monitoring, !agents.isEmpty else {
            monitor?.cancel()
            monitor = nil
            return
        }
        if monitor == nil {
            monitor = Task { [weak self] in
                var round = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self?.refreshSkills()
                    round += 1
                    if round.isMultiple(of: 12) { await self?.checkIdle() }
                }
            }
        }
    }
    /// Installing or removing the companion grants or withdraws the tool without restarting
    /// harnesses or interrupting their current work.
    public func refreshSkills() { refreshSkills(force: false) }
    private func refreshSkills(force: Bool) {
        let now = isInstalled()
        guard force || now != installed else { return }
        installed = now
        onGrantsChange?(now ? Dictionary(uniqueKeysWithValues: agents.map { ($0, [AppletToolGrant.id]) }) : [:])
    }
    /// Never launches Noodle Applet: a noodlet only runs while it is open.
    public func checkIdle() async {
        await refreshPermissionQuestions()
        guard let idle = await answer(AppletRequest(.idle))?.idle, !idle.isEmpty else { return }
        onIdle?(idle)
    }
    /// What Noodle Applet says while it is open.
    private func answer(_ request: AppletRequest) async -> AppletResponse? {
        let response = if let connection { try? await connection(request) } else {
            try? await AppletConnection.call(request, socket: AppletConnection.socketURL(), team: AppletConnection.signingTeam())
        }
        return try? response?.checked()
    }
    /// The person's noodlets on this Mac, as Noodle Applet last listed them.
    public internal(set) var noodlets: [AppletItem] = []
    @ObservationIgnored private var hasListed = false
    public enum PlayOffer: String { case install, update }
    public private(set) var playOffer: PlayOffer?

    /// Check the running provider before sending a foreground open. Older Applets
    /// ignore unknown fields and would otherwise open an ordinary window.
    private func checkPlay() async throws {
        guard isInstalled() else {
            playOffer = .install
            throw AppletError("Install Noodle Applet to play games on this Mac.")
        }
        let reply = try await call(AppletRequest(.list)).checked()
        guard reply.features?.contains(AppletResponse.playFeature) == true else {
            playOffer = .update
            throw AppletError("Update Noodle Applet to play games on this Mac.")
        }
        playOffer = nil
    }
    /// The noodlets as they are now, or while Noodle Applet is closed as it last listed them; launched only to list
    /// them a first time.
    @discardableResult public func listedNoodlets() async throws -> [AppletItem] {
        guard isInstalled() else {
            playOffer = .install
            hasListed = false
            if !noodlets.isEmpty { noodlets = [] }
            return []
        }
        let request = AppletRequest(.list)
        let listed = hasListed && playOffer != .update ? await answer(request) : try await call(request).checked()
        guard let listed, let items = listed.items else { return noodlets }
        playOffer = listed.features?.contains(AppletResponse.playFeature) == true ? nil : .update
        hasListed = true
        if items != noodlets { noodlets = items }
        return items
    }
    /// A piece of the noodlet's preview video from `offset`; nil without one or while Noodle Applet is closed, which is
    /// never launched for a video.
    public func clip(of item: AppletItem, from offset: Int) async -> (data: Data, done: Bool)? {
        guard let id = item.clipID else { return nil }
        var request = AppletRequest(.artifact)
        request.artifactID = id
        request.offset = offset
        return await answer(request).flatMap { piece in piece.data.map { ($0, piece.done == true) } }
    }
    public func cardClip(of id: UUID, revision: String, offset: Int) async -> (Data, Int)? {
        var info = AppletRequest(.info)
        info.noodletID = id
        info.includePreview = true
        info.previewRevision = revision
        info.offset = offset
        guard let piece = await answer(info), piece.previewRevision == revision, piece.mediaType == "video/mp4",
              let data = piece.data, let total = piece.byteCount else { return nil }
        return (data, total)
    }

    public func openLibrary() async throws {
        guard
            let url = AppletApplication.locate()
        else { throw AppletError("Build or install \(AppletBuildIdentity.current.appName) first.") }
        _ = try await NSWorkspace.shared.openApplication(
            at: url, configuration: NSWorkspace.OpenConfiguration())
    }
    public func resolvePreview(_ url: URL) async throws -> NoodletPreviewAccess {
        let id = try NoodletLink.requireID(in: url)
        var request = AppletRequest(.info)
        request.noodletID = id
        request.includePreview = true
        let response = try await call(request).checked()
        return try NoodletPreviewAccess(response: response, expectedID: id)
    }
    /// Whether a noodlet has a preview, which only a bot's `present` sets. Says yes when
    /// Noodle Applet cannot answer, so bots are not sent after a preview that may exist.
    public func hasPreview(_ url: URL) async -> Bool {
        guard let request = try? AppletRequest.preview(of: url), let response = try? await call(request).checked() else { return true }
        return response.preview != nil
    }
    @discardableResult
    public func openNoodlet(_ url: URL, annotation: AppletAnnotation? = nil,
                            closingTestSession: Bool = false, play: (id: UUID, display: UInt32)? = nil) async throws -> AppletResponse {
        let id = try NoodletLink.requireID(in: url)
        var request = AppletRequest(.open)
        request.noodletID = id
        request.mode = "foreground"
        request.annotation = annotation
        if let play {
            request.id = play.id
            request.playDisplay = play.display
        }
        if closingTestSession { request.closeTestSession = true }
        try Task.checkCancellation()
        guard let play else { return try await call(request).checked() }
        try await checkPlay()
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            let response = try await call(request)
            // Cancellation can overtake the initial request on a second connection.
            if Task.isCancelled {
                await cancelPlay(play.id)
                throw CancellationError()
            }
            return try response.checked()
        } onCancel: {
            Task { @MainActor in await self.cancelPlay(play.id) }
        }
    }

    private func cancelPlay(_ id: UUID) async {
        var request = AppletRequest(.close)
        request.cancelPlay = id
        _ = await answer(request)
    }

    /// Stop withdraws permission questions without launching Applet or closing any running pages.
    public func cancelPermissions(for agent: UUID) {
        var request = AppletRequest(.close)
        request.cancelPermissionsFor = agent
        Task { _ = await answer(request) }
    }

    /// A request of the app itself, trusted by Applet as a local caller. Never on a bot's behalf.
    public func companion(_ request: AppletRequest) async throws -> AppletResponse {
        if let liveHub { return try await liveHub(request).checked() }
        if request.changesAfter != nil {
            guard let response = await answer(request) else { throw AppletError("Applet is unavailable.") }
            return response
        }
        if request.operation == .permissionQuestions {
            guard let response = await answer(request), response.permissionQuestions != nil else {
                await refreshPermissionQuestions()
                throw AppletError("This permission question is no longer open.")
            }
            await refreshPermissionQuestions()
            return response
        }
        return try await call(request).checked()
    }
    /// A bot's request from the applet tool, which names the bot as its owner. Errors come back
    /// in the response, with whatever session they concern.
    public func tool(_ request: AppletRequest) async throws -> AppletResponse {
        try request.checkedForBot()
        guard request.operation == .open || request.operation == .restart else { return try await call(request) }
        openings += 1
        watchQuestions()
        defer { openings -= 1 }
        return try await call(request)
    }
    /// A live view of a noodlet session for a person, never for a bot: video down the socket,
    /// what the person does up it.
    public func companionSurface(_ request: AppletRequest) async throws -> SurfaceSocket {
        if streamOnly {
            guard let surface else { throw AppletError("The live view is unavailable.") }
            return try await surface(request)
        }
        do {
            if let surface { return try await surface(request) }
            return try await AppletConnection.openSurface(request, socket: AppletConnection.socketURL(), team: AppletConnection.signingTeam())
        } catch {
            // A Noodle Applet from before live views cannot say why; name the app to update.
            if let listed = try? await call(AppletRequest(.list)), !(listed.features ?? []).contains(SurfaceSocket.feature) {
                throw AppletError("Update \(AppletBuildIdentity.current.appName) to watch it live.")
            }
            throw error
        }
    }
    private func call(_ request: AppletRequest) async throws -> AppletResponse {
        if let connection { return try await connection(request) }
        return try await provider.call(request)
    }
    deinit { monitor?.cancel(); watching?.cancel() }
}
#endif
