// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFAudio
import HubLink
import NoodletRuntime
import ProductIdentity
import Surface
import SwiftUI
import WebKit

/// Whether noodlets and their on-screen controls tap back; off until the person turns it on.
enum ScreenControlHaptics {
    static let key = "screenControlHaptics"
}

/// A noodlet opened from a conversation or the Library, which the controller's View button can swap for another
/// of those beside it while it plays on the TV, without closing.
struct NoodletPlayer: View {
    let chats: HubChats
    /// The conversation's noodlets, newest first, or the Library's.
    let choices: [LiveItem]
    @State var playing: LiveItem
    /// Where the person asked to open the first one, if they did.
    @State var requested: NoodletManifest.Placement?
    /// One of them with its picture and name, as its card shows them.
    let fetch: (LiveItem) async -> LiveItem
    @Environment(\.floatingPlayer) private var player
    @State private var fetched: [LinkSource: LiveItem] = [:]

    var body: some View {
        NoodletScreen(chats: chats, item: fetched[playing.id] ?? playing, requested: requested)
            .id(playing.id)
            .environment(\.noodletMenu, {
                NoodletMenu(choices: Self.shown(choices, fetched: fetched), current: playing.id) { next in
                    requested = nil
                    playing = next
                    player?.changed(to: next, on: chats)
                }
            })
            .task {
                // Use the switcher's existing picture lookup for the open game first.
                if fetched[playing.id] == nil, let current = choices.first(where: { $0.id == playing.id }) {
                    fetched[current.id] = await fetch(current)
                }
                for choice in choices where fetched[choice.id] == nil {
                    fetched[choice.id] = await fetch(choice)
                }
            }
    }

    /// Shared links carry no card, so each shows as fetched once it is.
    static func shown(_ choices: [LiveItem], fetched: [LinkSource: LiveItem]) -> [LiveItem] {
        choices.map { fetched[$0.id] ?? $0 }
    }

    /// Controller presses are not touches, so iOS would dim and lock the phone mid-game; nor is
    /// waiting for a noodlet to download, which locking would stop.
    static func keepsAwake(onTV: Bool, controllerConnected: Bool, loading: Bool = false) -> Bool { onTV || controllerConnected || loading }
}

extension Gamepad {
    /// Games and TV playback still need keys a small controller cannot accommodate.
    func touchControls(visible: Bool, isGame: Bool, onTV: Bool, controller: GamepadController?) -> Gamepad? {
        guard visible || onTV else { return nil }
        guard let controller else { return self }
        return isGame || onTV ? onScreen(with: controller) : nil
    }
}

/// Keep one preference when moving between this device and the Hub. Older Hubs
/// may supply only a card, with neither a manifest nor a library ID.
struct NoodletControlChoice<Content: View>: View {
    @AppStorage private var visible: Bool
    let content: (Binding<Bool>) -> Content

    init(id: UUID, category: String?, @ViewBuilder content: @escaping (Binding<Bool>) -> Content) {
        // Only consulted when controls exist. An uncategorised controller title is a game in Play.
        let game = Gamepad.isGame(category: category, hasControls: true)
        _visible = AppStorage(wrappedValue: game, "noodletControls." + id.uuidString.lowercased())
        self.content = content
    }

    var body: some View { content($visible) }
}

