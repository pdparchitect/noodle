// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import ComputerBridge
import Foundation
import HubWire
import NoodleCore
import NoodleRuntime
import Observation
import ProductIdentity

/// Where paired devices reach the Hub. Every request is answered for the user whose device
/// key it arrived with, from that user's plan.
@MainActor @Observable public final class HubLinkService {
    public enum State: Equatable, Sendable {
        case stopped, starting
        case listening(port: UInt16)
        case failed(String)
    }

    public enum RouterState: Equatable, Sendable {
        case off, opening
        case open(RouterMapping)
        case failed(String)
    }

    public private(set) var state = State.stopped
    /// An address the owner knows reaches this Mac, such as a domain or a forwarded port.
    public var manualAddress: String {
        didSet { saveSettings(); publishAddresses() }
    }
    /// Hubs without a Push transport never advertise lookup or contact the service.
    public var addressLookup: Bool {
        didSet {
            guard addressLookup != oldValue else { return }
            routerLeases.forEach { $0.useAddressLookup(addressLookup && addressTransport != nil) }
            saveSettings()
            publishAddresses()
        }
    }
    @ObservationIgnored private let addressTransport: (any CallPushTransport)?
    @ObservationIgnored private var renewal: Task<Void, Never>?
    @ObservationIgnored private var published: [LinkAddressPublisher: [LinkEndpoint]] = [:]
    @ObservationIgnored private var lastIssued: Int64 = 0
    @ObservationIgnored private var publishing: [LinkAddressPublisher: (target: [LinkEndpoint], task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var nextRouterCheck = ContinuousClock.now

    /// Whether the Hub asks the router to forward its port, for devices away from home.
    public var opensRouterPort: Bool {
        didSet {
            guard opensRouterPort != oldValue else { return }
            saveSettings()
            guard networkPolicy == nil else { return }
            if opensRouterPort { Task { await openRouterPort() } } else { closeRouterPort() }
        }
    }
    /// The largest file, in bytes, a device may send to a conversation here.
    public var uploadLimit: Int {
        didSet { saveSettings() }
    }
    public static let defaultUploadLimit = 100_000_000
    /// The limits Settings offers, with the current one when it is none of them.
    public var uploadLimitChoices: [Int] {
        let choices = [25, 50, 100, 250, 500, 1_000, 2_000].map { $0 * 1_000_000 }
        return choices.contains(uploadLimit) ? choices : (choices + [uploadLimit]).sorted()
    }
    public private(set) var router = RouterState.off
    /// Bumped whenever an interface comes or goes or a Tailscale name turns up, so views reading the endpoints draw them again.
    private var networkChanges = 0
    public var key: LinkPublicKey { get throws { try identity.get().publicKey } }
    /// What devices call this Hub: the owner's own name for it, or else the Mac's.
    public var hubName: String { customName.isEmpty ? macName : customName }
    /// The Mac's name, which the Hub goes by until the owner names it.
    public let macName: String
    /// The owner's name for this Hub; empty goes back to the Mac's. Devices take it up when they next check in.
    public var customName: String {
        didSet {
            let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != customName { customName = trimmed } else { saveSettings() }
            bots?.placeName = hubName
        }
    }

    /// Whether the owner's devices list and change a personal Mac's tools, computers and browsers, or leave them to the app.
    @ObservationIgnored public var devicesManageTools = true
    /// On the owner's own Mac: the Noodle Hubs it joined that one of its bots can be shared on. Noodle keeps that sharing.
    @ObservationIgnored public var hubSharing: ((UUID) async throws -> [LinkHubSharing])?
    /// On the owner's own Mac: shares one of its bots with exactly these people on one of those Hubs.
    @ObservationIgnored public var shareOnHub: ((UUID, String, [UUID]) async throws -> [LinkHubSharing])?
    @ObservationIgnored private let identity: Result<LinkIdentity, LinkError>
    @ObservationIgnored private let directory: URL
    @ObservationIgnored let access: HubAccess
    @ObservationIgnored private let profiles: HarnessProfilesController
    @ObservationIgnored let bots: HubBots?
    @ObservationIgnored let connections: HubConnections?
    @ObservationIgnored let computers: (any HubComputing)?
    @ObservationIgnored let browsers: (any HubBrowsing)?
    @ObservationIgnored private let noodlets: HubNoodlets?
    /// Open event streams, by the key of the device holding each.
    @ObservationIgnored private var streams: [ObjectIdentifier: any LinkServerStream] = [:]
    @ObservationIgnored private let port: UInt16
    /// The port the Hub moved to when its usual one was taken. Devices paired then may know only that one, so it stays open
    /// beside the usual one after the way back, until each of them has been here since `returned`.
    @ObservationIgnored private var alternatePort: UInt16?
    @ObservationIgnored private var returned: Date?
    /// The usual port, while another program has it and the Hub listens elsewhere.
    public private(set) var takenPort: UInt16?
    @ObservationIgnored private let localEndpoints: (UInt16) -> [LinkEndpoint]
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let listen: LinkListen
    @ObservationIgnored private var server: (any LinkListening)?
    @ObservationIgnored private var listenerGeneration = 0
    @ObservationIgnored private let network: (any HubNetworkWatching)?
    /// The interfaces and routers the network last had, to tell a new network from the same one again.
    @ObservationIgnored private var networkPath: String?
    @ObservationIgnored private let routerMapper: (any RouterPortMapper)?
    @ObservationIgnored private let routerChecks: RouterChecks
    @ObservationIgnored private var routerLeases: [RouterPortLease] = []
    @ObservationIgnored private let networkPolicy: LinkNetwork?
    @ObservationIgnored private let interfaces: @Sendable () -> [LinkInterfaceAddress]
    @ObservationIgnored private let makeRouter: @Sendable (LinkNetwork.Resolved) -> any RouterPortMapper
    /// Unused invitations by their key. Kept in memory: an invitation outlives no relaunch.
    @ObservationIgnored private var invitations: [LinkPublicKey: (user: UUID, expires: Date, issuer: String)] = [:]
    @ObservationIgnored private let gate = LinkGate()
    /// Tells devices that are away about unread replies.
    @ObservationIgnored private let pushes: (any HubPushPublisher)?
    /// How long a conversation stays quiet before its devices are told, so a burst of replies is one push.
    @ObservationIgnored private let pushDelay: Duration
    /// Rings devices that gave a grant through Noodle Push, beside ringing in-app; nil where it is not offered.
    @ObservationIgnored private let callPusher: CallPusher?
    @ObservationIgnored private let widgetPusher: CallPusher?
    /// Alerts devices that gave a grant through Noodle Push, where the Hub has no iCloud to tell them through.
    @ObservationIgnored private let alertPusher: CallPusher?
    /// Whether the Hub's admin lets it alert devices through Noodle Push, which then sees when something waits for someone.
    /// Off until they turn it on, and off again it forgets what the devices granted.
    public private(set) var alertsThroughPush = false
    public var canAlertThroughPush: Bool { alertPusher != nil }
    private var alerts: Bool { alertPusher != nil && alertsThroughPush }
    /// When each person was last alerted that a login needs them.
    @ObservationIgnored private var signInAlerted: [UUID: Date] = [:]
    @ObservationIgnored private var widgetUpdates: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var widgetDue: [UUID: Date] = [:]
    @ObservationIgnored private var lastWidgetPush: [UUID: Date] = [:]
    /// Each conversation's unread replies, as last pushed or as first seen.
    @ObservationIgnored private var pushedUnread: [UUID: Int] = [:]
    @ObservationIgnored private var pendingPushes: [UUID: Task<Void, Never>] = [:]
    /// Each user's calls held for them, as last pushed. Those already waiting when the Hub starts were pushed before.
    @ObservationIgnored private var pushedApprovals: [UUID: Set<UUID>] = [:]
    /// What people have open live: whose each view is and how they reached it, to close when they lose it or the Hub or
    /// their plan stops offering it, and to sign in only to what is watched.
    @ObservationIgnored private var views: [(user: UUID, source: LinkSource, offer: HubOffer, stream: any LinkServerStream, permitted: @MainActor () -> Bool)] = []
    private static let noNoodlets = "This Noodle Hub doesn’t run noodlets for you. Run it on your device instead."

    private struct Settings: Codable {
        var manualAddress: String
        var opensRouterPort: Bool?
        var addressLookup: Bool?
        var alerts: Bool?
        var uploadLimit: Int?
        var name: String?
        var alternatePort: UInt16?
        var returned: Date?
    }

    public init(hubName: String, directory: URL, access: HubAccess, profiles: HarnessProfilesController,
                bots: HubBots? = nil, connections: HubConnections? = nil, computers: (any HubComputing)? = nil,
                browsers: (any HubBrowsing)? = nil,
                port: UInt16 = LinkEndpoint.defaultPort, listen: @escaping LinkListen, network: (any HubNetworkWatching)?,
                router: (any RouterPortMapper)? = nil, routerChecks: RouterChecks = .standard,
                networkPolicy: LinkNetwork? = nil,
                interfaces: @escaping @Sendable () -> [LinkInterfaceAddress] = LinkInterfaceAddress.system,
                makeRouter: @escaping @Sendable (LinkNetwork.Resolved) -> any RouterPortMapper = { SystemRouterPortMapper(localAddress: $0.host) },
                localEndpoints: @escaping (UInt16) -> [LinkEndpoint] = LinkEndpoint.local(port:),
                now: @escaping () -> Date = Date.init, pushes: (any HubPushPublisher)? = nil, pushDelay: Duration = .seconds(2),
                callPushes: (any CallPushTransport)? = nil, callPushLog: ((String) -> Void)? = nil,
                alertPushes: (any CallPushTransport)? = nil, allowAddressLookup: Bool = true, allowWidgetPush: Bool = true) {
        macName = hubName
        self.directory = directory
        self.access = access
        self.profiles = profiles
        self.bots = bots
        self.connections = connections
        self.computers = computers
        self.browsers = browsers
        noodlets = bots.flatMap { bots in
            bots.applets.map {
                HubNoodlets(applets: $0, access: access, directory: directory,
                            shared: bots.currentSharedNoodlets(with:), sharedBots: bots.sharedBots, now: now)
            }
        }
        self.port = port
        self.listen = listen
        self.network = network
        routerMapper = router
        self.routerChecks = routerChecks
        self.networkPolicy = networkPolicy
        self.interfaces = interfaces
        self.makeRouter = makeRouter
        self.localEndpoints = localEndpoints
        self.now = now
        self.pushes = pushes
        self.pushDelay = pushDelay
        if pushes == nil { Self.pushLog.notice("Unread reply notifications through iCloud are unavailable") }
        let identityFile = directory.appendingPathComponent("hub.key")
        identity = Result { try LinkIdentity.loadOrCreate(at: identityFile) }.mapError {
            LinkError("Could not load the Hub identity at \(identityFile.path) and its authentication key. \($0.localizedDescription)")
        }
        let pusher: CallPusher?
        if let signer = try? identity.get().privateKey, let callPushes {
            pusher = CallPusher(key: signer, transport: callPushes, now: now, log: callPushLog)
        } else {
            pusher = nil
        }
        callPusher = bots?.voiceCallsEnabled == true ? pusher : nil
        widgetPusher = allowWidgetPush ? pusher : nil
        if pushes == nil, bots != nil, let alertPushes, let signer = try? identity.get().privateKey {
            alertPusher = CallPusher(key: signer, transport: alertPushes, now: now, log: callPushLog)
        } else {
            alertPusher = nil
        }
        let settings = try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: directory.appendingPathComponent("link.json")))
        addressTransport = allowAddressLookup ? callPushes : nil
        addressLookup = allowAddressLookup && callPushes != nil && (settings?.addressLookup ?? true)
        alertsThroughPush = alertPusher != nil && settings?.alerts == true
        manualAddress = settings?.manualAddress ?? ""
        opensRouterPort = settings?.opensRouterPort ?? true
        uploadLimit = settings?.uploadLimit ?? Self.defaultUploadLimit
        customName = settings?.name ?? ""
        alternatePort = settings?.alternatePort
        returned = settings?.returned
        bots?.placeName = hubName
        noodlets?.changed = { [weak self] user, event in self?.push(event, to: user) }
        bots?.onChange = { [weak self] user, event in
            self?.push(event, to: user)
            if case .botsChanged = event {
                self?.noodlets?.botsChanged()
                if self?.bots?.applets?.streamOnly == true { self?.closeRefused() }
            }
            self?.schedulePushes(for: event, of: user)
        }
        // An app that runs the bots itself tells its person in its own way.
        if alertPusher != nil { bots?.onSignInRequired = { [weak self] in self?.alertSignIn(for: $0) } }
        bots?.onNewRing = { [weak self] user, call in self?.ringThroughPush(call, of: user) }
        bots?.onClosed = { [weak self] conversation, user in self?.close(conversation, for: user) }
        bots?.onHostChange = { [weak self] device, event in self?.push(event, toDevice: device) }
        bots?.isHostConnected = { [weak self] device in
            guard let self, let device = self.access.devices.first(where: { $0.id == device }) else { return false }
            return self.isFollowing(device)
        }
        connections?.onChanged = { [weak self] user in self?.push(.connectionsChanged, to: user) }
        connections?.onSignInEnded = { [weak self] user in self?.push(.connectionsChanged, to: user) }
        // A computer the admin lent or took back, through noodlectl rather than a device, reaches its person's devices too.
        computers?.onChanged = { [weak self] user in self?.push(.computersChanged, to: user) }
        updateGate()
        watchDevices()
        usersSeen = UsersSeen(access)
        offersSeen = offersNow()
        watchUsers()
        NotificationCenter.default.addObserver(forName: LinkEndpoint.localNamesChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.networkChanged() }
        }
    }

    public func start() async {
        guard server == nil else { return }
        listenerGeneration += 1
        let ticket = listenerGeneration
        state = .starting
        for user in access.users { pushedApprovals[user.id] = bots?.pendingApprovalIDs(of: user.id) ?? [] }
        do {
            let identity = try identity.get()
            forgetAlternatePort()
            // The usual port first at each start, then the one it moved to before, then any. Addresses someone chose are never
            // replaced by others: taken, they are an error.
            var tries = [[port] + (alternatePort.map { [$0] } ?? []), [port], alternatePort.map { [$0] } ?? [], [0]].filter { !$0.isEmpty }
            if alternatePort == nil { tries.remove(at: 1) }
            while true {
                let ports = tries.removeFirst()
                let policy = networkPolicy ?? LinkNetwork(bindings: ports.map { .init(interface: "all", port: $0) })
                let bindings = try policy.resolve(interfaces: interfaces())
                let server = LinkListenerSet(identity: identity, bindings: bindings, listen: listen, admits: gate.admits) { [weak self] key, request in
                    await self?.reply(to: request, from: key) ?? .response(Data())
                }
                self.server = server
                do {
                    try await server.start()
                } catch LinkListenError.addressInUse where networkPolicy == nil && !tries.isEmpty {
                    guard listenerGeneration == ticket else { return }
                    continue
                }
                guard listenerGeneration == ticket else { server.stop(); return }
                let boundPort = server.port ?? ports[0]
                if networkPolicy == nil { noteListening(on: boundPort) }
                state = .listening(port: boundPort)
                watchNetwork()
                publishAddresses()
                break
            }
        } catch {
            guard listenerGeneration == ticket else { return }
            server?.stop()
            server = nil
            state = .failed(error.localizedDescription)
            return
        }
        await openRouterPort()
    }

    /// Keeps where the Hub moved to, or that it is back.
    private func noteListening(on bound: UInt16) {
        let before = (alternatePort, returned)
        if port == 0 || bound == port {
            takenPort = nil
            if alternatePort != nil { returned = returned ?? now() }
        } else {
            (takenPort, alternatePort, returned) = (port, bound, nil)
        }
        if before != (alternatePort, returned) { saveSettings() }
    }

    /// Back on its usual port, the Hub needs the other one no longer once every device has heard where it is.
    private func forgetAlternatePort() {
        guard let returned, access.devices.allSatisfy({ ($0.lastSeen ?? .distantPast) > returned }) else { return }
        (alternatePort, self.returned) = (nil, nil)
        saveSettings()
    }

    /// What to tell whoever keeps the Hub while it listens on another port than its usual one.
    public var portNotice: String? {
        guard let takenPort, case .listening(let current) = state else { return nil }
        let moved = "Another program had port \(takenPort) at the last start, so port \(current) is used for now. \(takenPort) is tried again at each start."
        guard !manualAddress.isEmpty else { return moved }
        return moved + " If you opened a port on your router yourself, it still leads to \(takenPort). Open \(current) there too, or end the other program and start again."
    }

    /// The same in a few words, for where the details are a step away.
    public var shortPortNotice: String? {
        guard let takenPort, case .listening(let current) = state else { return nil }
        return "Using port \(current), as \(takenPort) was taken."
    }

    public func stop() {
        listenerGeneration += 1
        closeRouterPort()
        for task in widgetUpdates.values { task.cancel() }
        widgetUpdates.removeAll()
        widgetDue.removeAll()
        streams.values.forEach { $0.close() }
        noodlets?.closeViewers(all: true)
        views.forEach { $0.stream.close() }
        views.removeAll()
        streams.removeAll()
        server?.stop()
        server = nil
        network?.stop()
        networkPath = nil
        takenPort = nil
        state = .stopped
        publishAddresses()
    }

    /// What invitations and paired devices are told to try, in order.
    public var endpoints: [LinkEndpoint] {
        _ = networkChanges
        if let networkPolicy {
            guard case .listening = state, let server = server as? LinkListenerSet else { return [] }
            var seen = Set<LinkEndpoint>()
            return (server.bindings.flatMap(\.endpoints) + routerLeases.compactMap {
                if case .open(let mapping) = $0.state { return mapping.endpoint }; return nil
            } + networkPolicy.addresses).filter { seen.insert($0).inserted }
        }
        var endpoints = localEndpoints(listeningPort)
        if case .open(let mapping) = router { endpoints.append(mapping.endpoint) }
        if let manualEndpoint, !endpoints.contains(manualEndpoint) { endpoints.append(manualEndpoint) }
        return endpoints
    }

    /// The manual address, with this Hub's port when it names none.
    public var manualEndpoint: LinkEndpoint? { LinkEndpoint(text: manualAddress, defaultPort: listeningPort) }

    private var listeningPort: UInt16 {
        if case .listening(let port) = state { port } else { returned == nil ? alternatePort ?? port : port }
    }

    /// Noodle checks in every minute while it runs, so a device quiet for longer is gone.
    public static let presenceWindow: TimeInterval = 90
    /// How often a bot's activity a device watches is looked at for what changed.
    static let activityInterval: Duration = .milliseconds(500)

    public func isConnected(_ device: HubDevice) -> Bool {
        if streams.values.contains(where: { $0.peer == device.key }) { return true }
        guard let lastSeen = device.lastSeen else { return false }
        return now().timeIntervalSince(lastSeen) <= Self.presenceWindow
    }

    public var connectedDevices: [HubDevice] { access.devices.filter(isConnected) }

    public var connectedUsers: [HubUser] {
        let ids = Set(connectedDevices.map(\.user))
        return access.users.filter { ids.contains($0.id) }
    }

    public func invite(_ user: HubUser) throws -> LinkInvitation {
        let key = try self.key
        // Only the invitation carries the private half; the Hub keeps the public one to let it in.
        let join = LinkIdentity()
        let expires = now().addingTimeInterval(LinkInvitation.lifetime)
        invitations[join.publicKey] = (user.id, expires, access.actor.who)
        access.note("Invited a device for \(user.name)", about: [user.id])
        updateGate()
        return LinkInvitation(hubName: hubName, hubKey: key, endpoints: endpoints, userName: user.name,
                              joinKey: join.privateKey.rawRepresentation, expires: expires)
    }

    func reply(to data: Data, from key: LinkPublicKey) async -> LinkReply {
        let request: LinkRequest
        switch LinkProtocol.decode(data) {
        case .success(let decoded): request = decoded
        case .failure(let error): return .response(LinkProtocol.encode(LinkResponse.failure(error.message)))
        }
        if let device = access.device(for: key), access.user(for: device)?.isSuspended == true {
            return .response(LinkProtocol.encode(LinkResponse.failure("Your access to this Hub is suspended.")))
        }
        // A widget identity is never a device, including on an already open connection.
        if access.devices.contains(where: { $0.widgetKey == key }) {
            guard case .widgetBots = request else {
                return .response(LinkProtocol.encode(LinkResponse.failure("A widget can only read bot summaries.")))
            }
        }
        if case .subscribe = request {
            guard let device = access.device(for: key) else {
                return .response(LinkProtocol.encode(LinkResponse.failure("This device is not paired with \(hubName).")))
            }
            access.markSeen(device, at: now())
            return .stream { [weak self] stream in
                Task { @MainActor in self?.register(stream) }
            }
        }
        if case .startCall(let start) = request {
            do {
                let user = try user(key)
                let bots = try hubBots()
                // Starting the bot and the call can outlast a request, so the channel opens first
                // and anything that then goes wrong comes down it as the call ending.
                return .stream { stream in
                    // The device may send audio before the call is ready; until then it goes nowhere.
                    let heard = CallFrames()
                    stream.onFrame { heard.receive($0) }
                    let connecting = Task { @MainActor in
                        do {
                            let call = try await bots.startCall(start, for: user, connected: { [weak self] in
                                !stream.isClosed && (try? self?.user(key).id) == user.id
                            }, send: { event in
                                stream.send(event.encoded)
                                if case .ended = event { stream.close() }
                            }, sendAudio: { stream.send($0) })
                            heard.connect(call.hear)
                            stream.onClose { Task { @MainActor in call.hangUp() } }
                        } catch {
                            stream.send(LinkCallEvent.ended(error.localizedDescription).encoded)
                            stream.close()
                        }
                    }
                    stream.onClose { connecting.cancel() }
                }
            } catch {
                return .response(LinkProtocol.encode(LinkResponse.failure(error.localizedDescription)))
            }
        }
        if case .watchActivity(let query) = request {
            do {
                let user = try user(key), bots = try hubBots()
                // Refused before the channel opens, as for a bot that is not theirs.
                let first = try bots.activity(of: query.botID, after: query.after, for: user)
                return .stream { stream in
                    Task { @MainActor in
                        // Sent even with nothing new, so the device knows the Hub took it on.
                        stream.send(first.frame)
                        var revision = first.revision
                        // The log changes in memory, many times a second while output streams; what changed goes as one.
                        while !stream.isClosed {
                            try? await Task.sleep(for: Self.activityInterval)
                            guard !stream.isClosed, let next = try? bots.activity(of: query.botID, after: revision, for: user) else { break }
                            if next.revision != revision { stream.send(next.frame) }
                            revision = next.revision
                        }
                        stream.close()
                    }
                }
            } catch {
                return .response(LinkProtocol.encode(LinkResponse.failure(error.localizedDescription)))
            }
        }
        let source: LinkSource? = switch request {
        case .openSurface(let conversation, let attachment): .card(conversationID: conversation, attachmentID: attachment)
        case .openOwn(let item): .own(item)
        case .openComputerTerminal(let open): .own(.computer(open.computerID))
        default: nil
        }
        if let source {
            do {
                let user = try user(key), source = card(for: source, of: user)
                var (offer, check, open) = try await live(source, for: user)
                if case .openComputerTerminal(let terminal) = request {
                    let computers = try hubComputers()
                    open = { (try await computers.terminal(terminal, for: user), nil) }
                }
                let permitted = check
                return .stream { stream in
                    Task { @MainActor in
                        self.views.removeAll { $0.stream.isClosed }
                        self.views.append((user.id, source, offer, stream, permitted))
                        stream.send(LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID())))
                        do {
                            let (view, controls) = try await open()
                            if let controls { stream.send(LinkProtocol.encode(LinkEvent.surfaceControls(controls: controls))) }
                            view.relay(to: stream)
                        } catch {
                            stream.send(LinkProtocol.encode(LinkEvent.surfaceFailed(reason: error.localizedDescription)))
                            stream.close()
                        }
                    }
                }
            } catch {
                return .response(LinkProtocol.encode(LinkResponse.failure(error.localizedDescription)))
            }
        }
        var response: LinkResponse
        do {
            response = try await handle(request, from: key, waitsWhilePacking: LinkProtocol.waitsWhilePacking(data))
            // Lists stay small however many pictures they show; the device fetches each once.
            if LinkProtocol.fetchesPictures(data) {
                switch response {
                case .bots(let bots): response = .bots(bots.map(\.withoutPicture))
                case .connections(let connections): response = .connections(connections.map(\.withoutPicture))
                case .computers(let computers): response = .computers(computers.map(\.withoutPicture))
                case .browsers(let browsers): response = .browsers(browsers.map(\.withoutPicture))
                default: break
                }
            }
        } catch {
            response = .failure(error.localizedDescription)
        }
        return .response(LinkProtocol.encode(response))
    }

    /// A noodlet in the user's Library that a bot shared with them opens through the card it posted, so it closes once the
    /// bot is no longer shared with them.
    private func card(for source: LinkSource, of user: HubUser) -> LinkSource {
        guard case .own(.noodlet(let id)) = source else { return source }
        return bots?.sharedNoodlets(with: user)[id]?.card ?? source
    }

    /// What `source` opens live, once it is known to be the user's. Starting a computer or a noodlet can outlast a request,
    /// so that is left to `open`, and what goes wrong there comes down the channel.
    private func live(_ source: LinkSource, for user: HubUser) async throws
        -> (offer: HubOffer, check: @MainActor () -> Bool, open: @MainActor () async throws -> (any HubLiveView, Gamepad?)) {
        if access.isPersonal { try readNoodlesTools() }
        let link: CompanionLink, bot: UUID?
        switch source {
        case .card(let conversation, let attachment):
            (link, bot) = try await hubBots().companionLink(attachment, in: conversation, for: user)
        case .own(.computer(let id)): (link, bot) = (.computer(id, terminal: nil, view: nil), nil)
        case .own(.browser(let id)): (link, bot) = (.browser(id, tab: nil), nil)
        case .own(.noodlet(let id)): (link, bot) = (.noodlet(id), try await hubNoodlets(for: user).maker(of: id, for: user))
        }
        // An app that keeps its computers and browsers to itself still shows those its bots share.
        if case .own = source, !link.isNoodlet, !devicesManageTools { throw LinkError("Manage tools, computers and browsers on the Mac.") }
        switch link {
        case .browser(let browser, let tab):
            // Every browser on the owner's own Mac is theirs.
            guard try access.isPersonal || hubBrowsers().keeps(browser, for: user) else {
                throw LinkError("That browser is not yours or no longer exists.")
            }
            let browsers = try hubBrowsers()
            return (.browsers, { true }, { (try await browsers.liveView(browser: browser, tab: tab, for: user), nil) })
        case .computer(let computer, let terminal, _):
            guard try access.isPersonal || hubComputers().keeps(computer, for: user) else {
                throw LinkError("That computer is not yours or no longer exists.")
            }
            let computers = try hubComputers()
            return (.computers, { true }, { (try await computers.liveView(computer: computer, terminal: terminal, bot: bot, for: user), nil) })
        case .noodlet(let noodlet):
            let noodlets = try hubNoodlets(for: user)
            guard access.streamsNoodlets(for: user) else { throw LinkError(Self.noNoodlets) }
            let ownsPage = noodlets.keeps(noodletOf: bot, for: user)
            let permitted: @MainActor () -> Bool = { [weak self, weak noodlets] in
                guard let self, let noodlets, let current = self.access.users.first(where: { $0.id == user.id }),
                      !current.isSuspended, self.access.streamsNoodlets(for: current),
                      ownsPage == noodlets.keeps(noodletOf: bot, for: current) else { return false }
                if case .card(let conversation, _) = source {
                    return self.bots?.canOpen(conversation, for: user.id) == true
                }
                return ownsPage
            }
            let viewer = try await noodlets.checkRunsHere(noodlet, of: bot, for: user)
            return (.noodlets, permitted, {
                let opened = try await noodlets.liveView(noodlet, of: bot, for: user, supportsViewer: viewer, mayOpen: permitted)
                self.push(.noodletsChanged, to: user.id)
                return opened
            })
        }
    }

    /// Redraws the endpoints whenever the network changes, and opens the router's port again on a new one.
    private func watchNetwork() {
        network?.start { [weak self] network in self?.networkChanged(to: network) }
    }

    /// `network` names the interface and routers in use, when they are known.
    func networkChanged(to network: String? = nil) {
        networkChanges += 1
        publishAddresses()
        guard let network, network != networkPath else { return }
        let isNew = networkPath != nil
        networkPath = network
        // A new router, or a new address from this one, does not forward the port the old one did.
        guard isNew else { return }
        routerLeases.forEach { $0.networkChanged() }
    }

    /// What admins see of the users, without the check-ins that change it every minute.
    private struct UsersSeen: Equatable {
        var users: [HubUser]
        var devices: [UUID]
        var plans: [LinkPlanChoice]

        @MainActor init(_ access: HubAccess) {
            users = access.users
            devices = access.devices.map(\.id)
            plans = access.plans.map { LinkPlanChoice(id: $0.id, name: $0.name) }
        }
    }
    @ObservationIgnored private var usersSeen: UsersSeen?

    /// Which of the things devices keep a list of each person has.
    private func offersNow() -> [UUID: Set<HubOffer>] {
        Dictionary(uniqueKeysWithValues: access.users.map { user in
            (user.id, Set(HubOffer.allCases.filter { access.offers($0, to: user) }))
        })
    }
    @ObservationIgnored private var offersSeen: [UUID: Set<HubOffer>] = [:]

    /// Has people's devices ask again for their computers or browsers once the Hub or their plan leaves them out or brings
    /// them back. A device that asked while they were left out has an empty list, and would save a bot without them.
    private func pushOffers() {
        let before = offersSeen
        offersSeen = offersNow()
        for (user, offers) in offersSeen {
            let changed = offers.symmetricDifference(before[user] ?? offers)
            if computers != nil, changed.contains(.computers) { push(.computersChanged, to: user) }
            if browsers != nil, changed.contains(.browsers) { push(.browsersChanged, to: user) }
            if noodlets != nil, changed.contains(.noodlets) {
                push(.noodletsChanged, to: user)
                push(.botsChanged, to: user)
                pushApprovals(of: user)
            }
        }
    }

    /// Tells admins' devices when the users change, however they change, including on the Hub, and people's own when what
    /// they are offered does.
    private func watchUsers() {
        noodlets?.accessChanged()
        withObservationTracking {
            _ = (access.botOwners, access.sharing)
            _ = (access.users, access.devices, access.plans, access.streamsNoodlets as Bool, access.offersComputers, access.offersBrowsers, access.offersNoodlets)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.closeRefused()
                self.pushOffers()
                let seen = UsersSeen(self.access)
                if seen != self.usersSeen {
                    self.updateGate()
                    self.usersSeen = seen
                    for admin in self.access.users where admin.isAdmin { self.push(.usersChanged, to: admin.id) }
                }
                self.watchUsers()
            }
        }
    }

    /// Ends what people have open here once the Hub or their plan stops offering it: a computer's screen or shell, a
    /// browser's tab, or a noodlet run on the Hub.
    private func closeRefused() {
        for view in views {
            closeIfRefused(view.stream, view.offer, for: view.user)
            if !view.stream.isClosed && !view.permitted() { view.stream.close() }
        }
        views.removeAll { $0.stream.isClosed }
    }

    private func closeIfRefused(_ stream: any LinkServerStream, _ offer: HubOffer, for id: UUID) {
        guard !stream.isClosed, let user = access.users.first(where: { $0.id == id }) else { return }
        let reason: String
        do {
            try access.checkOffers(offer, to: user)
            guard offer == .noodlets, !access.streamsNoodlets(for: user) else { return }
            reason = Self.noNoodlets
        } catch { reason = error.localizedDescription }
        stream.send(LinkProtocol.encode(LinkEvent.surfaceFailed(reason: reason)))
        stream.close()
    }

    private func watchDevices() {
        withObservationTracking { _ = access.devices } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateGate()
                self?.bots?.devicesChanged()
                self?.watchDevices()
            }
        }
    }

    /// Lets in paired devices and the keys of open invitations; drops whoever that no longer covers.
    private func updateGate() {
        invitations = invitations.filter { invitation in
            invitation.value.expires > now() && access.users.contains { $0.id == invitation.value.user && !$0.isSuspended }
        }
        let devices = access.devices.filter { access.user(for: $0)?.isSuspended == false }
        (try? identity.get())?.peerTrust.setTemporaryPeers(Set(invitations.keys))
        gate.update(keys: Set(devices.map(\.key) + devices.compactMap(\.widgetKey)), invitations: invitations.mapValues(\.expires))
        server?.disconnectRefused()
        publishAddresses()
    }

    private func register(_ stream: any LinkServerStream) {
        let id = ObjectIdentifier(stream)
        streams[id] = stream
        // The device waits for a first word, so it hears whatever is pushed from here on.
        stream.send(Data())
        // Calls that started ringing before it subscribed ring on it too.
        if let user = access.device(for: stream.peer)?.user {
            for call in bots?.ringingCalls(for: user) ?? [] { stream.send(LinkProtocol.encode(LinkEvent.callRinging(call))) }
        }
        // The bots a device hosts are online while it follows the Hub.
        bots?.hostsChanged()
        // Named as they are now, since a device can leave the Hub while it is connected.
        let device = access.device(for: stream.peer)
        let who = device.map { "\(access.user(for: $0)?.name ?? "Someone") on \($0.name)" } ?? "A device"
        HubLog.link.notice("\(who, privacy: .public) connected")
        let peer = stream.peer
        stream.onClose { [weak self] in
            Task { @MainActor in
                self?.streams[id] = nil
                #if os(macOS) || os(Linux)
                self?.noodlets?.shares.disconnected(peer)
                #endif
                // The shared subscription reports a device key, not where the device was.
                // Check on every drop so we also catch a lost outside route.
                self?.checkRouterSoon()
                self?.bots?.hostsChanged()
                HubLog.link.notice("\(who, privacy: .public) disconnected")
            }
        }
    }

    private func push(_ event: LinkEvent, toDevice key: LinkPublicKey) -> Bool {
        guard let stream = streams.values.first(where: { $0.peer == key && !$0.isClosed }) else { return false }
        stream.send(LinkProtocol.encode(event))
        return true
    }

    private func push(_ event: LinkEvent, toDevice id: UUID) {
        guard let key = access.devices.first(where: { $0.id == id })?.key else { return }
        let payload = LinkProtocol.encode(event)
        for stream in streams.values where stream.peer == key && !stream.isClosed { stream.send(payload) }
    }

    private func push(_ event: LinkEvent, to user: UUID) {
        scheduleWidgets(for: event, of: user)
        let keys = Set(access.devices.filter { $0.user == user }.map(\.key))
        let payload = LinkProtocol.encode(event)
        for stream in streams.values where keys.contains(stream.peer) { stream.send(payload) }
    }

    /// A request may arrive or be answered in botsChanged. Let that jump the queue.
    /// Other changes batch for two minutes. Further events never postpone a pending push.
    private func scheduleWidgets(for event: LinkEvent, of user: UUID) {
        guard let widgetPusher, let owner = access.users.first(where: { $0.id == user }), !owner.isSuspended,
              access.devices.contains(where: { $0.user == user && $0.widgetGrant != nil }) else { return }
        let delay: TimeInterval
        switch event {
        case .botsChanged: delay = 2
        case .conversationChanged(let id, _), .readChanged(let id, _), .pinChanged(let id, _):
            guard bots?.isGroup(id, of: user) != true else { return }
            delay = 120
        case .botPhase: delay = 120
        default: return
        }
        let date = now()
        let due = max(date.addingTimeInterval(delay), (lastWidgetPush[user] ?? .distantPast).addingTimeInterval(30))
        guard due < (widgetDue[user] ?? .distantFuture) else { return }
        widgetUpdates[user]?.cancel()
        widgetDue[user] = due
        widgetUpdates[user] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(due.timeIntervalSince(date))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.widgetDue[user] = nil
            self.widgetUpdates[user] = nil
            for phone in self.access.devices where phone.user == user {
                guard let current = self.access.device(for: phone.key), current.user == user,
                      self.access.user(for: current)?.isSuspended == false, !self.isFollowing(current),
                      let grant = current.widgetGrant, grant.expiresAt > Int64(self.now().timeIntervalSince1970) else { continue }
                self.lastWidgetPush[user] = self.now()
                let result = await widgetPusher.refreshWidgets(grant)
                if CallPusher.dropsGrant(result), let device = self.access.device(for: phone.key), device.widgetGrant == grant {
                    self.access.setWidgetAccess(device.widgetKey, grant: nil, for: device)
                }
            }
        }
    }

    /// Whether a device is following the Hub right now, and so shows replies itself.
    private func isFollowing(_ device: HubDevice) -> Bool {
        streams.values.contains { $0.peer == device.key && !$0.isClosed }
    }

    private func schedulePushes(for event: LinkEvent, of user: UUID) {
        guard pushes != nil || alerts else { return }
        let conversation: UUID, read: Bool
        switch event {
        case .botsChanged:
            return pushApprovals(of: user)
        case .conversationChanged(let id, _): (conversation, read) = (id, false)
        case .readChanged(let id, _): (conversation, read) = (id, true)
        case .notificationsChanged(let id, _):
            return notificationsChanged([id], of: user)
        case .groupNotificationsChanged:
            // Groups that keep the default follow it; those the Hub has not seen yet start from it anyway.
            return notificationsChanged(Array(pushedUnread.keys).filter { bots?.isGroup($0, of: user) == true }, of: user)
        default: return
        }
        // A copy of a group a device keeps is that device's to tell of; the person's other devices do not see it.
        if bots?.isKept(conversation) == true { return }
        // What waits unread as the Hub starts is not news, however soon a reply follows. In a conversation made since, the
        // first reply is, though not what came with it, as with an imported one.
        if pushedUnread[conversation] == nil, !read {
            let started = bots?.hasChecked == true
            let before = started ? Date().addingTimeInterval(-60) : .distantFuture
            pushedUnread[conversation] = (try? bots?.notifyingReplies(in: conversation, for: user, before: before).count) ?? 0
            guard started else { return }
        }
        pendingPushes[conversation]?.cancel()
        pendingPushes[conversation] = Task { [weak self, pushDelay] in
            try? await Task.sleep(for: pushDelay)
            guard !Task.isCancelled else { return }
            await self?.updatePushes(conversation, of: user, read: read)
        }
    }

    /// Tells the user's devices that are away of each call newly held for them, as a ping of its own named by the call,
    /// which the phone tells from replies by asking the Hub; and takes back, from every device, those decided since.
    private func pushApprovals(of user: UUID) {
        guard pushes != nil || alerts, let bots else { return }
        let pending = bots.pendingApprovalIDs(of: user), known = pushedApprovals[user] ?? []
        guard pending != known else { return }
        pushedApprovals[user] = pending
        // Calls that bots on the user's own devices hold are told only to devices that show them.
        let calls = Set(bots.hostedApprovals(of: user).compactMap(\.approval?.id))
        for id in pending.subtracting(known) {
            alertDevices(of: user, .held, about: id) { !calls.contains(id) || $0.showsHostedApprovals == true }
        }
        guard let pushes else { return }
        let devices = access.devices.filter { $0.user == user && $0.pushTopic != nil }
        let away = devices.filter { !isFollowing($0) }
        let hosted = Set(bots.hostedQuestions(of: user).filter { !$0.question.macOnly }.map(\.question.id))
        Task {
            for id in pending.subtracting(known) {
                for device in away where (!hosted.contains(id) || device.showsHostedQuestions == true)
                    && (!calls.contains(id) || device.showsHostedApprovals == true) {
                    do { try await pushes.publish(topic: device.pushTopic!, conversation: id, unread: 1) }
                    catch { Self.pushLog.error("Could not tell a device of a held call: \(error.localizedDescription)") }
                }
            }
            for id in known.subtracting(pending) {
                for device in devices {
                    do { try await pushes.withdraw(topic: device.pushTopic!, conversation: id) }
                    catch { Self.pushLog.error("Could not take back a held call: \(error.localizedDescription)") }
                }
            }
        }
    }

    /// Tells the user's devices that are away how many replies wait unread, once more have come,
    /// and takes it back once they are read. Only replies that notify count: those naming the user in a group
    /// set to Mentions only, and none in a muted group.
    private func updatePushes(_ conversation: UUID, of user: UUID, read: Bool) async {
        pendingPushes[conversation] = nil
        guard pushes != nil || alerts, let waiting = try? bots?.notifyingReplies(in: conversation, for: user) else { return }
        let known = pushedUnread[conversation], unread = waiting.count
        pushedUnread[conversation] = unread
        if let known, unread > known { alertDevices(of: user, .reply, about: conversation, message: waiting.last) }
        guard let pushes else { return }
        let devices = access.devices.filter { $0.user == user && $0.pushTopic != nil }
        if unread == 0, read || (known ?? 0) > 0 {
            for device in devices {
                do { try await pushes.withdraw(topic: device.pushTopic!, conversation: conversation) }
                catch { Self.pushLog.error("Could not take back a notification: \(error.localizedDescription, privacy: .public)") }
            }
        } else if let known, unread > known {
            let away = devices.filter { !isFollowing($0) }
            Self.pushLog.notice("\(unread, privacy: .public) unread: notifying \(away.count, privacy: .public) of \(devices.count, privacy: .public) devices that asked, the rest are connected")
            for device in away {
                do { try await pushes.publish(topic: device.pushTopic!, conversation: conversation, unread: unread) }
                catch { Self.pushLog.error("Could not notify a device: \(error.localizedDescription)") }
            }
        }
    }

    /// Alerts the user's devices that are away and gave a grant for it. What a phone still shows once it is read or decided
    /// elsewhere goes when the phone next connects, as an alert cannot be taken back.
    private func alertDevices(of user: UUID, _ kind: LinkAlert.Kind, about id: UUID, message: UUID? = nil,
                              if shows: (HubDevice) -> Bool = { _ in true }) {
        guard alerts, let alertPusher else { return }
        let alert = LinkAlert(kind: kind, conversationID: id, messageID: message,
                              expiresAt: Int64(now().addingTimeInterval(LinkAlert.lifetime).timeIntervalSince1970))
        for device in access.devices where device.user == user && !isFollowing(device) && shows(device) {
            guard let push = device.replyPush, push.expiresAt > now(), access.user(for: device)?.isSuspended == false else { continue }
            Task { [weak self] in
                let result = await alertPusher.alert(alert, with: push)
                if CallPusher.dropsGrant(result) { self?.access.dropReplyPush(push, for: device) }
            }
        }
    }

    /// Tells a bot's owner, and nobody it is shared with, that it waits until someone signs in to its login. The runtime says
    /// so once for each pause. Bots on one login stop together, so their owner hears of the first.
    private func alertSignIn(for bot: UUID) {
        guard alerts, let bots, let owner = access.owner(ofBot: bot), let conversation = bots.ownConversation(ofBot: bot),
              (signInAlerted[owner] ?? .distantPast).addingTimeInterval(Self.signInAlertPause) <= now() else { return }
        signInAlerted[owner] = now()
        alertDevices(of: owner, .signIn, about: conversation)
    }
    private static let signInAlertPause: TimeInterval = 600

    /// Turns alerts through Noodle Push on or off, at once. What waits as they are turned on is not news.
    public func setAlertsThroughPush(_ on: Bool) throws {
        guard !on || alertPusher != nil else { throw LinkError("This Hub cannot alert sleeping phones through Noodle Push.") }
        guard on != alertsThroughPush else { return }
        alertsThroughPush = on
        saveSettings()
        pendingPushes.values.forEach { $0.cancel() }
        pendingPushes = [:]
        pushedUnread = [:]
        guard on else {
            for device in access.devices where device.replyPush != nil { access.setReplyPush(nil, for: device) }
            return
        }
        for (conversation, user) in bots?.conversationsByPerson() ?? [] {
            pushedUnread[conversation] = (try? bots?.notifyingReplies(in: conversation, for: user).count) ?? 0
        }
        for user in access.users { pushedApprovals[user.id] = bots?.pendingApprovalIDs(of: user.id) ?? [] }
    }

    /// Rings a bot's call through Noodle Push on every one of its owner's devices that gave a grant, whether
    /// or not it follows the Hub now. A phone stops following as Noodle is put away, but one that lost its network,
    /// or that iOS stopped before it could say so, still looks connected here for up to `LinkLimits.idleTimeout`:
    /// as long as most of a ring. The phone reports a push and an in-app ring under the same call ID, so it rings once
    /// either way. A grant Push says can never ring again is forgotten.
    private func ringThroughPush(_ call: LinkIncomingCall, of user: UUID) {
        guard let callPusher else { return }
        let granted = access.devices.filter { $0.user == user && $0.callPush != nil }
        callPusher.log(granted.isEmpty ? "Not ringing through Noodle Push: no device of the caller's owner gave this Hub a grant"
                                       : "Ringing \(granted.count) device(s) through Noodle Push")
        guard !granted.isEmpty else { return }
        let name = bots?.name(ofBot: call.botID) ?? "Noodle"
        for device in granted {
            guard let push = device.callPush else { continue }
            Task { [weak self] in
                guard let self, let current = try? self.paired(device.key), current.id == device.id,
                      current.user == user, current.callPush == push, push.expiresAt > self.now(),
                      let pending = self.bots?.ringingCalls(for: user, now: self.now()).first(where: { $0.id == call.id }) else { return }
                let result = await callPusher.ring(pending, botName: name, with: push)
                if CallPusher.dropsGrant(result) { self.access.dropCallPush(push, for: device) }
            }
        }
    }

    /// Someone can no longer open a conversation: what they watch of it live closes, and their
    /// devices away stop showing its unread replies.
    private func close(_ conversation: UUID, for user: UUID) {
        bots?.closeCall(in: conversation, for: user)
        noodlets?.accessChanged()
        for view in views where view.user == user {
            if case .card(conversation, _) = view.source { view.stream.close() }
        }
        views.removeAll { $0.stream.isClosed }
        pendingPushes.removeValue(forKey: conversation)?.cancel()
        pushedUnread[conversation] = nil
        withdrawPushes(of: conversation, for: user)
    }

    /// Groups that notify differently start again from what notifies now: a muted group, or one in Mentions only
    /// with no reply naming the user, takes back what its devices away show. What waits unread then is not news;
    /// the next reply that notifies is.
    private func notificationsChanged(_ conversations: [UUID], of user: UUID) {
        for conversation in conversations {
            pendingPushes.removeValue(forKey: conversation)?.cancel()
            let unread = (try? bots?.notifyingUnread(in: conversation, for: user)) ?? 0
            pushedUnread[conversation] = unread
            if unread == 0 { withdrawPushes(of: conversation, for: user) }
        }
    }

    private func withdrawPushes(of conversation: UUID, for user: UUID) {
        guard let pushes else { return }
        let devices = access.devices.filter { $0.user == user && $0.pushTopic != nil }
        Task {
            for device in devices {
                do { try await pushes.withdraw(topic: device.pushTopic!, conversation: conversation) }
                catch { Self.pushLog.error("Could not take back a notification: \(error.localizedDescription, privacy: .public)") }
            }
        }
    }

    /// What happens to notifications for devices away, without topics, names or messages.
    private static let pushLog = ProductLog(.hub, .notifications)

    private func checkUploadSize(_ byteCount: Int) throws {
        guard byteCount <= uploadLimit else {
            throw LinkError("\(hubName) takes files up to \(ByteCountFormatter.string(fromByteCount: Int64(uploadLimit), countStyle: .file)).")
        }
    }

    private func handle(_ request: LinkRequest, from key: LinkPublicKey, waitsWhilePacking: Bool = true) async throws -> LinkResponse {
        // On the owner's own Mac these are Noodle's, which changes them too: read them as it left them.
        if access.isPersonal {
            switch request {
            // Kept to the app: devices list none and change none.
            case .connections where !devicesManageTools: return .connections([])
            case .computers where !devicesManageTools: return .computers([])
            case .browsers where !devicesManageTools: return .browsers([])
            case .toolRequestOptions, .answerToolRequest, .saveConnection, .deleteConnection, .assignConnections, .signIn, .finishSignIn,
                 .createComputer, .updateComputer, .deleteComputer, .assignComputers,
                 .computerFiles, .changeComputerFile, .downloadComputerFile, .uploadComputerFile, .computerFileCopy,
                 .createBrowser, .updateBrowser, .deleteBrowser, .assignBrowsers:
                guard devicesManageTools else { throw LinkError("Manage tools, computers and browsers on the Mac.") }
                try readNoodlesTools()
            case .connections, .computers, .browsers:
                try readNoodlesTools()
            case .picture:
                try readNoodlesTools()
            default: break
            }
        }
        switch request {
        case .enroll(let deviceKey, let proof, let deviceName):
            // The invitation's key arrives only from whoever holds the invitation, and works once.
            defer { updateGate() }
            let invitation = invitations.removeValue(forKey: key)
            let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? "Device" : String(trimmed.prefix(80))
            let actor = HubActor(who: invitation.map { "Invitation from \($0.issuer)" } ?? "An invitation no longer valid", user: nil)
            return try access.acting(as: actor) {
                do {
                    guard let invitation, invitation.expires > now(),
                          let user = access.users.first(where: { $0.id == invitation.user }), !user.isSuspended else {
                        throw LinkError("This invitation is no longer valid. Ask for a new one.")
                    }
                    guard deviceKey.isJoinProof(proof, for: key) else { throw LinkError("This device could not prove its key.") }
                    return .status(status(for: access.addDevice(named: name, key: deviceKey, for: user, at: now())))
                } catch {
                    access.note("Tried to pair “\(name)”", refusal: error.localizedDescription, about: invitation.map { [$0.user] } ?? [])
                    throw error
                }
            }
        case .status:
            let device = try paired(key)
            access.markSeen(device, at: now())
            return .status(status(for: device))
        case .invite:
            return try logged(request, from: key) {
                let user = try user(key)
                guard user.canPairDevices else { throw LinkError("You cannot pair devices with \(hubName). Ask whoever keeps it.") }
                return .invitation(try invite(user))
            }
        case .users:
            return try logged(request, from: key) { .users(try admin(key).users()) }
        case .addUser(let draft):
            return try logged(request, from: key) { .user(try admin(key).addUser(draft)) }
        case .updateUser(let id, let draft):
            return try logged(request, from: key) { .user(try admin(key).updateUser(id, with: draft)) }
        case .removeUser(let id):
            return try logged(request, from: key) {
                remove(try admin(key).managedUser(id))
                return .done
            }
        case .removeDevice(let id):
            return try logged(request, from: key) {
                access.remove(try admin(key).managedDevice(id))
                return .done
            }
        case .leave:
            return try logged(request, from: key) {
                access.remove(try paired(key))
                return .done
            }
        case .inviteUser(let id):
            return try logged(request, from: key) { .invitation(try invite(admin(key).managedUser(id))) }
        case .subscribe:
            throw LinkError("Subscriptions open a stream.")
        case .bots:
            return .bots(try hubBots().bots(for: try user(key)))
        case .createBot(let draft):
            return .bot(try hubBots().create(draft, for: try user(key)))
        case .updateBot(let id, let draft):
            return .bot(try hubBots().update(id, with: draft, for: try user(key)))
        case .deleteBot(let id):
            try await hubBots().delete(id, for: try user(key))
            return .done
        case .people:
            return .people(try hubBots().people(for: try user(key)))
        case .setAvatar(let avatar):
            return try logged(request, from: key) {
                let device = try paired(key)
                try access.setAvatar(avatar, for: try user(key))
                return .status(status(for: device))
            }
        case .shareBot(let id, let people):
            return try logged(request, from: key) { .bot(try hubBots().share(id, with: people, for: try user(key))) }
        case .groups:
            return .groups(try hubBots().groups(for: try user(key), on: try paired(key)))
        case .createGroup(let draft):
            return .group(try hubBots().createGroup(draft, for: try user(key), on: try paired(key)))
        case .updateGroup(let id, let draft):
            return .group(try hubBots().updateGroup(id, with: draft, for: try user(key), on: try paired(key)))
        case .importToKeptGroup(let id, let messages):
            try hubBots().importToKeptGroup(id, messages: messages, for: try user(key), on: try paired(key))
            return .done
        case .deleteGroup(let id):
            try hubBots().deleteGroup(id, for: try user(key), on: try paired(key))
            return .done
        case .archive(let change):
            try hubBots().setArchived(change.archived, id: change.id, for: try user(key), on: try paired(key))
            return .done
        case .suspend(let change):
            try hubBots().setSuspended(until: change.until, id: change.id, for: try user(key))
            return .done
        case .stop(let botID):
            try hubBots().stop(botID, for: try user(key))
            return .done
        case .decideNoodletPermission(let bot, let question, let allow):
            return try await hubBots().decideNoodletPermission(bot: bot, question: question, allow: allow, for: try user(key))
                ? .done : .alreadyAnswered
        case .decideApproval(let decision):
            return try await hubBots().decideApproval(decision, for: try user(key)) ? .done : .alreadyAnswered
        case .allowApprovals(let allowance):
            try await hubBots().allowApprovals(allowance, for: try user(key))
            return .done
        case .uploadShareFile(let piece):
            try hubBots().receive(piece, for: try user(key))
            return .done
        case .sharePrivately(let draft):
            try hubBots().share(draft, for: try user(key))
            return .done
        case .endShare(let botID, let shareID):
            try hubBots().endShare(shareID, of: botID, for: try user(key))
            return .done
        case .stopApprovals(let stop):
            try hubBots().stopApprovals(stop, for: try user(key))
            return .done
        case .kick(let botID):
            return try hubBots().kick(botID, for: try user(key)).map(LinkResponse.kickConfirmation) ?? .done
        case .confirmKick(let botID, let confirmationID):
            try hubBots().confirmKick(botID, confirmation: confirmationID, for: try user(key))
            return .done
        case .newSession(let botID):
            try hubBots().startNewSession(botID, for: try user(key))
            return .done
        case .organize(let botID):
            try hubBots().organize(botID, for: try user(key))
            return .done
        case .introduce(let conversationID):
            try hubBots().introduce(in: conversationID, for: try user(key))
            return .done
        case .messages(let conversationID, let after):
            return .messages(try hubBots().messages(in: conversationID, after: after, for: try user(key)))
        case .reactionSync(let sync):
            return .reactionPage(try await hubBots().reactionPage(sync, for: try user(key)))
        case .messagePage(let page):
            return .messages(try await hubBots().page(page, for: try user(key)))
        case .searchMessages(let search):
            return .messageMatches(try await hubBots().searchMessages(search, for: try user(key)))
        case .send(let message):
            return .message(try hubBots().send(message.body, id: message.id, attachmentIDs: message.attachmentIDs,
                                               taskID: message.taskID, in: message.conversationID, for: try user(key),
                                               from: try paired(key), interrupt: message.interrupt == true,
                                               writtenAt: message.writtenAt))
        case .upload(let conversationID, let attachment, let offset, let data):
            // Refused at the first piece, before any of the file is kept.
            try checkUploadSize(attachment.byteCount)
            try hubBots().receive(data, at: offset, of: attachment, in: conversationID, for: try user(key))
            return .done
        case .setBackground(let choice):
            return .background(try hubBots().setBackground(choice, for: try user(key)))
        case .uploadBackground(let piece):
            try checkUploadSize(piece.byteCount)
            return try await hubBots().receiveBackground(piece, for: try user(key)).map(LinkResponse.background) ?? .done
        case .backgroundMedia(let fetch):
            let (data, total) = try await hubBots().backgroundChunk(fetch, for: try user(key))
            return .chunk(data: data, total: total)
        case .linkCard(let conversationID, let attachmentID):
            return .linkCard(try await hubBots().card(of: attachmentID, in: conversationID, for: try user(key)))
        case .linkCardClip(let conversationID, let attachmentID, let revision, let offset):
            let (data, total) = try await hubBots().cardClip(attachmentID, in: conversationID, revision: revision,
                                                            offset: offset, for: try user(key))
            return .chunk(data: data, total: total)
        case .linkPreview(let conversationID, let attachmentID):
            return .picture(try await hubBots().picture(of: attachmentID, in: conversationID, for: try user(key)))
        case .attachmentPreview(let conversationID, let attachmentID, let pixels):
            return .picture(try await hubBots().preview(of: attachmentID, in: conversationID, pixels: pixels, for: try user(key)))
        case .download(let conversationID, let attachmentID, let offset):
            let (data, total) = try hubBots().chunk(of: attachmentID, in: conversationID, at: offset, for: try user(key))
            return .chunk(data: data, total: total)
        case .react(let change):
            return .message(try hubBots().react(change, for: try user(key)))
        case .markRead(let mark):
            try hubBots().markRead(mark, for: try user(key))
            return .done
        case .pin(let pin):
            let user = try user(key)
            let library = await libraryItems(among: [pin.conversationID], of: user)
            let pinKey = try noodlets?.pinKey(pin.conversationID, for: user, creating: library.contains(pin.conversationID))
            try hubBots().setPinned(pin.pinned, pin.conversationID, library: library, for: user, pinKey: pinKey)
            return .done
        case .arrangePins(let order):
            let user = try user(key)
            let library = await libraryItems(among: order, of: user)
            var keys = [UUID: UUID]()
            for id in library { keys[id] = try noodlets?.pinKey(id, for: user) }
            try hubBots().arrangePins(order, library: library, for: user, pinKeys: keys)
            return .done
        case .setNotifications(let change):
            try hubBots().setNotifications(change.notifications, conversation: change.conversationID, for: try user(key))
            return .done
        case .ownerAway:
            return .ownerAway(try hubBots().ownerAway(for: user(key)))
        case .setOwnerAway(let away):
            try hubBots().setOwnerAway(away, for: user(key))
            return .ownerAway(try hubBots().ownerAway(for: user(key)))
        case .setGroupNotifications(let level):
            try hubBots().setGroupNotifications(level, for: try user(key))
            return .status(status(for: try paired(key)))
        case .pushTopic(let registration):
            let topic = registration.topic.flatMap { (1...128).contains($0.count) ? $0 : nil }
            let device = try paired(key)
            access.setPushTopic(topic, showsHostedQuestions: registration.showsHostedQuestions, for: device)
            access.setShowsHostedApprovals(registration.showsHostedApprovals, for: device)
            Self.pushLog.notice("A device \(topic == nil ? "stopped listening" : "listens", privacy: .public) for unread replies")
            return .done
        case .addressReader:
            guard addressLookup, addressTransport != nil else { throw LinkError("Address lookup is off.") }
            let publisher = try access.addressPublisher(for: paired(key))
            publishAddresses()
            return .addressReader(try publisher.reader)
        case .widgetAccess(let reader, let proof, let grant):
            let device = try paired(key)
            guard bots != nil else { throw LinkError(LinkProtocol.unknownRequest) }
            if let reader {
                guard let proof, reader.isJoinProof(proof, for: key), access.device(for: reader) == nil,
                      !access.devices.contains(where: { $0.id != device.id && $0.widgetKey == reader }) else {
                    throw LinkError("The widget needs its own key.")
                }
            }
            if let grant {
                guard reader != nil, grant.widgets == true else { throw LinkError("Expected a widget grant.") }
                try LinkCallPush.validate(grant, device: device.key, hub: self.key, now: now())
            }
            // Reading is independent of push. A Hub without a configured transport neither
            // keeps the grant nor contacts Push, even if the phone supplied one.
            access.setWidgetAccess(reader, grant: widgetPusher == nil ? nil : grant, for: device)
            updateGate()
            return .done
        case .widgetBots:
            guard let phone = access.devices.first(where: { $0.widgetKey == key }) else {
                throw LinkError("This widget is no longer paired.")
            }
            let owner = try user(phone.key)
            let rows = try await hubBots().widgetBots(for: owner)
            guard access.device(for: phone.key)?.widgetKey == key, try user(phone.key).id == owner.id else {
                throw LinkError("This widget is no longer paired.")
            }
            return .widgetBots(rows)
        case .callPush(let push):
            let device = try paired(key)
            guard bots != nil, callPusher != nil || (push.grant == nil && device.callPush != nil) else { throw LinkError(LinkProtocol.unknownRequest) }
            let kept = try push.checked(device: device.key, hub: self.key, now: now())
            access.setCallPush(kept.map { HubCallPush(grant: $0.grant, callKey: $0.callKey) }, for: device)
            Self.pushLog.notice("A device \(kept == nil ? "stopped ringing" : "rings", privacy: .public) through Noodle Push while away")
            callPusher?.log(kept == nil ? "A device took back its grant to ring through Noodle Push"
                                        : "A device gave a grant to ring it through Noodle Push")
            return .done
        case .replyPush(let push):
            let device = try paired(key)
            guard alerts || (push.grant == nil && device.replyPush != nil) else { throw LinkError(LinkProtocol.unknownRequest) }
            let kept = try push.checked(device: device.key, hub: self.key, now: now(), alerts: true)
            access.setReplyPush(kept.map { HubCallPush(grant: $0.grant, callKey: $0.callKey) }, for: device)
            access.setShowsHostedApprovals(push.showsHostedApprovals, for: device)
            Self.pushLog.notice("A device \(kept == nil ? "stopped alerts" : "takes alerts", privacy: .public) through Noodle Push while away")
            return .done
        case .toolCatalog:
            _ = try user(key)
            return .toolCatalog(HubConnections.catalogue)
        case .connections:
            return .connections(try hubConnections().link(for: try user(key)))
        case .picture(let owner):
            let user = try user(key)
            switch owner {
            case .bot(let id): return .picture(try hubBots().picture(ofBot: id, for: user))
            case .connection(let id): return .picture(try hubConnections().link(for: user).first { $0.id == id }?.iconData)
            case .computer(let id): return .picture(try hubComputers().link(for: user).first { $0.id == id }?.icon)
            case .computerScreen(let id): return .picture(try await hubComputers().screen(of: id, for: user))
            case .browser(let id): return .picture(try hubBrowsers().link(for: user).first { $0.id == id }?.icon)
            // Anyone on the Hub may see anyone's, as `people` lists everyone.
            case .person(let id): return .picture(access.picture(of: id))
            case .noodlet(let id): return .picture(try await hubNoodlets(for: user).picture(of: id, for: user))
            }
        case .saveConnection(let draft):
            let user = try user(key)
            _ = try await hubConnections().saveMetadata(draft, for: user)
            return .connection(try hubConnections().link(for: user).first { $0.id == draft.id } ?? {
                throw LinkError("The connection was saved but could not be read back.")
            }())
        case .deleteConnection(let id):
            let user = try user(key)
            try hubConnections().remove(id, for: user)
            return .done
        case .toolRequestOptions(let botID, let requestID):
            return .toolRequestOptions(try hubBots().toolRequestOptions(botID: botID, requestID: requestID, for: user(key)))
        case .answerToolRequest(let botID, let requestID, let connectionID):
            try hubBots().answerToolRequest(botID: botID, requestID: requestID, connectionID: connectionID, for: user(key))
            return .done
        case .assignConnections(let botID, let connectionIDs):
            let user = try user(key)
            try hubConnections().assign(Set(connectionIDs), to: botID, for: user)
            return .done
        case .signIn(let connectionID, let redirect):
            try hubConnections().signIn(connectionID, redirect: redirect, for: try user(key)) { [weak self] url in
                self?.push(.signInPage(connectionID: connectionID, url: url), toDevice: key) ?? false
            }
            return .done
        case .finishSignIn(let connectionID, let callback):
            try hubConnections().finishSignIn(connectionID, callback: callback, for: try user(key))
            return .done
        case .computers:
            let computers = try hubComputers()
            await computers.refresh()
            return .computers(computers.link(for: try user(key)).map { computer in
                var computer = computer
                computer.pinnedAt = bots?.pinnedAt(computer.id)
                return computer
            })
        case .computerTemplates:
            return .computerTemplates(try await hubComputers().linkTemplates(for: try user(key)))
        case .createComputer(let requestID, let draft):
            let computers = try hubComputers(), user = try user(key)
            Task { [weak self] in
                do {
                    let made = try await computers.create(draft, for: user)
                    self?.push(.computerCreated(requestID: requestID, computer: made, error: nil), to: user.id)
                    self?.push(.computersChanged, to: user.id)
                } catch {
                    self?.push(.computerCreated(requestID: requestID, computer: nil, error: error.localizedDescription), to: user.id)
                }
            }
            return .done
        case .updateComputer(let id, let draft):
            let computers = try hubComputers(), user = try user(key)
            let changed = try await computers.update(id, with: draft, for: user)
            push(.computersChanged, to: user.id)
            return .computer(changed)
        case .computerFiles(let folder):
            return .computerFiles(try await hubComputers().files(folder, for: try user(key)))
        case .changeComputerFile(let change):
            try await hubComputers().change(change, for: try user(key))
            return .done
        case .downloadComputerFile(let fetch):
            return try await hubComputers().download(fetch, for: try user(key))
        case .uploadComputerFile(let piece):
            return try await hubComputers().upload(piece, for: try user(key))
        case .computerFileCopy(let id, let cancel):
            return try hubComputers().computerFileCopy(id: id, cancel: cancel, for: try user(key))
        case .openSurface, .openOwn:
            throw LinkError("Surfaces open a stream.")
        case .openComputerTerminal:
            throw LinkError("Terminals open a stream.")
        case .signInForm(let conversationID, let attachmentID):
            let user = try user(key)
            let browser = try await watchedBrowser(.card(conversationID: conversationID, attachmentID: attachmentID), by: user)
            return .signInForm(try await hubBrowsers().signInForm(browser: browser, for: user))
        case .ownSignInForm(let id):
            let user = try user(key)
            let browser = try await watchedBrowser(.own(.browser(id)), by: user)
            return .signInForm(try await hubBrowsers().signInForm(browser: browser, for: user))
        case .fillSignIn(let fill):
            let user = try user(key)
            let browser = try await watchedBrowser(fill.source, by: user)
            try await hubBrowsers().fillSignIn(fill, browser: browser, for: user)
            return .done
        case .startCall:
            throw LinkError("Calls open a stream.")
        case .browsers:
            let browsers = try hubBrowsers()
            await browsers.refresh()
            return .browsers(browsers.link(for: try user(key)).map { browser in
                var browser = browser
                browser.pinnedAt = bots?.pinnedAt(browser.id)
                return browser
            })
        case .createBrowser(let draft):
            let browsers = try hubBrowsers(), user = try user(key)
            let made = try await browsers.create(draft, for: user)
            push(.browsersChanged, to: user.id)
            return .browser(made)
        case .updateBrowser(let id, let draft):
            let browsers = try hubBrowsers(), user = try user(key)
            let changed = try await browsers.update(id, with: draft, for: user)
            push(.browsersChanged, to: user.id)
            return .browser(changed)
        case .deleteBrowser(let id):
            let user = try user(key)
            try await hubBrowsers().delete(id, for: user)
            push(.browsersChanged, to: user.id)
            return .done
        case .assignBrowsers(let botID, let browserIDs):
            let user = try user(key)
            try hubBrowsers().assign(Set(browserIDs), to: botID, for: user)
            push(.browsersChanged, to: user.id)
            return .done
        case .deleteComputer(let id):
            let user = try user(key)
            try await hubComputers().delete(id, for: user)
            push(.computersChanged, to: user.id)
            return .done
        case .assignComputers(let botID, let computerIDs):
            let user = try user(key)
            try hubComputers().assign(Set(computerIDs), to: botID, for: user)
            push(.computersChanged, to: user.id)
            return .done
        case .noodlet(let conversationID, let attachmentID):
            let user = try user(key)
            // The same rule as watching it live: a noodlet from the folder of the bot that shared it.
            guard case (.noodlet(let noodlet), let bot) = try await hubBots().companionLink(attachmentID, in: conversationID, for: user) else {
                throw LinkError("That is not a noodlet.")
            }
            let bots = try hubBots()
            let opened = try await hubNoodlets(for: user).open(noodlet, of: bot, for: user, packed: !waitsWhilePacking) {
                bots.canOpen(conversationID, for: user.id)
            }
            push(.noodletsChanged, to: user.id)
            return .noodlet(opened)
        #if os(macOS) || os(Linux)
        case .shareNoodlet(let upload):
            let user = try user(key), store = try hubNoodlets(for: user)
            if try await store.shares.receive(upload, user: user.id, device: key) { store.sharesChanged() }
            return .done
        case .setNoodletPeople(let id, let people):
            let user = try user(key), store = try hubNoodlets(for: user)
            try store.shares.setPeople(people, id: id, user: user)
            store.sharesChanged()
            return .done
        case .withdrawNoodlet(let id):
            let user = try user(key)
            guard let noodlets else { throw LinkError(LinkProtocol.unknownRequest) }
            try noodlets.shares.withdraw(id, user: user)
            noodlets.sharesChanged()
            return .done
        case .adminNoodlets:
            guard let noodlets else { throw LinkError(LinkProtocol.unknownRequest) }
            return .noodlets(try noodlets.shares.listing(for: user(key), admin: true))
        #else
        case .shareNoodlet, .setNoodletPeople, .withdrawNoodlet, .adminNoodlets:
            throw LinkError(LinkProtocol.unknownRequest)
        #endif
        case .ownNoodlet(let id):
            let user = try user(key), noodlets = try hubNoodlets(for: user)
            #if os(macOS) || os(Linux)
            if let opened = try noodlets.openCopy(id, for: user) { return .noodlet(opened) }
            #endif
            if case .card(let conversationID, let attachmentID) = card(for: .own(.noodlet(id)), of: user) {
                return try await handle(.noodlet(conversationID: conversationID, attachmentID: attachmentID), from: key, waitsWhilePacking: waitsWhilePacking)
            }
            let bot = try await noodlets.maker(of: id, for: user)
            let opened = try await noodlets.open(id, of: bot, for: user) { noodlets.keeps(noodletOf: bot, for: user) }
            push(.noodletsChanged, to: user.id)
            return .noodlet(opened)
        case .noodlets:
            let user = try user(key)
            // Devices ask with everything else of theirs; what is not offered is an empty list, not an error.
            guard access.offers(.noodlets, to: user) else { return .noodlets([], unavailable: false, disabled: true) }
            let listed = try? await noodlets?.list(for: user)
            guard try self.user(key).id == user.id, access.offers(.noodlets, to: user) else {
                return .noodlets([], unavailable: false, disabled: true)
            }
            func pinned(_ item: LinkKeptNoodlet) throws -> LinkKeptNoodlet {
                var item = item
                item.pinnedAt = try bots?.pinnedAt(noodlets?.pinKey(item.id, for: user) ?? item.id)
                return item
            }
            guard let listed else {
                #if os(macOS) || os(Linux)
                // Applet may be restarting. The Hub still knows which direct shares were revoked.
                if let shared = try noodlets?.shares.listing(for: user) {
                    return .noodlets(try shared.map(pinned), unavailable: true, disabled: false)
                }
                #endif
                return .noodlets([], unavailable: true)
            }
            return .noodlets(try listed.map(pinned), unavailable: false, disabled: false)
        case .noodletClip(let id, let offset):
            let user = try user(key)
            let (data, total) = try await hubNoodlets(for: user).clip(of: id, from: offset, for: user)
            return .chunk(data: data, total: total)
        case .noodletArchive(let grant, let offset):
            let user = try user(key)
            let (data, total) = try await hubNoodlets(for: user).archive(grant, from: offset, for: user.id)
            return .chunk(data: data, total: total)
        case .noodletIndex(let page):
            let user = try user(key)
            return try await hubNoodlets(for: user).index(page, for: user.id)
        case .noodletParts(let batch):
            let user = try user(key)
            return try await hubNoodlets(for: user).parts(batch, for: user.id)
        case .noodletCall(let piece):
            let user = try user(key)
            return try await hubNoodlets(for: user).call(piece, for: user.id).map(LinkResponse.noodletAnswer) ?? .done
        case .host(let request):
            return try host(request, from: key)
        case .hubSharing(let botID):
            return .hubSharing(try await sharingThroughHubs(botID, from: key).list(botID))
        case .takeEffect(let conversationID):
            return .effect(try hubBots().takeEffect(in: conversationID, for: try user(key)))
        case .declineCall(let id):
            try hubBots().declineCall(id, for: try user(key))
            return .done
        case .hostedMembers:
            return .hostedMembers(try hubBots().hostedMembers(for: try user(key)))
        case .usage(let query):
            // Someone sees their own bots' usage; an admin anyone's, as the Hub's admin does with noodlectl usage.
            let user = try user(key)
            let only: HubUser?
            if user.isAdmin, !access.isPersonal {
                only = try query.person.map { try HubAdministration(self, as: .admin(user.id)).person($0) }
            } else {
                guard query.person.map({ NameMatching.same($0, user.name) || $0 == user.id.uuidString }) ?? true else {
                    throw LinkError("Only an admin of this Hub can see someone else's usage.")
                }
                only = user
            }
            guard query.from < query.to else { throw LinkError("The period ends before it starts.") }
            return .usage(try await hubBots().usage(query, only: only))
        case .shareOnHub(let botID, let hub, let people):
            return .hubSharing(try await sharingThroughHubs(botID, from: key).share(botID, hub, people))
        case .activity(let query):
            return .activity(try hubBots().activity(of: query.botID, after: query.after, for: try user(key)))
        case .watchActivity:
            throw LinkError("Activity opens a stream.")
        }
    }

    /// A request from a device about the bots it runs itself, answered for that device alone.
    private func host(_ request: LinkHostRequest, from key: LinkPublicKey) throws -> LinkResponse {
        let device = try paired(key), bots = try hubBots()
        switch request {
        case .publish(let id, let draft):
            return .hostedBot(try bots.publish(id, draft, for: try user(key), on: device))
        case .bots:
            return .hostedBots(try bots.hostedBots(on: device))
        case .messagePage(let page):
            return .messages(try bots.hostedPage(page, on: device))
        case .download(let conversationID, let attachmentID, let offset):
            let (data, total) = try bots.hostedChunk(of: attachmentID, in: conversationID, at: offset, on: device)
            return .chunk(data: data, total: total)
        case .upload(let conversationID, let attachment, let offset, let data):
            try checkUploadSize(attachment.byteCount)
            try bots.hostedReceive(data, at: offset, of: attachment, in: conversationID, on: device)
            return .done
        case .reply(let reply):
            return .message(try bots.hostedReply(reply, on: device))
        case .delivered(let conversationID, let messageIDs):
            try bots.hostedDelivered(messageIDs, in: conversationID, on: device)
            return .done
        case .phase(let botID, let phase):
            try bots.setHostedPhase(phase, of: botID, on: device)
            return .done
        case .react(let change):
            return .message(try bots.hostedReact(change, on: device))
        case .effect(let conversationID, let id, let kind, let botID):
            try bots.hostedEffect(kind, id: id, in: conversationID, botID: botID, on: device)
            return .done
        case .questions(let open):
            try bots.setHostedQuestions(open, on: device)
            return .done
        case .approvals(let open):
            try bots.setHostedApprovals(open, on: device)
            return .done
        case .claimDecision(let id):
            try bots.claimHostedDecision(id, on: device)
            return .done
        case .decided(let id, let outcome):
            bots.hostedDecided(id, outcome, on: device)
            return .done
        }
    }

    /// Sharing one of the owner's own bots on the Mac through the Hubs the Mac joined; never a copy of a bot kept on one.
    private func sharingThroughHubs(_ bot: UUID, from key: LinkPublicKey) throws
        -> (list: (UUID) async throws -> [LinkHubSharing], share: (UUID, String, [UUID]) async throws -> [LinkHubSharing]) {
        _ = try user(key)
        guard access.isPersonal, let hubSharing, let shareOnHub else { throw LinkError("This Noodle Hub shares its bots itself.") }
        guard try hubBots().name(ofBot: bot) != nil else { throw LinkError("There is no such bot.") }
        return (hubSharing, shareOnHub)
    }

    /// Which of these are the user's own noodlets, computers and browsers.
    private func libraryItems(among ids: [UUID], of user: HubUser) async -> Set<UUID> {
        var found: Set<UUID> = []
        for id in ids {
            #if os(macOS) || os(Linux)
            if access.offers(.noodlets, to: user), noodlets?.shares.visible(id, to: user.id) != nil {
                found.insert(id)
                continue
            }
            #endif
            if computers?.keeps(id, for: user) == true || browsers?.keeps(id, for: user) == true {
                found.insert(id)
            } else if bots?.keeps(conversation: id, for: user) != true, let noodlets, (try? await noodlets.maker(of: id, for: user)) != nil {
                found.insert(id)
            }
        }
        return found
    }

    /// What runs noodlets on the user's devices, while the Hub and their plan include them.
    private func hubNoodlets(for user: HubUser) throws -> HubNoodlets {
        guard let noodlets else { throw LinkError(bots == nil ? "This Noodle Hub does not keep bots." : "This Noodle Hub does not run noodlets.") }
        try access.checkOffers(.noodlets, to: user)
        return noodlets
    }

    /// Fails the request when they cannot be read: working on an older copy would save it over Noodle's.
    private func readNoodlesTools() throws {
        do {
            try connections?.reloadAssignments()
            try computers?.reloadAssignments()
            try browsers?.reloadAssignments()
        } catch { throw LinkError("Could not read this Mac's tools, computers and browsers.") }
    }

    /// The browser the user watches live as `source`, by the same rule as opening it: only the person watching it signs
    /// in to it, and watching something else in the same conversation does not count.
    private func watchedBrowser(_ source: LinkSource, by user: HubUser) async throws -> UUID {
        if access.isPersonal { try readNoodlesTools() }
        let link: CompanionLink = switch source {
        case .card(let conversation, let attachment): try await hubBots().companionLink(attachment, in: conversation, for: user).link
        case .own(.browser(let id)): .browser(id, tab: nil)
        case .own: throw LinkError("That is not a browser.")
        }
        guard case .browser(let browser, _) = link, try access.isPersonal || hubBrowsers().keeps(browser, for: user) else {
            throw LinkError("That browser is not yours or no longer exists.")
        }
        guard views.contains(where: { $0.user == user.id && $0.source == source && !$0.stream.isClosed }) else {
            throw LinkError("Open the browser live to sign in.")
        }
        return browser
    }

    private func hubBrowsers() throws -> any HubBrowsing {
        guard let browsers else { throw LinkError("This Noodle Hub does not keep browsers.") }
        return browsers
    }

    private func hubComputers() throws -> any HubComputing {
        guard let computers else { throw LinkError("This Noodle Hub does not keep computers.") }
        return computers
    }

    private func hubConnections() throws -> HubConnections {
        guard let connections else { throw LinkError("This Noodle Hub does not keep tool connections.") }
        return connections
    }

    private func paired(_ key: LinkPublicKey) throws -> HubDevice {
        guard let device = access.device(for: key) else { throw LinkError("This device is not paired with \(hubName).") }
        guard access.user(for: device)?.isSuspended != true else { throw LinkError("Your access to this Hub is suspended.") }
        return device
    }

    private func user(_ key: LinkPublicKey) throws -> HubUser {
        let device = try paired(key)
        guard let user = access.user(for: device) else { throw LinkError("This device is not paired with \(hubName).") }
        return user
    }

    /// Makes the request's changes as the device's user, and keeps it in the log if the Hub refuses it.
    private func logged(_ request: LinkRequest, from key: LinkPublicKey, _ body: () throws -> LinkResponse) throws -> LinkResponse {
        let device = access.device(for: key), user = device.flatMap(access.user(for:))
        let actor = HubActor(who: device.map { "\(user?.name ?? "Someone") on \($0.name)" } ?? "A device not paired", user: user?.id)
        return try access.acting(as: actor) {
            do {
                return try body()
            } catch {
                let (what, users) = attempt(request, by: user)
                access.note(what, refusal: error.localizedDescription, about: users)
                throw error
            }
        }
    }

    /// What a refused request tried, and whom it was about.
    private func attempt(_ request: LinkRequest, by actor: HubUser?) -> (String, [UUID]) {
        func name(_ id: UUID) -> String { access.users.first { $0.id == id }?.name ?? "someone no longer on the Hub" }
        switch request {
        case .users:
            return ("Tried to list the users", [])
        case .addUser(let draft):
            let name = draft.name?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ConversationName.maximumLength) ?? ""
            return (name.isEmpty ? "Tried to add someone" : "Tried to add \(name)", [])
        case .updateUser(let id, _):
            return ("Tried to change \(name(id))", [id])
        case .removeUser(let id):
            return ("Tried to remove \(name(id))", [id])
        case .removeDevice(let id):
            guard let device = access.devices.first(where: { $0.id == id }) else { return ("Tried to unpair a device no longer paired", []) }
            return ("Tried to unpair “\(device.name)”", [device.user])
        case .inviteUser(let id):
            return ("Tried to invite a device for \(name(id))", [id])
        case .leave:
            return ("Tried to leave", [])
        case .shareBot(let id, _):
            return ("Tried to change whom \(bots?.name(ofBot: id) ?? "a bot") is shared with", [])
        case .setAvatar:
            return ("Tried to change their picture", [])
        default:
            return (actor.map { "Tried to invite a device for \($0.name)" } ?? "Tried to invite a device", [])
        }
    }

    private func admin(_ key: LinkPublicKey) throws -> HubAdmin {
        try HubAdmin(try user(key), access: access, link: self, isConnected: isConnected)
    }

    /// Removes a user with their devices and everything they keep on the Hub.
    public func remove(_ user: HubUser) {
        bots?.removeBots(of: user)
        connections?.removeConnections(of: user)
        computers?.removeComputers(of: user)
        browsers?.removeBrowsers(of: user)
        access.remove(user)
    }

    private func hubBots() throws -> HubBots {
        guard let bots else { throw LinkError("This Noodle Hub does not keep bots.") }
        return bots
    }

    /// The harnesses a person's bots may run on, each with the models their plan lets them use, as the apps' bot
    /// editors and noodlectl offer them.
    public func harnesses(for user: HubUser?) -> [LinkHarness] {
        let plan = access.plans.first { $0.id == user?.plan }
        let lent: [HubHarness]
        if access.isPersonal, let bots {
            // What the Mac's bot editor offers: each installed harness, with or without one of its profiles.
            lent = bots.installedProviders.flatMap { provider in
                [HubHarness(provider: provider, profile: nil)]
                    + profiles.profiles(for: provider).map { HubHarness(provider: provider, profile: $0.id) }
            }
        } else {
            // A harness turned off on the Hub is lent to no one, whatever the plan says.
            lent = Array(plan?.harnesses ?? []).filter { bots?.isOn($0.provider) ?? true }
        }
        return lent.compactMap { harness -> LinkHarness? in
            var profileName: String?
            if let id = harness.profile {
                // A profile deleted outside the plan editor lends nothing.
                guard let profile = profiles.profile(id) else { return nil }
                profileName = profile.displayName
            }
            let known = bots?.models(for: harness.provider, profile: harness.profile) ?? []
            var models = known.map {
                LinkModel(id: $0.id, name: $0.displayName,
                          efforts: $0.supportedEfforts.map { LinkEffort(id: $0.id, name: $0.displayName) },
                          defaultEffort: $0.defaultEffort.isEmpty ? nil : $0.defaultEffort)
            }
            let allowed = user.flatMap { access.models(on: harness, for: $0) }
            if let allowed {
                // Models the Hub no longer lists stay usable until the plan drops them.
                models = models.filter { allowed.contains($0.id) }
                    + allowed.subtracting(known.map(\.id)).sorted().map { LinkModel(id: $0, name: $0) }
            }
            return LinkHarness(provider: harness.provider.rawValue, providerName: harness.provider.displayName,
                               profile: harness.profile, profileName: profileName, models: models,
                               restrictsModels: allowed != nil,
                               voices: bots?.voiceCallsEnabled == false ? [] : harness.provider.voices.map {
                                   LinkCallVoice(id: $0.id, name: $0.name, presentation: $0.presentation == .feminine ? .feminine : .masculine)
                               })
        }
        .sorted { ($0.providerName, $0.profileName ?? "") < ($1.providerName, $1.profileName ?? "") }
    }

    private func status(for device: HubDevice) -> LinkStatus {
        let user = access.users.first { $0.id == device.user }
        let plan = access.plans.first { $0.id == user?.plan }
        var result = LinkStatus(hubName: hubName, userName: user?.name ?? "", planName: plan?.name ?? "",
                          harnesses: harnesses(for: user), endpoints: endpoints, canPairDevices: user?.canPairDevices ?? false,
                          isAdmin: !access.isPersonal && user?.isAdmin == true, canShareBots: !access.isPersonal && bots != nil,
                          userID: user?.id, avatar: user?.avatar, imageModel: bots?.imageModel, keepsAnnotations: bots != nil,
                          signsInToBrowsers: browsers != nil, ringsThroughPush: callPusher != nil && bots != nil,
                          callPushExpiresAt: callPusher == nil ? nil : device.callPush?.expiresAt, explainsPauses: bots != nil, mutesGroups: bots != nil,
                          notifiesMentions: bots != nil, groupNotifications: user.flatMap { bots?.groupNotifications(for: $0) },
                          suspendsBots: bots != nil, stopsBots: bots != nil, hostsGroupMembers: !access.isPersonal && bots != nil,
                          showsActivity: bots != nil, browsesComputerFiles: computers != nil,
                          opensComputerTerminals: computers != nil, hasLibrary: true,
                          streamsNoodlets: user.map(access.streamsNoodlets) ?? true,
                          offersComputers: user.map { access.offers(.computers, to: $0) } ?? true,
                          offersBrowsers: user.map { access.offers(.browsers, to: $0) } ?? true,
                          offersNoodlets: user.map { access.offers(.noodlets, to: $0) } ?? true)
        #if os(macOS) || os(Linux)
        result.acceptsNoodlets = noodlets != nil && access.acceptsNoodlets && result.offersNoodlets
        #endif
        if addressLookup, addressTransport != nil { result.addressLookup = true }
        result.widgetAccess = bots != nil
        if alerts {
            result.repliesThroughPush = true
            result.replyPushExpiresAt = device.replyPush?.expiresAt
        }
        result.takesHostedQuestions = !access.isPersonal && bots != nil
        result.takesHostedApprovals = result.takesHostedQuestions
        if let user, access.lendsNoHarness(to: user) { result.noHarness = true }
        result.schedulesGroupArchive = bots?.schedulesGroupArchive == true
        if result.ringsThroughPush && widgetPusher == nil { result.widgetPush = false }
        result.widgetPushExpiresAt = widgetPusher == nil ? nil : device.widgetGrant.map { Date(timeIntervalSince1970: TimeInterval($0.expiresAt)) }
        return result
    }

    /// Desktop settings and explicit server bindings use the same lease implementation.
    private func openRouterPort() async {
        guard routerLeases.isEmpty, case .listening(let port) = state else { return }
        let ticket = listenerGeneration
        var requests: [(UInt16, any RouterPortMapper)] = []
        if networkPolicy != nil, let server = server as? LinkListenerSet {
            var mapped = Set<Int>()
            for binding in server.bindings where binding.binding.openRouterPort && !(binding.host?.contains(":") ?? false) {
                guard mapped.insert(binding.index).inserted else { continue }
                requests.append((binding.binding.port, makeRouter(binding)))
            }
        } else if opensRouterPort, let routerMapper { requests.append((port, routerMapper)) }
        for (port, mapper) in requests {
            let lease = RouterPortLease(port: port, mapper: mapper, checks: routerChecks) { [weak self] in self?.routerChanged() }
            lease.useAddressLookup(addressLookup && addressTransport != nil)
            routerLeases.append(lease)
            await lease.open()
            guard ticket == listenerGeneration, case .listening = state else { lease.close(); return }
        }
    }

    /// A burst of failed uploads or disconnected subscriptions needs one router check.
    private func checkRouterSoon() {
        guard addressLookup, addressTransport != nil, !routerLeases.isEmpty,
              ContinuousClock.now >= nextRouterCheck else { return }
        nextRouterCheck = .now + .seconds(1)
        routerLeases.forEach { $0.checkSoon() }
    }

    private func routerChanged() {
        networkChanges += 1
        router = routerLeases.first?.state ?? .off
        publishAddresses()
    }

    private func closeRouterPort() {
        let leases = routerLeases
        routerLeases = []
        leases.forEach { $0.close() }
        router = .off
        publishAddresses()
    }

    /// Reconcile each paired device independently. A changed mapping or removed pairing
    /// takes effect immediately. Regular check-ins never postpone the renewal timer.
    private func publishAddresses(renew: Bool = false) {
        guard let addressTransport, let hub = try? identity.get(),
              !published.isEmpty || !publishing.isEmpty || access.devices.contains(where: { $0.addressPublisher != nil }) else { return }
        var next: [LinkAddressPublisher: [LinkEndpoint]] = [:]
        if addressLookup, case .listening = state {
            let candidates = LinkAddressReader.candidates(endpoints)
            if !candidates.isEmpty {
                for device in access.devices where access.user(for: device)?.isSuspended == false {
                    if let publisher = device.addressPublisher { next[publisher] = candidates }
                }
            }
        }
        for publisher in Set(next.keys).union(published.keys).union(publishing.keys) {
            let target = next[publisher] ?? []
            if let waiting = publishing[publisher] {
                guard waiting.target != target else { continue }
                // Even a return to the last confirmed address needs a newer signature.
                // A cancelled request may already have reached Push.
                waiting.task.cancel()
            } else if !renew, published[publisher] == target { continue }

            let task = Task { [weak self] in
                let deadline = ContinuousClock.now + .seconds(600)
                var delay = 300
                while !Task.isCancelled, let self {
                    self.lastIssued = max(self.lastIssued + 1, Int64(self.now().timeIntervalSince1970 * 1000))
                    guard let record = try? publisher.publish(target, issued: self.lastIssued, hub: hub),
                          let body = try? JSONEncoder().encode(record) else {
                        self.publishing[publisher] = nil
                        return
                    }
                    let url = LinkCallPush.service.appendingPathComponent("v1/address/publish")
                    let answer = try? await addressTransport.post(body, to: url, timeout: 2)
                    guard !Task.isCancelled else { return }
                    if answer?.status == 200 {
                        self.published[publisher] = target.isEmpty ? nil : target
                        self.publishing[publisher] = nil
                        return
                    }
                    // A withdrawal needs no further attempts after expiry. On stop or
                    // opt-out, send only the final withdrawal and leave Push alone.
                    if target.isEmpty, !self.addressLookup || self.state == .stopped || ContinuousClock.now >= deadline {
                        self.published[publisher] = nil
                        self.publishing[publisher] = nil
                        return
                    }
                    self.checkRouterSoon()
                    do { try await Task.sleep(for: .milliseconds(Int.random(in: delay...delay * 3 / 2))) } catch { return }
                    delay = min(30_000, delay * 2)
                }
            }
            publishing[publisher] = (target, task)
        }
        if next.isEmpty {
            renewal?.cancel()
            renewal = nil
        } else if renewal == nil {
            renewal = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Int.random(in: 270...300))) } catch { return }
                self?.renewal = nil
                self?.publishAddresses(renew: true)
            }
        }
    }

    private func saveSettings() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? AtomicFile.write(JSONEncoder().encode(Settings(manualAddress: manualAddress, opensRouterPort: opensRouterPort,
                                                            addressLookup: addressLookup, alerts: alertsThroughPush ? true : nil, uploadLimit: uploadLimit, name: customName, alternatePort: alternatePort, returned: returned)),
                              to: directory.appendingPathComponent("link.json"))
    }
}

