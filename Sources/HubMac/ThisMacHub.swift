// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CryptoKit
import Foundation
import HubCore
import HubLink
import NoodleCore
import NoodleToolConnections
import NoodleRuntime
import Observation

/// This Mac serving its owner's devices, while they have it switched on in Settings > Hub: a
/// phone or another Mac joined to it talks to the bots here as it would a Noodle Hub's. The Mac
/// stays awake meanwhile, since a sleeping Mac answers nobody. Every app that keeps bots on the
/// Mac serves its own this way.
@MainActor @Observable public final class ThisMacHub {
    public private(set) var hub: PersonalHub?
    public var isOn: Bool { hub != nil }
    /// Its key, once it has served its owner's devices, who name this Mac's bots and groups by it; so do spaces.
    public var key: String? = ThisMacHub.savedKey()
    /// The image models and grants, which the owner's devices change for its bots.
    @ObservationIgnored public var imageGeneration: ImageGenerationController?
    /// Runs after a device made, changed or deleted a bot, or bots were given faces, so the app reloads its bots.
    @ObservationIgnored public var onBotsEdited: (() -> Void)?
    /// For an app that draws its bots its own way and so gives them no faces: gives them some for the owner's devices to
    /// show, as `HubBots.chooseFaces`, also in place of the symbols the app gave them itself. Set before switching it on.
    @ObservationIgnored public var chooseFaces: (@Sendable (_ names: [String], _ worn: Set<Data>) async -> [Data?])?
    @ObservationIgnored public var symbolsNobodyChose: Set<String> = []
    /// Runs after a device changed tools, computers or browsers, so the app reads them again.
    @ObservationIgnored public var onToolsEdited: (() -> Void)?
    /// Runs when the owner read a conversation further on one of their devices.
    @ObservationIgnored public var onRead: ((_ conversationID: UUID, _ upTo: Date) -> Void)?
    /// Runs when a device changed a conversation's background.
    @ObservationIgnored public var onBackgroundChanged: ((_ conversationID: UUID) -> Void)?
    /// What the owner pinned on this Mac or, while it serves them, on one of their devices, in order: conversations, and
    /// anything else the app keeps, by its ID.
    public private(set) var pins: [UUID] = []
    /// Runs when the owner muted or unmuted a group on one of their devices.
    @ObservationIgnored public var onNotificationsEdited: (() -> Void)?
    /// A bot here's sharing on the Hubs this Mac joined, and sharing it on one, for the owner's phone.
    @ObservationIgnored public var hubSharing: ((UUID) async throws -> [LinkHubSharing])?
    @ObservationIgnored public var shareOnHub: ((UUID, String, [UUID]) async throws -> [LinkHubSharing])?
    /// Runs when a call from a bot here stopped ringing on the owner's devices: answered or declined on
    /// one, or not answered in time.
    @ObservationIgnored public var onCallStopped: ((_ id: UUID) -> Void)?
    /// Carries out the owner's decision, made on one of their devices, on a call a bot here holds.
    @ObservationIgnored public var decideApproval: ((_ approval: UUID, _ agent: UUID, _ approve: Bool) async throws -> AgentApproval)?
    /// Approving a tool's calls by a bot here for a while, from the owner's devices. Nil for an app that holds no calls.
    @ObservationIgnored public var approvalGranting: AgentApprovalGranting?
    /// What the owner shares with the bots here privately, the app's own, so their devices share there too.
    @ObservationIgnored public var shares: PrivateShares?

    @ObservationIgnored private let repository: WorkspaceRepository
    @ObservationIgnored private let runtime: AgentRuntimeCoordinator
    @ObservationIgnored private let applets: AppletController
    @ObservationIgnored private let profiles: HarnessProfilesController
    @ObservationIgnored private let service: ToolConnectionService
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let name: String
    @ObservationIgnored private let devicesManageTools: Bool
    @ObservationIgnored private let sharing: HubSharing
    /// Conversations devices never see, such as Pion's Investigations.
    @ObservationIgnored public var isKeptOff: (UUID) -> Bool = { _ in false }
    private static let enabledKey = "ThisMacHubEnabled"

    /// Where it keeps its key and devices, and where devices reach it.
    public struct Placement {
        public var directory: URL
        /// The port this build listens on, from its Info.plist; nil for Noodle's usual one.
        public var port: UInt16?
        /// As a Noodle Hub does: the router forwards the port, for devices away from home.
        public var router: (any RouterPortMapper)?
        public var localEndpoints: (UInt16) -> [LinkEndpoint]

        public init(directory: URL = ThisMacHub.directory,
                    port: UInt16? = (Bundle.main.object(forInfoDictionaryKey: "NoodlePersonalHubPort") as? String).flatMap(UInt16.init),
                    router: (any RouterPortMapper)? = SystemRouterPortMapper(),
                    localEndpoints: @escaping (UInt16) -> [LinkEndpoint] = LinkEndpoint.local(port:)) {
            self.directory = directory
            self.port = port
            self.router = router
            self.localEndpoints = localEndpoints
        }
    }
    /// The Mac's own, unless a test gives another before switching it on.
    @ObservationIgnored public var placement = Placement()

    /// `name` is what devices call it, the Mac's own name unless given. Without `devicesManageTools`, the
    /// app's tools, computers and browsers are managed only in the app. `sharing` is what devices see until the
    /// owner chooses otherwise.
    public init(name: String? = nil, repository: WorkspaceRepository, runtime: AgentRuntimeCoordinator, applets: AppletController,
                profiles: HarnessProfilesController, service: ToolConnectionService, devicesManageTools: Bool = true,
                sharing: HubSharing = HubSharing(), defaults: UserDefaults = .standard) {
        self.name = name ?? Host.current().localizedName ?? "My Mac"
        self.repository = repository
        self.runtime = runtime
        self.applets = applets
        self.profiles = profiles
        self.service = service
        self.devicesManageTools = devicesManageTools
        self.sharing = sharing
        self.defaults = defaults
    }

