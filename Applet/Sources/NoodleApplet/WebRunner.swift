// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import NoodletRuntime
import NoodletWeb
import ObjectiveC
import SwiftUI
import WebKit

/// Apple's WebKit on this Mac, each noodlet in a window of its own. `offline` pages, an embedding app's, reach no network.
@MainActor final class WebKitEngine: NoodletEngine {
  private let defaults: UserDefaults
  private let caches: URL
  private let offline: Bool
  /// `caches` is where what noodlets download is kept.
  init(defaults: UserDefaults, caches: URL, offline: Bool) {
    self.defaults = defaults
    self.caches = caches
    self.offline = offline
  }
  func page(_ setup: NoodletPageSetup) throws -> any NoodletEnginePage {
    if setup.isViewer {
      return WebRunner(setup, storeID: UUID(), offline: offline,
        cache: URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 0, diskPath: nil))
    }
    // WebKit keeps a page's web storage by an ID, made the first time it opens.
    let key = "store.\(setup.package.key).\(setup.isTest ? "test" : "user")"
    let id = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
    defaults.set(id.uuidString, forKey: key)
    return WebRunner(
      setup, storeID: id, offline: offline,
      // Its test runs' apart from everything else, as their data is.
      cache: offline ? nil : WebNetwork.cache(
        at: caches.appendingPathComponent("\(setup.package.key)/\(setup.isTest ? "Testing" : "User")"),
        limit: AppletStorage.cacheLimit(defaults)))
  }
}