/// Who may finish a handshake, read on the link's queue while the devices change on the main actor.
private final class LinkGate: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: Set<LinkPublicKey> = []
    private var invitations: [LinkPublicKey: Date] = [:]

    func update(keys: Set<LinkPublicKey>, invitations: [LinkPublicKey: Date]) {
        lock.withLock {
            self.keys = keys
            self.invitations = invitations
        }
    }

    /// When each key turned away was last named in the log.
    private var named: [LinkPublicKey: Date] = [:]

    @Sendable func admits(_ key: LinkPublicKey) -> Bool {
        let (admitted, name) = lock.withLock { () -> (Bool, Bool) in
            if keys.contains(key) || invitations[key].map({ $0 > Date() }) ?? false { return (true, false) }
            // A stranger knocking shows, but one knocking again and again names itself at most once an hour, and
            // a crowd of them cannot grow this without end.
            let now = Date()
            if named.count > 1_000 { named = named.filter { now.timeIntervalSince($0.value) < 3_600 } }
            guard named[key].map({ now.timeIntervalSince($0) >= 3_600 }) ?? (named.count <= 1_000) else { return (false, false) }
            named[key] = now
            return (false, true)
        }
        if name { HubLog.link.warning("Turned away a device that is not paired, with key \(key.fingerprint, privacy: .public)") }
        return admitted
    }
}

/// Shows a device that is away how many replies wait unread in a conversation, as a notification.
/// Only the topic the device gave and the count leave the Hub; the device fetches the rest itself.
public protocol HubPushPublisher: Sendable {
    func publish(topic: String, conversation: UUID, unread: Int) async throws
    /// The replies were read: nothing more to show.
    func withdraw(topic: String, conversation: UUID) async throws
}

/// Where a call's incoming frames go, once the call is ready for them.
private final class CallFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var hear: (@Sendable (Data) -> Void)?

    func connect(_ hear: @escaping @Sendable (Data) -> Void) { lock.withLock { self.hear = hear } }
    func receive(_ frame: Data) { lock.withLock { hear }?(frame) }
}