/// A noodlet a bot shared or one of the person's own: run on this phone, or watched live from the Hub, where the person last
/// chose or its bot suggested. A Hub from before phones ran noodlets always shows it live.
struct NoodletScreen: View {
    let chats: HubChats
    let item: LiveItem
    /// Where the person asked to open it from its card's menu, remembered for next time.
    var requested: NoodletManifest.Placement?
    var places = NoodletPlaces()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeNoodlet) private var closeNoodlet
    @State private var readied: NoodletOpening?
    @State private var place: NoodletManifest.Placement?
    @State private var mayStreamOpening = false
    @State private var openingAccount: PhoneInternetAccount?
    @State private var failure: String?

    private var streamOnly: Bool { item.streamsOnly(in: chats.library) }

    private var shared: Bool { item.cacheHint.flatMap { chats.library.share(of: $0) } != nil }

    private var manifest: NoodletManifest? {
        if let readied { return readied.manifest }
        guard let id = item.cacheHint, let record = chats.library.noodlets.first(where: { $0.id == id }) else { return nil }
        return try? JSONDecoder().decode(NoodletManifest.self, from: record.manifest)
    }

    private var controlID: UUID? {
        if let id = readied?.id ?? item.cacheHint { return id }
        if case .card(_, let attachment) = item.source { return attachment }
        return nil
    }

    var body: some View {
        if let controlID, streamOnly || place != nil {
            let manifest = manifest
            NoodletControlChoice(id: controlID, category: manifest?.category) { controls in
                screen(controls, gameManifest: manifest?.isGame)
            }
        } else {
            screen(.constant(true), gameManifest: nil)
        }
    }

    @ViewBuilder private func screen(_ controls: Binding<Bool>, gameManifest: Bool?) -> some View {
        switch streamOnly ? .hub : place {
        case .hub?:
            if chats.pairing.isUnreachable {
                NavigationStack {
                    ContentUnavailableView {
                        Label(streamOnly ? "Pion Unreachable" : "Hub Unreachable", systemImage: "wifi.slash")
                    } description: {
                        Text(streamOnly ? LiveItem.needsPion : "Running this noodlet on the Hub needs a connection.")
                    } actions: {
                        if !streamOnly, readied?.installed != nil { Button("Run on This Device") { choose(.device) } }
                    }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done", action: close).modifier(PlayerActions()) } }
                }
            } else {
                LiveSurfaceScreen(chats: chats, item: item,
                                  runHere: streamOnly ? nil : readied.map { _ in { choose(.device) } },
                                  gameManifest: gameManifest, showsControls: controls)
            }
        case .device?:
            if let readied, let openingAccount {
                NoodletDeviceScreen(chats: chats, item: item, opening: readied, account: openingAccount, showsControls: controls,
                                    runOnHub: mayStreamOpening && !shared && readied.manifest.streams && chats.streamsNoodlets ? { choose(.hub) } : nil)
                    .onChange(of: chats.offersNoodlets && chats.library.noodlets.contains { $0.id == readied.id }) { _, available in
                        if !available { close() }
                    }
            }
        case nil:
            NavigationStack {
                NoodletLaunchView(launch: NoodletLaunch(arrival: nil, failure: failure)) {
                    LaunchBackdrop(library: chats.library, item: item, isGame: false, background: Color(.systemBackground))
                } actions: {}
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done", action: close).modifier(PlayerActions()) } }
            }
            .task { await ready() }
        }
    }

    /// Back to where it was opened from: the conversation, or the console's shelves.
    private func close() { if let closeNoodlet { closeNoodlet() } else { dismiss() } }

    private func ready() async {
        guard !streamOnly else { return }
        let directShare = shared
        let account = PhoneInternetAccount(chats)
        do {
            let cache = NoodletCache(root: chats.noodletCache)
            let pairing = chats.pairing, source = item.source
            let listed = item.cacheHint.flatMap { id in
                chats.offersNoodlets && chats.library.noodlets.contains(where: { $0.id == id }) ? id : nil
            }
            let opening = try await NoodletOpening.ready(cache: cache, listed: listed) {
                try await pairing.openNoodlet(source)
            }
            try Task.checkCancellation()
            if opening.installed != nil || directShare, !chats.library.noodlets.contains(where: { $0.id == opening.id }) {
                throw AppletError("This noodlet is no longer available.")
            }
            let grant = await opening.openingGrant
            try Task.checkCancellation()
            guard account == PhoneInternetAccount(chats) else { close(); return }
            openingAccount = account
            let origin = chats.library.internetProvenance(for: opening.id, source: source, grant: grant)
            mayStreamOpening = origin == .unrestricted && grant?.shareOwnerID == nil
                && chats.library.share(of: opening.id) == nil && !directShare
            readied = opening
            if let requested { places.choose(requested, for: opening.id) }
            place = opening.manifest.placement(chosen: places.chosen(opening.id), hubRuns: mayStreamOpening && chats.streamsNoodlets)
        } catch let error as LinkError where !directShare && error.message == LinkProtocol.unknownRequest {
            place = .hub
        } catch {
            if directShare, !Task.isCancelled { try? await chats.refreshNoodlets(force: true) }
            failure = error.localizedDescription
        }
    }

    private func choose(_ next: NoodletManifest.Placement) {
        if let readied { places.choose(next, for: readied.id) }
        place = next
    }
}

/// Both displays follow the same page. A page can exist before it has drawn anything.
enum NoodletLaunch: Equatable {
    case loading(NoodletLoadingView.Stage)
    case failed(String)
    case playing

    init(arrival: NoodletArrival?, packageReady: Bool = false, drawn: Bool? = nil, failure: String? = nil) {
        if let failure { self = .failed(failure) }
        else if drawn == true { self = .playing }
        else if drawn != nil || packageReady { self = .loading(.starting) }
        else { self = .loading(arrival.map(NoodletLoadingView.Stage.arriving) ?? .preparing) }
    }
}

