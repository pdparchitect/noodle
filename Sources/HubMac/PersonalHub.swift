// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import ComputerBridge
import Foundation
import HubCore
import HubLink
import NoodleBrowserTools
import NoodleComputerTools
import NoodleCore
import NoodleToolConnections
import NoodleRuntime
import NoodleVoicePeer

/// Noodle serving its own owner's devices, as a Noodle Hub serves the people it lends to: a phone
/// or another Mac joined to it sees the bots already on this Mac and talks to them. Nobody else
/// can be added, and the bots keep running in Noodle; this only tells devices what changes and
/// takes what they send.
@MainActor public final class PersonalHub {
    /// Beside a Noodle Hub's, and its development build's, so all can serve from one Mac. A
    /// development Noodle names its own in its Info.plist.
    public static let port = LinkEndpoint.defaultPort + 2

    public let access: HubAccess
    public let bots: HubBots
    public let link: HubLinkService
    private let repository: WorkspaceRepository
    private let connections: HubConnections
    private let computers: HubComputers
    private let browsers: HubBrowsers

    /// The only user: this Mac's owner, on every device they join.
    public var owner: HubUser { access.users[0] }

    /// Noodle's image models and grants, which devices change for the owner's bots.
    public var imageGeneration: ImageGenerationController? {
        get { bots.imageGeneration }
        set { bots.imageGeneration = newValue }
    }

    /// Runs after a device changed tools, computers or browsers, or signed a tool in, so Noodle reads them again.
    public var onToolsEdited: (() -> Void)?

    /// `service` is the app's own, which keeps its tools' sign-ins; `computer` and `browser` reach
    /// Noodle Computer and Browser on this Mac, and tests pass their own. Without `devicesManageTools`,
    /// devices leave tools, computers and browsers to the app. `sharing` is what they see until the owner chooses.
    public init(name: String, directory: URL, repository: WorkspaceRepository, runtime: AgentRuntimeCoordinator,
                applets: AppletController, profiles: HarnessProfilesController, service: ToolConnectionService,
                devicesManageTools: Bool = true, sharing: HubSharing = HubSharing(), shares: PrivateShares? = nil,
                computer: ComputerToolProvider.Transport? = nil, browser: BrowserToolProvider.Transport? = nil,
                port: UInt16 = PersonalHub.port, router: (any RouterPortMapper)? = nil,
                localEndpoints: @escaping (UInt16) -> [LinkEndpoint] = LinkEndpoint.local(port:)) {
        self.repository = repository
        access = HubAccess(url: directory.appendingPathComponent("access.json"), personal: true, sharing: sharing)
        // Devices change the tools, computers and browsers in Noodle's own files, beside its bots, as
        // a Noodle Hub keeps them beside its own. Noodle's broker serves them to bots; this one serves nothing.
        let tools = ToolProviderRegistry(), assignments = ToolAssignmentStore()
        connections = HubConnections(root: repository.rootURL, access: access, service: service, tools: tools, assignments: assignments)
        // The owner's devices reach Noodle Computer and Noodle Browser only while the organisation allows them.
        let computer = computer ?? ComputerToolProvider.liveTransport(), browser = browser ?? BrowserToolProvider.liveTransport()
        computers = HubComputers(root: repository.rootURL, access: access, tools: tools, assignments: assignments,
                                 call: { request in
                                     guard Organisation.allows(.computers) else { throw ComputerBridgeError("Your organisation doesn't allow Noodle Computer.") }
                                     return try await computer(request)
                                 },
                                 surface: { request in
                                     guard Organisation.allows(.computers) else { throw ComputerBridgeError("Your organisation doesn't allow Noodle Computer.") }
                                     return try await ComputerConnection.openSurface(request, socket: ComputerConnection.socketURL(), team: ComputerConnection.signingTeam())
                                 })
        browsers = HubBrowsers(root: repository.rootURL, access: access, tools: tools, assignments: assignments,
                               call: { request in
                                   guard Organisation.allows(.browsers) else { throw BrowserError("Your organisation doesn't allow Noodle Browser.") }
                                   return try await browser(request)
                               },
                               surface: { request in
                                   guard Organisation.allows(.browsers) else { throw BrowserError("Your organisation doesn't allow Noodle Browser.") }
                                   return try await BrowserConnection.openSurface(request, socket: BrowserConnection.socketURL(), team: BrowserConnection.signingTeam())
                               })
        bots = HubBots(repository: repository, runtime: runtime, access: access, connections: connections, computers: computers,
                       browsers: browsers, applets: applets, uploads: directory.appendingPathComponent("Uploads", isDirectory: true),
                       readMarks: directory.appendingPathComponent("read.json"), pins: nil, notifications: nil, shares: shares)
        // On a Mac a Hub takes calls and makes small pictures of conversation files.
        bots.makeCallPeer = { VoiceCallPeer() }
        bots.makeCallAudio = { peer, send in try HubCallAudio(peer: peer, send: send).receive }
        bots.makePreview = { await AttachmentPictures.make(of: $0, mediaType: $1, pixels: $2) }
        link = HubLinkService(hubName: name, directory: directory.appendingPathComponent("Link", isDirectory: true),
                              access: access, profiles: profiles, bots: bots, connections: connections, computers: computers,
                              browsers: browsers, port: port, router: router, localEndpoints: localEndpoints,
                              pushes: CloudKitPushes.ifEntitled(), callPushes: NoodlePushTransport())
        link.devicesManageTools = devicesManageTools
        // After what the Hub's bots and link already do on these, Noodle reads its files again.
        let edited: () -> Void = { [weak self] in self?.onToolsEdited?() }
        let connectionsChanged = connections.onAssignmentsChange, computersChanged = computers.onAssignmentsChange,
            browsersChanged = browsers.onAssignmentsChange, signInEnded = connections.onSignInEnded
        connections.onAssignmentsChange = { connectionsChanged?(); edited() }
        computers.onAssignmentsChange = { computersChanged?(); edited() }
        browsers.onAssignmentsChange = { browsersChanged?(); edited() }
        connections.onSignInEnded = { signInEnded?($0); edited() }
    }