    /// Copies of bots kept on joined Hubs, which are those Hubs', not this Mac's.
    public func isHidden(_ bot: UUID) -> Bool { runtime.remoteAgentIDs.contains(bot) }

    /// Reads the pins again, telling the owner's devices of any that changed.
    public func reloadPins() throws {
        show(try repository.loadPinnedConversationIDs())
    }

    /// Pins last, or unpins.
    public func setPinned(_ pinned: Bool, _ id: UUID) throws {
        guard pinned != pins.contains(id) else { return }
        try save(pins.filter { $0 != id } + (pinned ? [id] : []))
    }

    /// Puts the pins shown in this order; any the app does not show keep their places.
    public func arrangePins(_ shown: [UUID]) throws {
        try save(PinOrder.arranged(pins, as: shown))
    }

    private func save(_ pins: [UUID]) throws {
        guard pins != self.pins else { return }
        try repository.savePinnedConversationIDs(pins)
        show(pins)
    }

    private func show(_ pins: [UUID]) {
        guard pins != self.pins else { return }
        self.pins = pins
        hub?.pinsChanged()
    }

    /// Shares every bot and group with the owner's devices, or only those chosen; kept while it is off.
    public func setSharing(_ sharing: HubSharing) { hub?.setSharing(sharing) }

    /// At launch: on again if it was on.
    public func restore() async {
        if defaults.bool(forKey: Self.enabledKey) { await setOn(true) }
    }

    /// The person's choice; never on while the organisation forbids it.
    public func setOn(_ on: Bool) async {
        guard !on || Organisation.allows(.hubHosting) else { return }
        defaults.set(on, forKey: Self.enabledKey)
        await serve(on)
    }

    /// Stops while the organisation forbids it and comes back after if the person had it on, keeping their choice.
    public func applyOrganisationPolicy() async {
        await serve(Organisation.allows(.hubHosting) && defaults.bool(forKey: Self.enabledKey))
    }

    private func serve(_ on: Bool) async {
        if on, hub == nil {
            let hub = PersonalHub(name: name, directory: placement.directory, repository: repository,
                                  runtime: runtime, applets: applets, profiles: profiles, service: service,
                                  devicesManageTools: devicesManageTools, sharing: sharing, shares: shares, port: placement.port ?? PersonalHub.port,
                                  router: placement.router, localEndpoints: placement.localEndpoints)
            // Copies of bots kept on joined Hubs are those Hubs', not this Mac's.
            hub.bots.isHidden = { [weak self] in self?.isHidden($0) ?? true }
            hub.bots.isKeptOff = { [weak self] in self?.isKeptOff($0) ?? true }
            hub.bots.onBotsEdited = { [weak self] in self?.onBotsEdited?() }
            hub.bots.chooseFaces = chooseFaces
            hub.bots.symbolsNobodyChose = symbolsNobodyChose
            hub.imageGeneration = imageGeneration
            hub.onRead = { [weak self] in self?.onRead?($0, $1) }
            hub.bots.onBackgroundChanged = { [weak self] in self?.onBackgroundChanged?($0) }
            hub.onToolsEdited = { [weak self] in self?.onToolsEdited?() }
            hub.onPinsEdited = { [weak self] in try? self?.reloadPins() }
            hub.onNotificationsEdited = { [weak self] in self?.onNotificationsEdited?() }
            hub.link.hubSharing = { [weak self] in try await self?.hubSharing?($0) ?? [] }
            hub.link.shareOnHub = { [weak self] in
                guard let share = self?.shareOnHub else { throw LinkError("This Mac doesn't share on other Hubs.") }
                return try await share($0, $1, $2)
            }
            hub.bots.onCallStopped = { [weak self] in self?.onCallStopped?($0) }
            hub.bots.decideElsewhere = { [weak self] id, agent, approve in
                guard let decide = self?.decideApproval else { throw LinkError("Decide it on the Mac.") }
                return try await decide(id, agent, approve)
            }
            hub.bots.approvalGranting = approvalGranting
            self.hub = hub
            key = try? hub.link.key.x963.base64EncodedString()
            await hub.start()
            // A call already ringing here rings on the owner's devices too.
            hub.bots.ringPendingCalls()
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                                                          reason: "Your devices can reach this Mac")
        } else if !on, let hub {
            hub.stop()
            self.hub = nil
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
        }
    }

    /// Rings a call a bot here placed on the owner's devices too, while it serves them. Whichever rings
    /// it, here or there, the bot's pending call ends once, so its conversation gets one card at most.
    public func ringCall(of agentID: UUID, now: Date = Date()) { hub?.bots.ringCall(of: agentID, now: now) }

    /// Stops a call ringing on the owner's devices once this Mac answered, declined or missed it.
    public func stopRinging(_ id: UUID) { hub?.bots.stopRinging(id) }

    nonisolated public static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("This Mac Hub", isDirectory: true)
    }

    /// The key it was served with before, without making one.
    private static func savedKey() -> String? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("Link/hub.key")),
              let key = try? P256.Signing.PrivateKey(rawRepresentation: data) else { return nil }
        return LinkPublicKey(key.publicKey).x963.base64EncodedString()
    }
}