struct NoodletLaunchView<Preview: View, Actions: View>: View {
    let launch: NoodletLaunch
    /// The TV has no navigation bar and is read from further away.
    var tvTitle: String?
    @ViewBuilder var preview: () -> Preview
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ZStack {
            Color.clear
            if launch != .playing {
                preview().transition(.opacity)
                GeometryReader { proxy in
                    let scale = tvTitle == nil ? 1 : max(1, min(proxy.size.width / 720, proxy.size.height / 400))
                    VStack(spacing: 0) {
                        if let tvTitle {
                            Text(tvTitle).font(.largeTitle.bold())
                                .lineLimit(2).minimumScaleFactor(0.6)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                                .shadow(color: .black, radius: 6)
                        }
                        switch launch {
                        case .loading(let stage):
                            NoodletLoadingView(stage)
                            actions()
                        case .failed(let message):
                            Text(message).multilineTextAlignment(.center)
                                .padding(20)
                                .background(.regularMaterial, in: .rect(cornerRadius: 16))
                                .padding()
                            actions()
                        case .playing: EmptyView()
                        }
                    }
                    .frame(width: proxy.size.width * 0.9 / scale)
                    .scaleEffect(scale)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(launch != .playing)
        .animation(.easeOut(duration: 0.5), value: launch == .playing)
    }
}

/// A noodlet's page run on this phone. Its files come from the Hub once for each revision; its
/// data and secrets stay there, each call going back.
struct NoodletDeviceScreen: View {
    let chats: HubChats
    let item: LiveItem
    let opening: NoodletOpening
    let account: PhoneInternetAccount
    @Binding var showsControls: Bool
    private var manifest: NoodletManifest { opening.manifest }
    private var title: String { manifest.title }
    /// For a noodlet the Hub may stream, switches to watching it there.
    let runOnHub: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeNoodlet) private var closeNoodlet
    @Environment(\.verticalSizeClass) private var verticalSize
    @AppStorage(ScreenControlHaptics.key) private var haptics = false
    @Environment(\.floatingPlayer) private var player
    @Environment(\.floatingSession) private var owner
    private var small: Bool { player?.small == true }
    private var separate: Bool { player?.separate == true }
    @State private var lease: NoodletDownload.Lease?
    @State private var page: NoodletPage?
    @State private var host: NoodletDeviceHost?
    @State private var failure: String?
    @State private var arrival: NoodletArrival?
    @State private var download: Task<Void, Never>?
    @State private var packageReady = false
    @State private var attempt = 0
    @State private var internet = PhoneInternetPrompt()
    @State private var pageStopped = false
    @State private var reloading = false
    /// Shown for a few seconds once the new revision is in while the previous one plays.
    @State private var newVersionReady = false
    @State private var personalReady = false
    private var launch: NoodletLaunch {
        NoodletLaunch(arrival: arrival, packageReady: packageReady,
                      drawn: page?.activity.drawn, failure: failure)
    }
    private var revealed: Bool { launch == .playing }
    private var preview: LaunchBackdrop {
        LaunchBackdrop(library: chats.library, item: item, isGame: manifest.isGame, background: backdrop)
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var performanceFrames = NoodletFrames()
    @State private var feedback = PlayerFeedback()
    @State private var hardware = HardwareGamepad()
    /// A game brought back from the TV to the phone.
    @State private var onPhone = false
    /// A game reading controllers through the Gamepad API, whose buttons then no longer press its keys too.
    @State private var readsControllers = false
    @State private var tvAvailable = false
    @State private var connectingTV = false
    @State private var gameMenu = GameMenu()
    @State private var lender = GamepadLender()
    @Environment(\.noodletMenu) private var noodletMenu
    /// What the noodlet declares, while the person is asked about it.
    @State private var asking: (manifest: NoodletManifest, answer: CheckedContinuation<Bool, Never>)?

    private static let log = ProductLog(.mobile, .noodlets)

    /// Sideways, or for a noodlet that asks for the whole screen, the page gets it and the
    /// buttons float over its corners.
    private var fullScreen: Bool { verticalSize == .compact || manifest.display == .fullscreen || onTV }

    private var gameWindow = PlayerWindowAction()
    private var placement = NoodletButtonPreferences()
    private var strip: Bool { !manifest.isGame && !onTV }
    private var abovePage: Bool { !strip && placement.above }
    private var noticeOffset: CGFloat { strip || abovePage ? 0 : barHeight }
    @State private var barHeight: CGFloat = 44

    /// A game plays on a connected TV, and the phone is its controller.
    private var showingTV: Bool { !small && !separate && ExternalScreen.plays(manifest.controls, available: tvAvailable, onPhone: onPhone) }
    private var onTV: Bool { page != nil && showingTV }

    /// A page laid out for a desktop window gets the desktop site, as in Safari, unless it presents
    /// itself as an app, which fits the phone's view.
    static func contentMode(for manifest: NoodletManifest) -> WKWebpagePreferences.ContentMode {
        (manifest.layout ?? .desktop) == .desktop && manifest.display?.fitsView != true ? .desktop : .mobile
    }

    /// `readsControllers` is called once the page asks for controllers through the Gamepad API.
    static func configure(_ configuration: WKWebViewConfiguration, for manifest: NoodletManifest, readsControllers: @escaping () -> Void = {}) {
        configuration.defaultWebpagePreferences.preferredContentMode = contentMode(for: manifest)
        if manifest.pausesWhenSmall {
            let clock = "(() => { const synthetic = false, clockOnly = true;\n\(NoodletBridge.pageScript("Animation"))\n})();"
            configuration.userContentController.addUserScript(WKUserScript(
                source: clock, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // A game played from the on-screen controls never has its page tapped, which iOS otherwise
        // waits for before letting it make a sound.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // WebKit gives Web Audio a category that Silent Mode mutes; playback is heard either way,
        // as a video app is.
        configuration.userContentController.addUserScript(WKUserScript(
            source: "if (navigator.audioSession) navigator.audioSession.type = 'playback';",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if manifest.controls != nil {
            configuration.userContentController.addUserScript(WKUserScript(
                source: renderScript(consoleSize(onTV: false)), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        configuration.userContentController.add(ControllerReader(found: readsControllers), contentWorld: .page, name: ControllerReader.name)
        configuration.userContentController.addUserScript(WKUserScript(
            source: ControllerReader.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// The most pixels a game draws, as a games console does: handheld on a phone, docked on an
    /// iPad or a TV. The view scales it up to fill, as a TV does a console's.
    static func consoleSize(onTV: Bool) -> (long: Int, short: Int) {
        onTV || UIDevice.current.userInterfaceIdiom == .pad ? (1920, 1080) : (1280, 720)
    }

    /// Tells the page the size it may draw at now that it moved to or from the TV.
    static func renderSize(onTV: Bool) -> String {
        let size = consoleSize(onTV: onTV)
        return "window.__noodleRenderSize?.(\(size.long), \(size.short));"
    }

    /// A game sizes its canvas by devicePixelRatio, which on a phone's screen is more than its GPU
    /// keeps up with in 3D; the ratio it reads keeps the page within the console's size.
    private static func renderScript(_ size: (long: Int, short: Int)) -> String {
        """
        (() => {
          const own = Object.getOwnPropertyDescriptor(window, 'devicePixelRatio') ?? Object.getOwnPropertyDescriptor(Window.prototype, 'devicePixelRatio');
          const screenRatio = () => own.get.call(window);
          let most = [\(size.long), \(size.short)];
          Object.defineProperty(window, 'devicePixelRatio', { configurable: true, enumerable: true, get: () => {
            const long = Math.max(innerWidth, innerHeight), short = Math.min(innerWidth, innerHeight);
            return long && short ? Math.min(screenRatio(), most[0] / long, most[1] / short) : screenRatio();
          } });
          Object.defineProperty(window, '__noodleRenderSize', { value: (long, short) => {
            most = [long, short];
            dispatchEvent(new Event('resize'));
          } });
        })();
        """
    }

    /// The colour the noodlet asks for until its page paints its own.
    private var backdrop: Color { manifest.backgroundColor.flatMap(NoodletPage.colour).map(Color.init) ?? Color(.systemBackground) }

    private var screenControls: Gamepad? {
        manifest.controls?.touchControls(visible: showsControls, isGame: manifest.isGame, onTV: onTV, controller: hardware.controller)
    }

    private func noodletOptions() -> [NoodletOption] {
        var options = NoodletOption.play(hasControls: manifest.controls != nil, controller: hardware.hasController,
                                      controls: $showsControls, onTV: onTV, available: tvAvailable,
                                      onPhone: $onPhone, connecting: $connectingTV)
        if !onTV { options.insert(NoodletOption("Keyboard", "keyboard") { host?.toggleKeyboard() }, at: 0) }
        if let runOnHub { options.append(NoodletOption("Run on Hub", "play.display", action: runOnHub)) }
        if !onTV, let window = gameWindow.option { options.append(window) }
        return options
    }

    var body: some View {
        let state = launch
        NavigationStack {
            ZStack {
                if onTV {
                    Color.black.ignoresSafeArea()
                    if screenControls == nil && gameMenu.selected == nil { ConnectedControllersView() }
                } else if let page, !separate {
                    MovableView(view: page.web)
                        .ignoresSafeArea(edges: strip || abovePage ? .bottom : .all)
                }
                if page != nil, !small {
                    PlayerControls(controls: screenControls, menu: gameMenu, onTV: onTV, haptics: haptics) { change in
                        feedback.touched()
                        press(change)
                    }
                }
                if !onTV { GameMenuOverlay(gameMenu: gameMenu, onTV: false).ignoresSafeArea() }
                NoodletLaunchView(launch: state) {
                    preview
                } actions: {
                    if failure != nil {
                        Button(pageStopped ? "Restart" : "Try Again") {
                            pageStopped = false
                            download?.cancel()
                            arrival = nil
                            failure = nil
                            readsControllers = false
                            packageReady = false
                            newVersionReady = false
                            attempt += 1
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            // The whole screen even while loading, so the buttons over it start in its corners.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Under the buttons that float over the top corners of a full-screen page.
            .overlay(alignment: .topTrailing) { SurfaceNoticeView(onTV || !revealed ? nil : page?.activity.notice).padding(.top, noticeOffset) }
            .overlay(alignment: .top) {
                if let notice = chats.saveNotice(opening.id), !onTV {
                    newVersionNotice { Label(notice, systemImage: "icloud.slash") }
                } else if personalReady && !onTV {
                    newVersionNotice { Label("Reopen to use personal saves", systemImage: "person.crop.circle") }
                } else if newVersionReady && !onTV {
                    newVersionNotice { Label("New version ready for next time", systemImage: "checkmark.circle.fill") }
                }
            }
            .animation(.default, value: newVersionReady)
            .modifier(NoodletButtonsOverlay(mode: strip ? placement.stripSelection : placement.selection, visible: !small && !separate,
                                         playing: feedbackVisibility.inFront && failure == nil && !pageStopped &&
                                            !reloading && page?.activity.notice == nil,
                                         onTV: onTV, controller: hardware.hasController, title: title,
                                         height: $barHeight, close: close, options: noodletOptions, strip: strip))
            .noodletStripColor(web: strip && !separate ? page?.web : nil, fallback: backdrop)
            .onChange(of: strip, initial: true) { _, active in
                if player?.owns(owner) == true { player?.usesNoodletStrip = active }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(abovePage && !small ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if abovePage && !small {
                    NoodletToolbar(mode: placement.selection, close: close, options: noodletOptions())
                }
            }
            .statusBarHidden((strip || fullScreen || manifest.isGame) && !abovePage && !small && !separate)
        }
        .background(backdrop)
        .alert(asking.map { NoodletGrants.question($0.manifest) } ?? "", isPresented: .constant(asking != nil)) {
            Button("Allow") { answer(true) }
            Button("Don’t Allow", role: .cancel) { answer(false) }
        }
        .alert(internet.question, isPresented: Binding(get: { internet.presented }, set: { visible in
            if !visible { internet.dismissIfUnanswered() }
        })) {
            Button(NoodletInternetConsent.restrictedLabel) { internet.answer(.offline) }.keyboardShortcut(.defaultAction)
            Button("Allow") { internet.answer(.allow) }
        } message: {
            Text(NoodletInternetConsent.warning)
        }
        .onChange(of: PhoneInternetAccount(chats), initial: true) { _, current in
            if current != account {
                answer(false)
                download?.cancel()
                internet.cancel()
                page?.stop()
                close()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NoodletInternetConsent.changed)) { notice in
            guard let scope = notice.object as? NoodletInternetConsent.Scope, internet.scope == scope else { return }
            if internet.requesting, notice.userInfo?["prompt"] as? Bool == true { return }
            internet.cancel()
            page?.stop()
            close()
        }
        .externalScreen(enabled: Binding(get: { manifest.controls != nil && !onPhone && !small && !separate }, set: { onPhone = !$0 }),
                        available: $tvAvailable) {
            if let page { MovableView(view: page.web) }
            GameMenuOverlay(gameMenu: gameMenu, onTV: true)
            NoodletLaunchView(launch: state, tvTitle: title) {
                preview.overlay(.black.opacity(0.35))
            } actions: {}
        }
        .tvConnectionAlert(isPresented: $connectingTV)
        .onChange(of: feedbackVisibility, initial: true) { feedback.update(enabled: haptics, visibility: feedbackVisibility) }
        .onChange(of: haptics) { feedback.update(enabled: haptics, visibility: feedbackVisibility) }
        .task(id: attempt) { await start() }
        .task(id: page.map(ObjectIdentifier.init)) {
            reloading = false
            guard let page else { return }
            for await loading in page.web.publisher(for: \.isLoading, options: [.initial, .new]).values {
                guard !Task.isCancelled else { return }
                reloading = loading
            }
        }
        .onChange(of: small) {
            ScreenOrientation.hold(small ? nil : manifest.orientation)
            if small { hardware.detach() }
            else if let page {
                hardware.attach(page.manifest.controls ?? Gamepad(), onKey: { if !readsControllers { press($0) } })
                page.web.becomeFirstResponder()
            }
        }
        .onChange(of: separate) {
            ScreenOrientation.hold(separate ? nil : manifest.orientation)
        }
        .onChange(of: Playback(small: small, call: player?.call == true, ready: revealed), initial: true) { previous, state in
            guard state.ready, let page else { return }
            player?.page = page.web
            if previous.call && !state.call { NoodletSound.start() }
            state.apply(to: page.web, manifest: page.manifest)
        }
        .onChange(of: PerformanceReport.shared.enabled, initial: true) { _, enabled in
            guard enabled else { performanceFrames.close(); return }
            performanceFrames.open(title: manifest.title, streamed: false)
            if let page { performanceFrames.install(on: page.web, loaded: true) }
        }
        .onChange(of: PerformanceReport.shared.generation) { performanceFrames.close() }
        .onChange(of: scenePhase, initial: true) { performanceFrames.setActive(scenePhase == .active) }
        .onAppear { gameMenu.follow(hardware: hardware, menu: noodletMenu, close: close) }
        // The phone turns sideways as a controller does.
        .onChange(of: onTV, initial: true) {
            player?.onTV = onTV
            ScreenOrientation.hold(small || separate ? nil : onTV ? .landscape : manifest.orientation)
            if let page {
                Task {
                    _ = try? await page.evaluate(Self.renderSize(onTV: onTV))
                    // Moving to the other screen takes the first responder from it.
                    page.web.becomeFirstResponder()
                }
                if onTV { lender.lend(to: page.web) { [gameMenu] in gameMenu.selected == nil } } else { lender.stop() }
            }
        }
        .onChange(of: !small && NoodletPlayer.keepsAwake(onTV: onTV, controllerConnected: hardware.hasController,
                                               loading: !revealed && failure == nil), initial: true) { _, awake in
            KeepAwake.set(awake)
        }
        .onDisappear {
            performanceFrames.close()
            internet.cancel()
            feedback.leave()
            answer(false)
            download?.cancel()
            hardware.detach()
            lender.stop()
            page?.failed = nil
            page?.stop()
            lease = nil
            guard player?.owns(owner) != false else { return }
            if player?.page === page?.web { player?.page = nil; player?.onTV = false }
            NoodletSound.stop()
            ScreenOrientation.hold(nil)
            KeepAwake.set(false)
        }
    }

    private var feedbackVisibility: PlayerFeedback.Visibility {
        .init(active: scenePhase == .active, ready: revealed && page != nil, small: small, separate: separate,
              call: player?.call == true, menu: gameMenu.selected != nil || connectingTV || asking != nil || internet.presented)
    }

    /// Over the top of the previous revision while it plays, saying how the new one is coming.
    private func newVersionNotice(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect()
            .padding(.top, noticeOffset + 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
    }

    /// Back to where it was opened from: the conversation, or the console's shelves.
    private func close() { if let closeNoodlet { closeNoodlet() } else { dismiss() } }

    private func answer(_ allowed: Bool) {
        let pending = asking
        asking = nil
        pending?.answer.resume(returning: allowed)
    }

    private func start() async {
        do {
            guard account == PhoneInternetAccount(chats) else { close(); return }
            let opened = Date()
            let cache = NoodletCache(root: chats.noodletCache)
            let opening = opening
            let store = try await chats.phoneStore(opening)
            let root: URL
            if let installed = opening.installed {
                root = installed.folder
                download = Task {
                    do {
                        let grant = try await opening.session().noodlet
                        try await store.saves?.granted(grant)
                        Task { await store.saves?.resume(using: store.link) }
                        if grant.personalStore == true, !store.supportsPersonalStore, store.saves != nil {
                            personalReady = true
                            Task {
                                try? await Task.sleep(for: .seconds(5))
                                personalReady = false
                            }
                        }
                        let next = try await opening.download(cache: cache, progress: { _ in })
                        guard !Task.isCancelled, next.path != root.path else { return }
                        newVersionReady = true
                        try await Task.sleep(for: .seconds(4))
                        newVersionReady = false
                    } catch {
                        // A failed background check leaves the installed page playable.
                        guard !Task.isCancelled else { return }
                        Self.log.debug("Noodlet update unavailable: \(error.localizedDescription)")
                        if let link = error as? LinkError, !link.isUnreachable {
                            try? await chats.refreshNoodlets()
                        }
                    }
                }
            } else {
                root = try await opening.download(cache: cache) { next in Task { @MainActor in arrival = next } }
            }
            try Task.checkCancellation()
            lease = NoodletDownload.Lease(root)
            packageReady = true
            let grant = await opening.openingGrant
            try Task.checkCancellation()
            guard account == PhoneInternetAccount(chats) else { close(); return }
            let person = try account.grantPerson(listedShare: chats.library.share(of: opening.id) != nil,
                                                 owner: grant?.shareOwnerID)
            let provenance = chats.library.internetProvenance(for: opening.id, source: item.source, grant: grant)
            let access = internet.access(provenance, id: opening.id, title: title,
                                         sender: chats.library.share(of: opening.id)?.ownerName) {
                // A blocked request was already discarded. Reopen with a new immutable policy.
                self.page?.failed = nil
                self.page?.stop()
                self.page = nil
                self.host = nil
                hardware.detach()
                lender.stop()
                download?.cancel()
                packageReady = false
                readsControllers = false
                failure = nil
                attempt += 1
            }
            // What it declares is asked once on this phone, and kept until taken back in Settings.
            let (page, host) = try await NoodletDeviceHost.page(
                opening.id, from: root, store: store, cached: opening.installed,
                grants: NoodletGrants(person: person),
                internet: access, haptics: feedback.bridge, log: { Self.log.notice("\($0, privacy: .public): \($1, privacy: .private)") },
                configure: { configuration, manifest in Self.configure(configuration, for: manifest) { readsControllers = true } }
            ) { manifest in await withCheckedContinuation { asking = (manifest, $0) } }
            guard !Task.isCancelled, internet.active else { page.stop(); return }
            guard account == PhoneInternetAccount(chats) else {
                page.stop()
                internet.cancel()
                close()
                return
            }
            // Let WebKit follow the document instead of pinning the overscroll
            // color to the manifest. The manifest still supplies the loading color.
            if !manifest.isGame { page.web.underPageBackgroundColor = nil }
            self.host = host
            #if DEBUG
            // Safari's Web Inspector on the Mac reaches a development build's noodlets, to profile them.
            page.web.isInspectable = true
            #endif
            page.failed = { [weak page] _ in
                page?.stop()
                hardware.detach()
                lender.stop()
                pageStopped = true
                if player?.owns(owner) == true { player?.pageStopped() }
                failure = "The page stopped. Restart to try again."
                self.page = nil
            }
            self.page = page
            performanceFrames.install(on: page.web, loaded: false)
            NoodletSound.start()
            // A noodlet with no keys still gets the View button's menu; its other buttons stay its own.
            if !small { hardware.attach(page.manifest.controls ?? Gamepad(), onKey: { if !readsControllers { press($0) } }) }
            // Subscribe before loading so even changes during startup are buffered.
            let changes = chats.pairing.noodletChanges(for: opening.id, excluding: store.pageID)
            try await page.load()
            guard !Task.isCancelled, !page.stopped else { return }
            // WebKit gives the Gamepad API controllers only while its view is the first responder.
            if !small { page.web.becomeFirstResponder() }
            await NoodletDownload.cleanup(cache, id: opening.id, playing: root, before: opened)
            if let saves = store.saves, (try? store.link.connected()) == true {
                await saves.resume(using: store.link)
                if await saves.refresh(using: store.link), !Task.isCancelled {
                    await page.dataChanged(path: nil, personal: nil)
                }
            }
            // This task belongs to the opening. Closing or restarting cancels the stream.
            for await change in changes {
                guard !Task.isCancelled, !page.stopped else { return }
                guard await store.prepareChange(change), !Task.isCancelled else { continue }
                await page.dataChanged(path: change.path, personal: change.personal)
            }
        } catch {
            guard !Task.isCancelled else { return }
            internet.cancel()
            download?.cancel()
            lease = nil
            page?.stop()
            page = nil
            failure = error.localizedDescription
        }
    }

    /// A key the controller holds or lets go, as the key events a keyboard gives the page.
    private func press(_ change: GamepadKeyChange) {
        guard let page, let script = PageKeys.script(for: .hold(key: change.key, pressed: change.pressed)) else { return }
        Task { _ = try? await page.evaluate(script) }
    }
}

/// The phone's call owns audio, even for a music player that keeps running in the corner.
struct Playback: Equatable {
    let small: Bool
    let call: Bool
    let ready: Bool

    func mutes(_ manifest: NoodletManifest) -> Bool { call || (small && manifest.pausesWhenSmall) }

    @MainActor func apply(to web: WKWebView, manifest: NoodletManifest) {
        let pause = small && manifest.pausesWhenSmall
        web.setAllMediaPlaybackSuspended(mutes(manifest), completionHandler: nil)
        web.evaluateJavaScript("""
            window.__noodletAnimation?.minimize(\(pause));
            window.dispatchEvent(new CustomEvent('noodleminimizechange', {
                detail: { minimized: \(small), paused: \(pause) }
            }));
            """, completionHandler: nil)
    }
}

/// Tells the app once a page asks for controllers through the Gamepad API: a game that does reads
/// them itself from the first press, which would otherwise reach it as a key as well. Also lets the
/// app lend the page pads of its own, as `LentGamepads` describes.
final class ControllerReader: NSObject, WKScriptMessageHandler {
    static let name = "noodleControllers"
    static let script = """
        (() => {
          let asked = false;
          let lent = null;
          // Built on WebKit's own prototypes, so a game checking what it was given is satisfied.
          const make = (type, fields) => {
            const object = Object.create(type ? type.prototype : Object.prototype);
            for (const [key, value] of Object.entries(fields)) {
              Object.defineProperty(object, key, { value, writable: true, enumerable: true });
            }
            return object;
          };
          const announce = (type, gamepad) => {
            const event = new Event(type);
            Object.defineProperty(event, 'gamepad', { value: gamepad });
            dispatchEvent(event);
          };
          navigator.getGamepads = function () {
            if (!asked) {
              asked = true;
              window.webkit.messageHandlers.\(name).postMessage(true);
            }
            return lent ? lent.slice() : Navigator.prototype.getGamepads.call(navigator);
          };
          // A pad stays the same object while lent, as WebKit's do, so one kept from its event keeps up.
          Object.defineProperty(window, '__noodleLendPads', { value: (pads) => {
            const before = lent || [];
            lent = pads && pads.map((pad, index) => {
              const gamepad = before[index] || make(window.Gamepad, {
                id: '', index, connected: true, mapping: 'standard', timestamp: 0, axes: [], buttons: [], vibrationActuator: null,
              });
              gamepad.id = pad.id;
              gamepad.axes = pad.axes;
              // Pressed as Chrome counts a trigger: past an eighth of the way.
              gamepad.buttons = pad.buttons.map((value) => make(window.GamepadButton, { value, pressed: value > 0.12, touched: value > 0 }));
              gamepad.timestamp = performance.now();
              return gamepad;
            });
            before.forEach((gamepad, index) => {
              if (!lent || !lent[index]) { gamepad.connected = false; announce('gamepaddisconnected', gamepad); }
            });
            (lent || []).forEach((gamepad, index) => { if (!before[index]) announce('gamepadconnected', gamepad); });
          } });
        })();
        """
    private let found: () -> Void

    init(found: @escaping () -> Void) { self.found = found }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { found() }
}

/// A noodlet's sound, heard while it is open even with the ring switch set to silent, as a game
/// is, and alongside whatever else is playing.
@MainActor enum NoodletSound {
    static func start() {
        // Calls and voice recordings own the shared session until they finish.
        guard AVAudioSession.sharedInstance().category != .playAndRecord else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    static func stop() {
        guard AVAudioSession.sharedInstance().category != .playAndRecord else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        AppAudio.rest()
    }
}

/// Which ways the phone may turn: any, except while a noodlet that asks for one way is open.
@MainActor enum ScreenOrientation {
    static private(set) var allowed: UIInterfaceOrientationMask = .all
    /// The way it turns once no noodlet holds it, such as sideways while the console is open.
    static var resting: NoodletManifest.Orientation?

    static func mask(for orientation: NoodletManifest.Orientation?) -> UIInterfaceOrientationMask {
        switch orientation {
        case .portrait?: .portrait
        case .landscape?: .landscape
        case .any?, nil: .all
        }
    }

    static func hold(_ orientation: NoodletManifest.Orientation?) {
        allowed = mask(for: orientation ?? resting)
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed))
        }
    }
}

/// Keeps the phone from dimming and locking, while a noodlet needs it, the console is open or a voice message is dictated.
@MainActor enum KeepAwake {
    static var resting = false
    static var dictating = false { didSet { apply() } }
    private static var awake = false

    static func set(_ awake: Bool) {
        self.awake = awake
        apply()
    }

    private static func apply() { UIApplication.shared.isIdleTimerDisabled = awake || resting || dictating }
}

extension AppDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ScreenOrientation.allowed
    }
}

/// A noodlet whose files this phone keeps, from any Hub; deleting it frees the space, and it
/// downloads again the next time it opens.
struct DownloadedNoodlet: Identifiable, Sendable {
    let folder: URL
    /// From its manifest; none while it is still downloading, or if a download was cut short.
    let title: String?
    let byteCount: Int64

    var id: URL { folder }

    /// Where every Hub keeps its noodlets, each in a folder of its own; the system clears it when
    /// space runs low.
    static let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Noodlets", isDirectory: true)

    /// Largest first.
    static func all(in root: URL = root) -> [DownloadedNoodlet] {
        let fm = FileManager.default
        let noodlets = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).flatMap { hub in
            (try? fm.contentsOfDirectory(at: hub, includingPropertiesForKeys: nil)) ?? []
        }
        return noodlets.map { folder in
            let manifest = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).lazy.filter { !$0.hasPrefix(".") }.compactMap {
                (try? Data(contentsOf: folder.appendingPathComponent($0).appendingPathComponent("noodlet.json")))
                    .flatMap { try? JSONDecoder().decode(NoodletManifest.self, from: $0) }
            }.first
            return DownloadedNoodlet(folder: folder, title: manifest?.title, byteCount: size(of: folder))
        }
        .sorted { $0.byteCount > $1.byteCount }
    }

    func delete() throws { try FileManager.default.removeItem(at: folder) }

    private static func size(of folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
