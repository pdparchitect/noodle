// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodleHubClient
import NoodleRuntimeSettings
import NoodletRuntime
import Observation
import ProductIdentity
import SwiftUI

/// A card in a Hub bot's conversation, or something of the person's own on a Hub, opened live.
struct HubSurfaceTarget: Hashable {
    enum Place: Hashable {
        case card(conversationID: UUID, attachmentID: UUID)
        /// By the key of the Hub that keeps it.
        case own(LinkItem, hub: String)
    }
    let place: Place
    let title: String
    /// A noodlet, which may run on this Mac instead.
    var noodlet = false
    /// A browser tab, whose page can be signed in to.
    var browser = false

    init(conversationID: UUID, attachmentID: UUID, title: String, noodlet: Bool = false, browser: Bool = false) {
        place = .card(conversationID: conversationID, attachmentID: attachmentID)
        self.title = title
        self.noodlet = noodlet
        self.browser = browser
    }

    init(_ item: LinkItem, hub: String, title: String) {
        place = .own(item, hub: hub)
        self.title = title
        if case .noodlet = item { noodlet = true }
        if case .browser = item { browser = true }
    }

    /// The conversation its card is in, which its annotations go to.
    var conversationID: UUID? { if case .card(let id, _) = place { id } else { nil } }
}

extension NoodleStore {
    /// The Hub that keeps `target`, and how that Hub knows it.
    func hub(of target: HubSurfaceTarget) throws -> (mirror: HubMirror, source: LinkSource) {
        switch target.place {
        case .card(let conversation, let attachment):
            if let mirror = hubMirror(forConversation: conversation) { return (mirror, try mirror.source(of: attachment, in: conversation)) }
        case .own(let item, let hub):
            if let mirror = mirror(withSpaceKey: hub) { return (mirror, .own(item)) }
        }
        throw LinkError("Join that Noodle Hub again to open this.")
    }
}

/// Live views open floating, in the same dark frame as previews, one panel per link. Escape
/// belongs to what is shown; the close button and ⌘W close the panel, which ends the view.
@MainActor final class HubSurfacePanels: NSObject, NSWindowDelegate {
    private var panels: [HubSurfaceTarget: NSPanel] = [:]
    private var runs: [HubSurfaceTarget: HubNoodletRun] = [:]
    private var annotations: [HubSurfaceTarget: ConversationAnnotationController] = [:]
    private var computers: [HubComputerPlace: Computer] = [:]

    /// A computer's panel, one however it is opened.
    @MainActor final class Computer {
        let panel: NSPanel
        let model: HubComputerModel
        let annotations = ConversationAnnotationController()
        fileprivate let control: HubComputerSwitch

        fileprivate init(panel: NSPanel, model: HubComputerModel) {
            self.panel = panel
            self.model = model
            control = HubComputerSwitch(model: model)
        }
    }

    func panel(for target: HubSurfaceTarget) -> NSPanel? { panels[target] }
    func annotations(for target: HubSurfaceTarget) -> ConversationAnnotationController? { annotations[target] }
    func computer(_ place: HubComputerPlace) -> Computer? { computers[place] }