/// A noodlet's page in its own window on this Mac: the shared runtime's page, with what only
/// Applet has around it — the window, muting and casting.
@MainActor
final class WebRunner: NSObject, NoodletEnginePage, NoodletPageHost, NSWindowDelegate, NoodletCastTarget {
  let package: NoodletPackage
  let log: AppletLog
  let page: NoodletPage
  var web: WKWebView { page.web }
  let window: NSWindow
  private let cast: NoodletCast
  let mini: NoodletMini
  /// A game controller in hand plays the keys the noodlet declares while its window is in front.
  private let gamepad = HardwareGamepad()
  var failed: ((String) -> Void)? {
    get { page.failed }
    set { page.failed = newValue }
  }
  var closed: (() -> Void)?
  private var stopped = false
  private var returnToPlay: (() -> Void)?
  private let actions: NoodletWindowActions
  private var keyMonitor: Any?
  /// Takes a key press in the window that asks Noodle to annotate it, if it is one.
  var annotate: ((NSEvent) -> Bool)?
  var rendering: AppletRenderingState?
  /// A noodlet the user cannot see must not be heard either.
  private(set) var muted = false
  /// Opened by the person, so heard from the start; any other noodlet starts out of sight and silent.
  let foreground: Bool
  /// Answers what the page asks of its session, such as the sound a recording hears.
  private let session: NoodletBridge
  /// Its data folder, which it can show in Finder; an embedding app's noodlets cannot.
  var revealRoot: URL?
  /// Where a person watching from another device clicks and scrolls.
  private lazy var injector = SurfaceEventInjector(view: web)
  init(_ setup: NoodletPageSetup, storeID: UUID, offline: Bool = false, cache: URLCache? = nil) {
    let package = setup.package, foreground = setup.foreground, log = setup.log
    self.package = package
    self.foreground = foreground
    self.log = log
    session = setup.bridge
    page = NoodletPage(
      root: package.url, manifest: package.manifest, store: setup.bridge.store,
      dataStore: setup.isViewer ? .nonPersistent() : WKWebsiteDataStore(forIdentifier: storeID), frame: CGRect(origin: .zero, size: setup.size),
      features: setup.isViewer ? [] : (offline ? ["window"] : ["files", "window", "reveal"]) + (AppletFormat.embeddedScheme == nil ? ["menu"] : []),
      // The person agreed to what the manifest declares before this page loaded.
      localNetwork: package.manifest.permissions?.contains("local-network") == true, offline: offline, cache: cache,
      log: { [log] in log.append($0, $1) }
    ) { configuration in
      configuration.preferences.inactiveSchedulingPolicy = .none
      // Muting a page leaves its speech synthesis audible, so a noodlet started out of sight
      // has none: shown later, it still cannot speak.
      if !foreground { Self.withoutSpeech(configuration.preferences, log: log) }
      for script in setup.scripts {
        configuration.userContentController.addUserScript(WKUserScript(
          source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
      }
      WindowPresentation.addDragStrip(package.manifest.window ?? NoodletWindowOptions(), to: configuration)
    }
    // The person agreed to the manifest's permissions before this page loaded.
    page.declaredCapture = .grant
    let options = package.manifest.window ?? NoodletWindowOptions()
    window = WindowPresentation.make(options, size: setup.size)
    mini = NoodletMini(window, options: options, key: package.key, remember: setup.remembersPlace)
    cast = NoodletCast(window, mini: mini)
    actions = NoodletWindowActions(window, mini: mini, casting: { [cast] in cast.isCasting })
    super.init()
    page.host = self
    page.menusChanged = { [weak self] in self?.castChanged?() }
    mini.changed = { [weak self] mini in
      self?.castChanged?()
      self?.page.tellMini(mini)
    }
    if let controls = package.manifest.controls {
      gamepad.attach(controls, in: window) { [weak self] in self?.press($0) }
    }
    window.title = package.manifest.title
    window.isReleasedWhenClosed = false
    window.delegate = self
    if options.background != .opaque, !page.seeThrough() {
      log.append("window", "This WebKit build does not support transparent page backgrounds.")
    }
    WindowPresentation.apply(
      options, to: window, content: web, size: setup.size, key: package.key, remember: setup.remembersPlace)
    let notice = NoticeHost(rootView: PageNotice(activity: page.activity))
    notice.translatesAutoresizingMaskIntoConstraints = false
    web.addSubview(notice)
    NSLayoutConstraint.activate([
      notice.topAnchor.constraint(equalTo: web.topAnchor), notice.trailingAnchor.constraint(equalTo: web.trailingAnchor),
    ])
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
      guard let self, event.window === self.window else { return event }
      if self.returnToPlay != nil, event.keyCode == 53 {
        if !event.isARepeat { self.gamepad.playEscape(event.type == .keyDown, at: event.timestamp) }
        return nil
      }
      guard event.type == .keyDown, !event.isARepeat, self.annotate?(event) == true else { return event }
      return nil
    }
    if package.manifest.permissions?.contains("screen-capture") == true, !NoodletPage.supportsDisplayCapture {
      log.append("permissions", "This WebKit build does not support screen capture from HTML.")
    }
    if setup.testClock {
      log.append("rendering", "Synthetic test clock: step advances main-page RAF and performance.now at 60 Hz; visibility is overridden. Timers, Date, media, workers and CSS animations retain native timing.")
    } else {
      log.append("rendering", "Native WebKit timing, except while recorded: a recording moves animation frames, performance.now, Date, timers and CSS animations on one frame at a time. Hidden pages may suspend animation frames or pause their own simulation; a capture does not establish visual readiness.")
    }
  }
  /// Where the page is on screen, while it is shown.
  var screenFrame: CGRect? {
    guard window.isVisible, window.alphaValue > 0 else { return nil }
    return window.convertToScreen(web.convert(web.bounds, to: nil))
  }
  var windowFrame: CGRect? { screenFrame == nil ? nil : window.frame }
  var isShown: Bool { place != nil }
  var place: WindowPlace? {
    guard window.isVisible, window.alphaValue > 0 else { return nil }
    return WindowPlace(
      frame: mini.normalFrame ?? window.frame, focused: NSApp.isActive && window.isKeyWindow, window: window.windowNumber)
  }
  /// Where the window was, and whether it had the keyboard, when its next version was asked for: by the time that one
  /// is ready the person may have closed it, or answered a permission prompt.
  private var left: WindowPlace?
  /// The new window remembers where the user puts it from now on.
  func makeWay() {
    left = place
    window.setFrameAutosaveName("")
  }
  func load() async throws { try await load(replacing: nil) }
  /// A page taking another's place comes up once it has loaded, over the one it replaces.
  func load(replacing old: (any NoodletEnginePage)?) async throws {
    let place = (old as? WebRunner)?.left
    setMuted(!foreground)
    if foreground, let place {
      // WebKit draws only a window on screen, so the page loads hidden behind the one it replaces.
      window.setFrame(place.frame, display: false)
      window.order(.below, relativeTo: place.window)
    } else if foreground { show() }
    if foreground { log.append("lifecycle", "Window shown.") }
    try await page.load()
    if foreground, let place { WindowPresentation.present(window, in: place) }
  }
  func show() {
    restoreSeen()
    if PlayAlert.display != nil, !isPlaying {
      // WebKit needs a window to draw. Keep the keyboard and controller on the
      // loading screen until the launch is accepted, even for a slow first draw.
      setMuted(true)
      window.orderFront(nil)
      return
    }
    setMuted(false)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  func hide() {
    setMuted(true)
    window.orderOut(nil)
    if watched { presentUnseen() }
  }
  /// While a person watches from another device, or a recording runs, the page must draw as if
  /// seen, which WebKit only does for a window on screen, so a window the Mac does not show goes
  /// there transparent and out of the way. Its sound stays as it was.
  var watched = false {
    didSet {
      guard watched != oldValue else { return }
      if watched, !window.isVisible { presentUnseen() }
      if !watched, window.alphaValue == 0 { window.orderOut(nil); restoreSeen() }
    }
  }
  /// How the window takes part in Mission Control and ⌘` while the Mac shows it.
  private var seenBehavior: NSWindow.CollectionBehavior?
  private func presentUnseen() {
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    // On screen, the window would still be laid out by Mission Control and offered by ⌘` and the Window menu.
    if seenBehavior == nil { seenBehavior = window.collectionBehavior }
    window.collectionBehavior = [.transient, .ignoresCycle]
    window.isExcludedFromWindowsMenu = true
    // A transparent window at the back counts as occluded, which WebKit reports to the page as
    // hidden, and games stop drawing; with detection off the page is visible while ordered in.
    setOcclusionDetection(false)
    window.orderBack(nil)
    // Nothing on screen changes in a transparent window, so within a minute or two macOS takes
    // the app for idle: WebKit then halves the page's animation frames and lets its process nap,
    // and a game watched from a phone stutters. Taking the window off screen and straight back
    // counts as a change the page never sees, and a page that may not nap keeps its pace
    // through what that misses, such as the Mac's display going to sleep.
    setAppNap(false)
    stir()
  }
  private func restoreSeen() {
    stirring?.cancel()
    stirring = nil
    setAppNap(true)
    window.alphaValue = 1
    window.ignoresMouseEvents = false
    if let seenBehavior { window.collectionBehavior = seenBehavior }
    seenBehavior = nil
    window.isExcludedFromWindowsMenu = false
    setOcclusionDetection(true)
  }
  /// How long the unseen window stays unchanged; macOS takes the app for idle after half a minute at the soonest.
  var stillAfter = Duration.seconds(20)
  /// Times the unseen window has been taken off screen and put back.
  private(set) var stirred = 0
  private var stirring: Task<Void, Never>?
  private func stir() {
    stirring?.cancel()
    stirring = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: self?.stillAfter ?? .zero)
        guard !Task.isCancelled, let self, self.window.alphaValue == 0 else { return }
        self.window.orderOut(nil)
        self.window.orderBack(nil)
        self.stirred += 1
      }
    }
  }
  private func setAppNap(_ enabled: Bool) {
    let selector = NSSelectorFromString("_setAppNapEnabled:")
    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
    guard let method = class_getInstanceMethod(WKPreferences.self, selector) else {
      if !enabled { log.append("rendering", "This WebKit build may let \(AppletFormat.indefinite) watched from another device nap, which makes its live view stutter.") }
      return
    }
    unsafeBitCast(method_getImplementation(method), to: Setter.self)(web.configuration.preferences, selector, enabled)
  }
  private static func withoutSpeech(_ preferences: WKPreferences, log: AppletLog) {
    let features = NSSelectorFromString("_features"), selector = NSSelectorFromString("_setEnabled:forFeature:")
    typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
    guard WKPreferences.responds(to: features), let method = class_getInstanceMethod(WKPreferences.self, selector),
      let speech = (WKPreferences.perform(features)?.takeUnretainedValue() as? [NSObject])?
        .first(where: { $0.value(forKey: "key") as? String == "SpeechSynthesisAPIEnabled" })
    else { return log.append("audio", "This WebKit build lets \(AppletFormat.indefinite) out of sight speak.") }
    unsafeBitCast(method_getImplementation(method), to: Setter.self)(preferences, selector, false, speech)
  }
  private func setOcclusionDetection(_ enabled: Bool) {
    let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
    guard let method = class_getInstanceMethod(WKWebView.self, selector) else {
      if !enabled { log.append("rendering", "This WebKit build reports \(AppletFormat.indefinite) watched from another device as hidden to its page.") }
      return
    }
    unsafeBitCast(method_getImplementation(method), to: Setter.self)(web, selector, enabled)
  }
  /// Page muting is WebKit's own, so media elements and Web Audio go silent
  /// without pausing: a background noodlet keeps running, it just makes no sound.
  func setMuted(_ value: Bool) {
    guard value != muted else { return }
    muted = value
    let selector = NSSelectorFromString("_setPageMuted:")
    typealias PageMuted = @convention(c) (AnyObject, Selector, UInt) -> Void
    if let method = class_getInstanceMethod(WKWebView.self, selector) {
      // 1 is WebKit's audio-muted bit; capture stays with the manifest's permissions.
      unsafeBitCast(method_getImplementation(method), to: PageMuted.self)(web, selector, value ? 1 : 0)
    } else {
      // Older WebKit builds only offer the blunter instrument.
      web.setAllMediaPlaybackSuspended(value)
      log.append("audio", "This WebKit build cannot mute a page, so media playback is suspended instead.")
    }
  }
  var isPlaying: Bool { returnToPlay != nil }
  func leavePlay() {
    guard returnToPlay != nil else { return }
    window.performClose(nil)
  }

  /// Even a game that reads its controller directly needs the way back to Play.
  func startPlay(on screen: NSScreen, ended: @escaping () -> Void) throws {
    guard !stopped, returnToPlay == nil else { throw AppletError("This game is already in Play.") }
    returnToPlay = ended
    gamepad.onView = { [weak self] in self?.leavePlay() }
    if package.manifest.controls == nil { gamepad.attach(Gamepad(), in: window) { _ in } }
    let hint = NoticeHost(rootView: PlayReturnHint(gamepad))
    hint.translatesAutoresizingMaskIntoConstraints = false
    web.addSubview(hint)
    NSLayoutConstraint.activate([
      hint.centerXAnchor.constraint(equalTo: web.centerXAnchor),
      hint.topAnchor.constraint(equalTo: web.topAnchor, constant: 24),
    ])
    setMuted(false)
    // WebKit is transparent until the first draw. Match the loading screen to the game.
    if window.isOpaque {
      window.backgroundColor = package.manifest.backgroundColor.flatMap(NoodletPage.colour) ?? .black
    }
    cast.presentOverPlay(on: screen)
    window.makeFirstResponder(web)
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    stirring?.cancel()
    stirring = nil
    actions.stop()
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    gamepad.detach()
    mini.rememberPlace()
    // Whatever still holds the view, the page's sound and scripts end with the noodlet.
    setMuted(true)
    page.stop()
    session.stop()
    window.close()
    window.contentView = nil
    if let ended = returnToPlay {
      returnToPlay = nil
      DispatchQueue.main.async { ended() }
    }
  }
  /// Closed, a noodlet ends, whatever its manifest says: only an app of its own shows in the Dock that it runs on.
  func windowWillClose(_ notification: Notification) { if !stopped { closed?() } }
  var castChanged: (() -> Void)? {
    get { cast.changed }
    set { cast.changed = newValue }
  }
  var canCast: Bool { cast.canCast }
  var isCasting: Bool { cast.isCasting }
  func play(on screen: NSScreen) {
    setMuted(false)
    cast.play(on: screen)
  }
  func bringBack() {
    if returnToPlay != nil { leavePlay() } else { cast.bringBack() }
  }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) { cast.bringBack() }
  func handleBridge(operation: String, body: [String: Any]) async -> (Any?, String?) {
    await page.handleBridge(operation: operation, body: body)
  }
  /// What the page asks of its session and its window.
  func perform(_ operation: String, body: [String: Any]) async throws -> Any {
    if ["rendering", "sound"].contains(operation), let answer = session.host { return try await answer(operation, body) }
    if operation == "reveal", page.features.contains("reveal"), let dataRoot = revealRoot {
      try actions.takeClick()
      return try NoodletFiles.reveal(body["path"] as? String ?? "", in: dataRoot)
    }
    return try actions.perform(operation, body: body)
  }
  /// What a person watching remotely did, as real events in the page.
  func deliver(_ input: SurfaceInput) async throws {
    if case .paste(let text) = input { return try await SurfaceEditor.paste(text, in: web) }
    try injector.deliver(input)
  }
  func evaluate(_ source: String) async throws -> String { try await page.evaluate(source) }
  func answer() async {
    await withCheckedContinuation { done in
      web.evaluateJavaScript("0", in: nil, in: .defaultClient) { _ in done.resume() }
    }
  }
  /// A key the controller holds or lets go, as the key events a keyboard gives the page.
  private func press(_ change: GamepadKeyChange) {
    guard let script = PageKeys.script(for: .hold(key: change.key, pressed: change.pressed)) else { return }
    Task { _ = try? await page.evaluate(script) }
  }

  /// Whether WebKit draws the page's latest changes on request. One that does not, such as while
  /// the Mac's display sleeps, is pictured as it last drew.
  private var drawsOnRequest = true
  /// The page with everything it has changed drawn, WebGL too, which WebKit draws apart from the
  /// rest: a recording's frame, `width` pixels wide, or a screenshot at the page's own size.
  func frame(width: CGFloat? = nil) async throws -> NSImage {
    if drawsOnRequest {
      do {
        return try await page.snapshot(width: width, afterScreenUpdates: true, patience: .seconds(2))
      } catch {
        drawsOnRequest = false
        log.append("rendering", "Picturing what the \(AppletFormat.noun) last drew: \(error.localizedDescription)")
      }
    }
    return try await page.snapshot(width: width)
  }
  /// Only a device's own hidden page is resized. A desktop layout that still overflows
  /// after reflow is easier to use at its original width.
  func resizeViewport(_ size: CGSize?) async -> Bool {
    // A titled window cannot grow taller than the Mac display. This window stays invisible.
    window.styleMask = .borderless
    let options = package.manifest.window ?? NoodletWindowOptions()
    if let size, options.resizable, CGFloat(options.minWidth ?? 120) <= size.width {
      window.setContentSize(size)
      let overflow = try? await page.evaluate("""
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        return document.documentElement.scrollWidth > innerWidth + 2;
        """)
      if overflow == "false" { return false }
    }
    window.setContentSize(options.size())
    return true
  }

  /// The page as a live view shows it, straight from WebKit.
  func surface() async throws -> CGImage {
    guard let picture = try await frame().cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw AppletError("The \(AppletFormat.noun) cannot be shown.")
    }
    return picture
  }
  /// A recording's frame, whose encoder takes even sizes.
  func picture(width: Int?) async throws -> NoodletPicture {
    let image = try await frame(width: width.map { CGFloat($0 / 2 * 2) })
    guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw AppletError("The \(AppletFormat.noun) cannot be pictured.")
    }
    return try await .drawn(picture)
  }
  func screenshot() async throws -> NoodletScreenshot {
    let image = try await frame()
    guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:])
    else { throw AppletError("PNG encoding failed.") }
    return NoodletScreenshot(png: png, width: Int(image.size.width), height: Int(image.size.height))
  }
}

extension AppletAnnotation.Shortcut {
  /// Read as Noodle reads its own shortcuts, so the same press matches in both apps.
  func matches(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags
    let pressed = [(NSEvent.ModifierFlags.command, 1), (.shift, 2), (.option, 4), (.control, 8)]
      .reduce(0) { flags.contains($1.0) ? $0 | $1.1 : $0 }
    guard pressed == modifiers else { return false }
    let typed: String?
    switch event.keyCode {
    case 36, 76: typed = "\r"
    case 48: typed = "\t"
    case 49: typed = " "
    case 51: typed = "\u{8}"
    default: typed = event.characters(byApplyingModifiers: flags.intersection(.command)) ?? event.charactersIgnoringModifiers
    }
    return typed?.lowercased() == key
  }
}

/// The page's notice, over the top trailing corner of its window.
private struct PageNotice: View {
  let activity: NoodletActivity
  var body: some View { SurfaceNoticeView(activity.notice) }
}

/// Shows the notice without taking the clicks meant for the page under it.
private final class NoticeHost<Content: View>: NSHostingView<Content> {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