    /// Runs when the owner read a conversation further on one of their devices, so the Mac shows it read too.
    public var onRead: ((_ conversationID: UUID, _ upTo: Date) -> Void)? {
        get { bots.onRead }
        set { bots.onRead = newValue }
    }

    /// The owner read a conversation on the Mac, up to its latest message; their devices show it read.
    public func markRead(conversation id: UUID) {
        guard let latest = try? repository.loadMessages(conversationID: id).last else { return }
        // Not a conversation devices see, such as one with several bots: nothing to tell them.
        try? bots.markRead(LinkReadMark(conversationID: id, messageID: latest.id), for: owner)
    }

    /// Runs when the owner pinned or unpinned on one of their devices, so the Mac reads its pins again.
    public var onPinsEdited: (() -> Void)? {
        get { bots.onPinsEdited }
        set { bots.onPinsEdited = newValue }
    }

    /// The owner changed pins on the Mac; their devices show the same.
    public func pinsChanged() {
        bots.pinsChanged(for: owner)
    }

    /// Runs when the owner muted or unmuted a group on one of their devices, so the Mac reads its muted groups again.
    public var onNotificationsEdited: (() -> Void)? {
        get { bots.onNotificationsEdited }
        set { bots.onNotificationsEdited = newValue }
    }

    /// The owner muted or unmuted a group on the Mac; their devices show the same, and the Hub notifies them so.
    public func notificationsChanged() {
        bots.notificationsChanged(for: owner)
    }

    /// Shares every bot and group with the owner's devices, or only those chosen.
    public func setSharing(_ sharing: HubSharing) { bots.setSharing(sharing) }

    public func start() async {
        bots.watch()
        await link.start()
    }

    public func stop() {
        link.stop()
        bots.stopWatching()
    }
}