    /// Opens a computer a Hub knows, from a card a bot shared or from the person's list, or brings its panel forward. A
    /// card shows its own live view there.
    func open(computer id: UUID, on mirror: HubMirror, title: String, card: HubSurfaceTarget? = nil, store: NoodleStore) {
        let place = HubComputerPlace(id, on: mirror)
        if let open = computers[place] {
            if let card {
                configure(open.annotations, for: card, kind: "Live View", store: store)
                open.model.show(card)
            }
            return open.panel.makeKeyAndOrderFront(nil)
        }
        let model = HubComputerModel(id, on: mirror, card: card)
        let title = mirror.computers.first { $0.id == id }?.name ?? title
        let panel = makePanel(title: title)
        panel.choosePart = { [weak model] number in
            guard let model, model.parts.count > 1, model.parts.indices.contains(number) else { return false }
            model.show(model.parts[number])
            return true
        }
        let open = Computer(panel: panel, model: model)
        if let card { configure(open.annotations, for: card, kind: "Live View", store: store) }
        let content = NSHostingView(rootView: HubComputerView(model: model).environment(store).preferredColorScheme(.dark))
        content.sizingOptions = []
        panel.contentView = AnnotationPreviewFrame(content: content, filename: title, kindLabel: "",
            closeHint: "Close Computer (⌘W)", closeLabel: "Close Computer", accessory: open.control)
        center(panel)
        computers[place] = open
        follow(open, at: place)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Keeps the header and what can be annotated with what the panel shows.
    private func follow(_ open: Computer, at place: HubComputerPlace) {
        guard computers[place] === open else { return }
        withObservationTracking {
            let model = open.model, part = model.part
            open.control.update()
            (open.panel.contentView as? AnnotationPreviewFrame)?.kindLabel = model.kindLabel
            // Only the live view is annotated, into the conversation its card is in.
            open.annotations.attach(to: part == .live && model.card != nil ? open.panel : nil)
        } onChange: { [weak self, weak open] in
            Task { @MainActor in
                if let self, let open { self.follow(open, at: place) }
            }
        }
    }

    /// Opens a live view, or a noodlet `at` the place the person asked for, if they did.
    func open(_ target: HubSurfaceTarget, store: NoodleStore, at place: NoodletManifest.Placement? = nil) {
        if let panel = panels[target] {
            if let place { runs[target]?.choose(place) }
            return panel.makeKeyAndOrderFront(nil)
        }
        let panel = makePanel(title: target.title)
        let annotations = ConversationAnnotationController()
        configure(annotations, for: target, kind: target.noodlet ? "Noodlet" : "Live View", store: store)
        if target.noodlet {
            let run = HubNoodletRun(target: target, requested: place)
            runs[target] = run
            let content = NSHostingView(rootView: HubNoodletView(run: run).environment(store).preferredColorScheme(.dark))
            content.sizingOptions = []
            panel.contentView = AnnotationPreviewFrame(content: content, filename: target.title, kindLabel: "Noodlet",
                closeHint: "Close Noodlet (⌘W)", closeLabel: "Close Noodlet", accessory: HubNoodletSwitch(run: run))
        } else {
            let signIn = target.browser ? (try? store.hub(of: target)).map { HubBrowserSignIn(source: $0.source, pairing: $0.mirror.pairing) } : nil
            let content = NSHostingView(rootView: HubSurfaceWindow(target: target, signIn: signIn).environment(store)
                .preferredColorScheme(.dark))
            content.sizingOptions = []
            var accessory: NSView?
            if let signIn {
                let button = NSHostingView(rootView: HubBrowserSignInButton(signIn: signIn))
                button.appearance = NSAppearance(named: .darkAqua)
                // It sits in the transparent title bar, whose safe area would push it below the header line.
                button.safeAreaRegions = []
                accessory = button
            }
            panel.contentView = AnnotationPreviewFrame(content: content, filename: target.title, kindLabel: "Live",
                closeHint: "Close Live View (⌘W)", closeLabel: "Close Live View", accessory: accessory)
        }
        center(panel)
        panels[target] = panel
        self.annotations[target] = annotations
        // Annotated into the conversation its card is in.
        if target.conversationID != nil { annotations.attach(to: panel) }
        panel.makeKeyAndOrderFront(nil)
    }

    func revokeShare(_ id: UUID, on mirror: HubMirror) {
        for (target, panel) in Array(panels) {
            guard case .own(.noodlet(let item), let key) = target.place, item == id,
                  mirror.pairing.hub?.key.spaceKey == key else { continue }
            panel.close()
        }
        if let person = mirror.pairing.status?.userID {
            if let hub = mirror.pairing.hub?.key.x963 {
                NoodletInternetConsent().revoke(.init(hub: hub, person: person, id: id))
            }
            NoodletGrants(person: person).revoke(id)
        }
        try? FileManager.default.removeItem(at: mirror.noodletCache.appendingPathComponent(id.uuidString.lowercased()))
    }

    private func makePanel(title: String) -> HubSurfacePanel {
        let panel = HubSurfacePanel(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.collectionBehavior = [.fullScreenAuxiliary, .fullScreenDisallowsTiling]
        panel.minSize = NSSize(width: 480, height: 340)
        panel.title = title
        panel.delegate = self
        return panel
    }

    private func configure(_ annotations: ConversationAnnotationController, for target: HubSurfaceTarget, kind: String, store: NoodleStore) {
        guard let conversation = target.conversationID else { return }
        annotations.configure(conversationID: conversation, title: target.title,
            kind: kind, save: { [weak store] note, content, source, raw in
                try store?.saveConversationAnnotation(note, content: content, source: source, sourceData: raw)
            })
    }

    private func center(_ panel: NSPanel) {
        let screen = NSApp.keyWindow?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        var frame = panel.frame
        frame.size.width = min(frame.width, screen.width)
        frame.size.height = min(frame.height, screen.height)
        frame.origin = NSPoint(x: screen.midX - frame.width / 2, y: screen.midY - frame.height / 2)
        panel.setFrame(frame, display: false)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPanel else { return }
        if let (place, open) = computers.first(where: { $0.value.panel === closing }) {
            computers[place] = nil
            open.annotations.attach(to: nil)
            open.model.close()
            closing.contentView = nil
            return
        }
        guard let target = panels.first(where: { $0.value === closing })?.key else { return }
        panels[target] = nil
        runs[target] = nil
        annotations[target]?.attach(to: nil)
        annotations[target] = nil
        // Dropping the content ends the view, so the bot may go on.
        closing.contentView = nil
    }
}

private final class HubSurfacePanel: NSPanel {
    /// Shows one of a computer's parts by its place in the header's switch, for ⌘1 to ⌘3; false when there is none.
    var choosePart: ((Int) -> Bool)?
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            if event.charactersIgnoringModifiers == "w" { close(); return true }
            if let number = event.charactersIgnoringModifiers.flatMap({ Int($0) }), choosePart?(number - 1) == true { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// A live view's two ways, and its end.
struct HubLiveStream {
    var frames: AsyncThrowingStream<Data, Error>
    var send: @MainActor (Data) -> Void
    var close: @MainActor () -> Void

    init(frames: AsyncThrowingStream<Data, Error>, send: @escaping @MainActor (Data) -> Void, close: @escaping @MainActor () -> Void) {
        self.frames = frames
        self.send = send
        self.close = close
    }

    init(_ channel: LinkChannel) {
        self.init(frames: channel.frames, send: { channel.send($0) }, close: { channel.cancel() })
    }
}

/// Shows what a link points at on the Hub's Mac as live video, and passes on what the person
/// does over the same channel. Closing its panel ends it, and the bot may go on.
struct HubSurfaceWindow: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.playGame) private var playGame
    let open: @MainActor (NoodleStore) async throws -> HubLiveStream
    /// Signing in to a browser's page, which the header's button starts.
    var signIn: HubBrowserSignIn?
    @State private var streamID: UUID?
    @State private var feed = SurfaceFeed()
    @State private var channel: HubLiveStream?
    @State private var showing = false
    @State private var failure: String?
    /// The keys a game declared, for a controller in hand to play.
    @State private var controls: Gamepad?
    @State private var notice: SurfaceNotice?

    init(open: @escaping @MainActor (NoodleStore) async throws -> HubLiveStream) { self.open = open }

    init(target: HubSurfaceTarget, signIn: HubBrowserSignIn? = nil) {
        self.signIn = signIn
        open = { store in
            let hub = try store.hub(of: target)
            return HubLiveStream(try await hub.mirror.pairing.open(hub.source))
        }
    }

    var body: some View {
        ZStack {
            SurfaceView(feed: feed) { control in channel?.send(LinkSurface.control(control)) }
            if !showing {
                if let failure { Text(failure).foregroundStyle(.secondary).padding() }
                else { ProgressView() }
            }
        }
        .overlay(alignment: .topTrailing) { SurfaceNoticeView(showing ? notice : nil) }
        .background(.black)
        .background(ControllerInput(controls: controls, loading: !showing) { change in
            channel?.send(LinkSurface.control(.input(.hold(key: change.key, pressed: change.pressed))))
        })
        .sheet(isPresented: Binding(get: { signIn?.form != nil }, set: { if !$0 { signIn?.form = nil } })) {
            if let signIn, let form = signIn.form {
                HubBrowserSignInSheet(form: form) { try await signIn.fill($0, form: form) }
            }
        }
        .alert("Can't Sign In", isPresented: Binding(get: { signIn?.problem != nil }, set: { if !$0 { signIn?.problem = nil } })) {
            Button("OK") {}
        } message: { Text(signIn?.problem ?? "") }
        .onChange(of: showing) { signIn?.showing = showing }
        .alert("Can’t Paste", isPresented: Binding(get: { feed.paste.problem != nil }, set: { if !$0 { feed.paste.problem = nil } })) {
            Button("OK") {}
        } message: { Text(feed.paste.problem ?? "") }
        .task { await follow() }
        .onDisappear { streamID = nil; feed.paste.disconnect(); channel?.close() }
    }

    private func follow() async {
        defer { if !Task.isCancelled { playGame?.finish(failure) } }
        let id = UUID()
        streamID = id
        feed.paste.disconnect()
        showing = false
        defer {
            if streamID == id {
                feed.paste.disconnect()
                channel = nil
            }
        }
        feed.resetPicture()
        feed.onFirstPicture = { showing = true }
        do {
            let channel = try await open(store)
            defer { channel.close() }
            guard !Task.isCancelled, streamID == id else { return }
            self.channel = channel
            for try await frame in channel.frames {
                guard !Task.isCancelled, streamID == id else { return }
                switch LinkSurface.message(frame) {
                case .paste(let reply)?: feed.paste.receive(reply)
                case .packets(let packets)?: feed.receive(packets)
                case .failed(let reason)?: failure = reason; showing = false; return
                case .controls(let gamepad)?: controls = gamepad
                case .notice(let next)?: notice = next
                default: break
                }
            }
            guard streamID == id else { return }
            failure = LinkSurface.ending(reason: failure, showing: showing)
        } catch {
            guard streamID == id else { return }
            failure = error.localizedDescription
        }
    }
}

/// Where a Hub's noodlet in a panel runs: on this Mac, or watched live from the Hub, where the person
/// last chose or its bot suggested. A Hub from before Macs ran its noodlets always shows them live.
@MainActor @Observable final class HubNoodletRun {
    let target: HubSurfaceTarget
    private(set) var readied: (session: LinkNoodletSession, noodlet: LinkNoodlet, manifest: NoodletManifest)?
    private(set) var sharedID: UUID?
    private(set) var internet: NoodletInternetProvenance = .unresolved
    private(set) var place: NoodletManifest.Placement?
    private(set) var failure: String?
    /// Where the person asked for it from its card's menu, until it is readied.
    private var requested: NoodletManifest.Placement?
    /// Whether the Hub lets the person run noodlets on it.
    private var hubRuns = true
    @ObservationIgnored private let places: NoodletPlaces

    init(target: HubSurfaceTarget, requested: NoodletManifest.Placement? = nil, places: NoodletPlaces = NoodletPlaces()) {
        self.target = target
        self.requested = requested
        self.places = places
    }

    func ready(in store: NoodleStore) async {
        do {
            let hub = try store.hub(of: target)
            if case .own(.noodlet(let id)) = hub.source, hub.mirror.library.share(of: id) != nil { sharedID = id }
            let session = try await hub.mirror.pairing.openNoodlet(hub.source)
            let grant = await session.noodlet
            let id = grant.noodletID
            if case .own(.noodlet(let expected)) = hub.source, id != expected {
                throw LinkError("This noodlet changed. Try again.")
            }
            if grant.shareOwnerID != nil, hub.mirror.library.share(of: id) == nil {
                try? await hub.mirror.library.refresh()
            }
            try Task.checkCancellation()
            internet = hub.mirror.library.internetProvenance(for: id, source: hub.source, grant: grant)
            if hub.mirror.library.share(of: id) != nil { sharedID = id }
            if let sharedID, hub.mirror.library.share(of: sharedID) == nil { throw LinkError("Access to this noodlet ended.") }
            let canStream = sharedID == nil && grant.shareOwnerID == nil && internet == .unrestricted
            try await use(session, hubRuns: canStream && hub.mirror.pairing.status?.streamsNoodlets != false)
        } catch let error as LinkError where error.message == LinkProtocol.unknownRequest && sharedID == nil {
            place = .hub
        } catch {
            failure = error.localizedDescription
        }
    }

    func use(_ session: LinkNoodletSession, hubRuns: Bool = true) async throws {
        self.hubRuns = hubRuns
        let noodlet = await session.noodlet
        let manifest = try JSONDecoder().decode(NoodletManifest.self, from: noodlet.manifest)
        readied = (session, noodlet, manifest)
        if let requested { places.choose(requested, for: noodlet.noodletID) }
        place = manifest.placement(chosen: places.chosen(noodlet.noodletID), hubRuns: hubRuns)
    }

    /// The other place it can run, if any.
    var otherPlace: NoodletManifest.Placement? {
        guard let readied, readied.manifest.streams, hubRuns, let place else { return nil }
        return place == .hub ? .device : .hub
    }

    /// Runs it at `next` from now on, as far as it can run there.
    func choose(_ next: NoodletManifest.Placement) {
        guard let readied else { return requested = next }
        places.choose(next, for: readied.noodlet.noodletID)
        place = readied.manifest.placement(chosen: next, hubRuns: hubRuns)
    }
}

/// This Mac | Hub, in a noodlet's header, when it can run on either.
final class HubNoodletSwitch: PreviewHeaderSwitch {
    private let run: HubNoodletRun

    init(run: HubNoodletRun) {
        self.run = run
        super.init(labels: ["This Mac", "Hub"], selected: -1)
        setAccessibilityLabel("Run on")
        follow()
    }

    required init?(coder: NSCoder) { nil }

    /// Shows where it runs, also when that is chosen from its card's menu.
    private func follow() {
        withObservationTracking {
            isHidden = run.otherPlace == nil
            selectedSegment = run.place == .hub ? 1 : 0
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    override func choose(_ segment: Int) { run.choose(segment == 1 ? .hub : .device) }
}

struct HubNoodletView: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.playGame) private var playGame
    let run: HubNoodletRun

    var body: some View {
        switch run.place {
        case .hub?: HubSurfaceWindow(target: run.target)
        case .device?:
            if let readied = run.readied {
                HubNoodletPage(mirror: (try? store.hub(of: run.target))?.mirror,
                               session: readied.session, noodlet: readied.noodlet, sharedID: run.sharedID,
                               internet: run.internet, name: readied.manifest.title).id(readied.noodlet.grant)
            }
        case nil:
            Group {
                if let failure = run.failure { Text(failure).foregroundStyle(.secondary).padding() } else { NoodletLoadingView(.preparing) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .background { if playGame != nil { ControllerInput(controls: nil, loading: true) { _ in } } }
            .task {
                await run.ready(in: store)
                if !Task.isCancelled, let failure = run.failure { playGame?.finish(failure) }
            }
        }
    }
}

/// A Hub's noodlet run on this Mac. Its files come from the Hub once for each revision; its data
/// and secrets stay there, each call going back.
struct HubNoodletPage: View {
    @Environment(\.playGame) private var playGame
    let mirror: HubMirror?
    let session: LinkNoodletSession
    let noodlet: LinkNoodlet
    var sharedID: UUID?
    let internet: NoodletInternetProvenance
    let name: String
    @State private var prompt = HubInternetPrompt()
    @State private var generation = UUID()
    @State private var ended = false
    private var revoked: Bool {
        if case let .received(hub, person) = internet,
           mirror?.pairing.hub?.key.x963 != hub || mirror?.pairing.status?.userID != person { return true }
        guard let sharedID else { return false }
        return mirror?.library.share(of: sharedID) == nil
    }
    @State private var page: NoodletPage?
    @State private var host: NoodletDeviceHost?
    @State private var failure: String?
    @State private var arrival: NoodletArrival?
    /// Whether the page has drawn and the loading screen over it has gone.
    @State private var revealed = false
    @State private var controls: Gamepad?

    /// The colour the noodlet asks for until its page paints, from what the Hub sent.
    private var manifestBackground: Color? {
        (try? JSONDecoder().decode(NoodletManifest.self, from: noodlet.manifest))?.backgroundColor
            .flatMap(NoodletPage.colour).map(Color.init)
    }

    private static let log = ProductLog(.app, .noodlets)

    var body: some View {
        let token = generation
        ZStack {
            if let page { NoodletPageView(page) }
            // Over the page until it first draws, then fading away to show it.
            ZStack {
                manifestBackground ?? .black
                if let failure { Text(failure).foregroundStyle(.secondary).padding() } else {
                    NoodletLoadingView(page != nil ? .starting : arrival.map(NoodletLoadingView.Stage.arriving) ?? .starting)
                }
            }
            .opacity(revealed ? 0 : 1)
            .allowsHitTesting(!revealed)
        }
        .onChange(of: page?.activity.drawn == true) { _, drawn in
            withAnimation(.easeOut(duration: 0.5)) { revealed = drawn }
        }
        .overlay(alignment: .topTrailing) { SurfaceNoticeView(revealed ? page?.activity.notice : nil) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(manifestBackground ?? .black)
        .background(ControllerInput(controls: controls, loading: !revealed, onKey: press))
        .onChange(of: failure) { if let failure { playGame?.finish(failure) } }
        .sheet(isPresented: Binding(get: { prompt.title != nil }, set: { if !$0 { prompt.resolve(nil) } })) {
            HubInternetQuestion(prompt: prompt)
        }
        .task(id: token) { if !ended { await start(token) } }
        .onChange(of: revoked, initial: true) { _, revoked in
            if revoked { stop("Access to this noodlet ended.") }
        }
        .onReceive(NotificationCenter.default.publisher(for: NoodletInternetConsent.changed)) { notice in
            if HubInternetPrompt.endsOpening(notice, provenance: internet, id: noodlet.noodletID) {
                stop("Internet access changed. Close this window and open the noodlet again.")
            }
        }
        .onDisappear { stop(nil) }
    }

    private func stop(_ reason: String?, restart: Bool = false) {
        ended = !restart
        generation = UUID()
        prompt.cancel()
        page?.failed = nil
        page?.stop()
        page = nil
        host = nil
        revealed = false
        controls = nil
        failure = reason
    }

    private func start(_ token: UUID) async {
        guard let mirror else { return failure = "Join that Noodle Hub again to open this." }
        do {
            guard token == generation, !revoked else { return }
            let session = session
            let root = try await NoodletCache(root: mirror.noodletCache).package(
                noodlet.noodletID, revision: noodlet.revision,
                progress: { next in Task { @MainActor in arrival = next } }
            ) { try await session.archive(from: $0) }
            if revoked { try? FileManager.default.removeItem(at: root); return }
            try Task.checkCancellation()
            let store = RemoteNoodletStore(supportsPersonalStore: await session.noodlet.personalStore == true,
                                           send: { try await session.call(id: $0, offset: $1, total: $2, data: $3) },
                                           renew: { try await session.renew(after: $0) })
            guard token == generation, !revoked, !Task.isCancelled else { return }
            let shared = sharedID != nil || noodlet.shareOwnerID != nil
            let grants = NoodletGrants(person: shared ? mirror.pairing.status?.userID : nil)
            let policy = prompt.access(internet, id: noodlet.noodletID, name: name,
                                       sender: mirror.library.share(of: noodlet.noodletID)?.ownerName,
                                       consent: NoodletInternetConsent()) {
                // A blocked request is discarded. Only an explicit Allow starts a fresh page.
                guard generation == token, !revoked else { return }
                stop(nil, restart: true)
            }
            let (page, host) = try await NoodletDeviceHost.page(
                noodlet.noodletID, from: root, store: store,
                grants: grants, internet: policy,
                log: { Self.log.notice("\($0, privacy: .public): \($1, privacy: .private)") }, ask: NoodletDeviceHost.ask)
            if revoked || Task.isCancelled || generation != token {
                page.stop()
                if revoked { grants.revoke(noodlet.noodletID) }
                return
            }
            self.host = host
            page.failed = { if generation == token { stop($0) } }
            self.page = page
            controls = page.manifest.controls
            let changes = mirror.pairing.noodletChanges(for: noodlet.noodletID, excluding: session.pageID)
            try await page.load()
            if generation == token && !Task.isCancelled { page.followData(changes) }
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            stop(error.localizedDescription)
            if sharedID != nil, !Task.isCancelled { try? await mirror.library.refresh() }
        }
    }

    /// A key the controller holds or lets go, as the key events a keyboard gives the page.
    private func press(_ change: GamepadKeyChange) {
        guard let page, let script = PageKeys.script(for: .hold(key: change.key, pressed: change.pressed)) else { return }
        Task { _ = try? await page.evaluate(script) }
    }
}

/// Plays the keys a game declared from a controller in hand while its panel is in front. The
/// Mac's keyboard has the same keys, so nothing goes on the screen.
private struct ControllerInput: NSViewRepresentable {
    @Environment(\.playGame) private var playGame
    let controls: Gamepad?
    let loading: Bool
    let onKey: (GamepadKeyChange) -> Void

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        if let playGame {
            probe.gamepad.onView = { [weak playGame] in playGame?.finish(nil) }
            Task { @MainActor in playGame.pad = probe.gamepad }
        }
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.onKey = onKey
        probe.controls = controls ?? (playGame == nil ? nil : Gamepad())
        if let playGame, loading {
            probe.gamepad.menu = { [weak playGame] input in
                if input == .back { playGame?.finish(nil) }
            }
        } else if probe.gamepad.menu != nil {
            probe.gamepad.menu = nil
        }
    }

    static func dismantleNSView(_ probe: Probe, coordinator: ()) { probe.gamepad.detach() }

    final class Probe: NSView {
        let gamepad = HardwareGamepad()
        var onKey: (GamepadKeyChange) -> Void = { _ in }
        var controls: Gamepad? {
            didSet { if controls != oldValue { follow() } }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            follow()
        }

        private func follow() {
            guard let controls, let window else { return gamepad.detach() }
            if let play = window as? PlayWindow { play.gamePad = gamepad }
            gamepad.attach(controls, in: window) { [weak self] in self?.onKey($0) }
        }
    }
}
