// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import NoodletRuntime
import ObjectiveC
import SwiftUI
import WebKit

/// A noodlet's page in its own window on this Mac: the shared runtime's page, with what only
/// Applet has around it — the window, muting, recording and casting.
@MainActor
final class WebRunner: NSObject, NoodletPageHost, NSWindowDelegate {
  let package: NoodletPackage
  let dataRoot: URL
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
  private var dragMonitor: Any?
  private var keyMonitor: Any?
  /// Takes a key press in the window that asks Noodle to annotate it, if it is one.
  var annotate: ((NSEvent) -> Bool)?
  private var dragEvent: NSEvent?
  private(set) var rendering: AppletRenderingState?
  /// A noodlet the user cannot see must not be heard either.
  private(set) var muted = false
  /// Opened by the person, so heard from the start; any other noodlet starts out of sight and silent.
  let foreground: Bool
  /// Where the page's sound goes while a recording listens: interleaved stereo at
  /// AppletRecording.audioRate, and when it was heard.
  private var soundSink: (([Int16], Double) -> Void)?
  init(
    package: NoodletPackage, dataRoot: URL, log: AppletLog, size: CGSize, storeID: UUID,
    foreground: Bool = false, rememberFrame: Bool = true, testClock: Bool = false,
    secrets: AppletSecrets = .shared, offline: Bool = false
  ) {
    self.package = package
    self.foreground = foreground
    self.dataRoot = dataRoot
    self.log = log
    let resources = AppletResources.bundle.url(forResource: "Resources", withExtension: nil)
      ?? AppletResources.bundle.bundleURL.appendingPathComponent("Contents/Resources")
    let animation = (try? String(contentsOf: resources.appendingPathComponent("Animation.js"), encoding: .utf8)) ?? ""
    page = NoodletPage(
      root: package.url, manifest: package.manifest,
      store: AppletDataStore(
        dataRoot: dataRoot, account: AppletSecrets.account(package, dataRoot: dataRoot), secrets: secrets),
      dataStore: WKWebsiteDataStore(forIdentifier: storeID), frame: CGRect(origin: .zero, size: size),
      features: offline ? ["window"] : ["files", "window"],
      // The person agreed to what the manifest declares before this page loaded.
      localNetwork: package.manifest.permissions?.contains("local-network") == true, offline: offline,
      log: { [log] in log.append($0, $1) }
    ) { configuration in
      configuration.preferences.inactiveSchedulingPolicy = .none
      // Muting a page leaves its speech synthesis audible, so a noodlet started out of sight
      // has none: shown later, it still cannot speak.
      if !foreground { Self.withoutSpeech(configuration.preferences, log: log) }
      configuration.userContentController.addUserScript(WKUserScript(
        source: "(() => { const synthetic = \(testClock);\n\(animation)\n})();",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
      configuration.userContentController.addUserScript(WKUserScript(
        source: "window.__noodletDragStrip = \(WindowPresentation.dragStrip(package.manifest.window ?? NoodletWindowOptions()));",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    // The person agreed to the manifest's permissions before this page loaded.
    page.declaredCapture = .grant
    let options = package.manifest.window ?? NoodletWindowOptions()
    window = WindowPresentation.make(options, size: size)
    cast = NoodletCast(window)
    mini = NoodletMini(window, options: options, key: package.key, remember: rememberFrame)
    super.init()
    page.host = self
    mini.changed = { [weak self] in self?.miniChanged($0) }
    if let controls = package.manifest.controls {
      gamepad.attach(controls, in: window) { [weak self] in self?.press($0) }
    }
    window.title = package.manifest.title
    window.isReleasedWhenClosed = false
    window.delegate = self
    if options.background != .opaque {
      web.underPageBackgroundColor = .clear
      page.opaque = false
      // macOS WebKit still exposes page-background drawing through this guarded
      // SPI; underPageBackgroundColor alone only changes overscroll regions.
      if !web.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
        log.append("window", "This WebKit build does not support transparent page backgrounds.")
      }
    }
    WindowPresentation.apply(
      options, to: window, content: web, size: size, key: package.key, remember: rememberFrame)
    let notice = NoticeHost(rootView: PageNotice(activity: page.activity))
    notice.translatesAutoresizingMaskIntoConstraints = false
    web.addSubview(notice)
    NSLayoutConstraint.activate([
      notice.topAnchor.constraint(equalTo: web.topAnchor), notice.trailingAnchor.constraint(equalTo: web.trailingAnchor),
    ])
    dragMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      if event.window === self?.window { self?.dragEvent = event }
      return event
    }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.window, !event.isARepeat, self.annotate?(event) == true else { return event }
      return nil
    }
    if package.manifest.permissions?.contains("screen-capture") == true, !NoodletPage.supportsDisplayCapture {
      log.append("permissions", "This WebKit build does not support screen capture from HTML.")
    }
    if testClock {
      log.append("rendering", "Synthetic test clock: step advances main-page RAF and performance.now at 60 Hz; visibility is overridden. Timers, Date, media, workers and CSS animations retain native timing.")
    } else {
      log.append("rendering", "Native WebKit timing, except while recorded: a recording moves animation frames, performance.now, Date, timers and CSS animations on one frame at a time. Hidden pages may suspend animation frames or pause their own simulation; a capture does not establish visual readiness.")
    }
    web.configuration.userContentController.addUserScript(WKUserScript(
      source: (try? String(contentsOf: resources.appendingPathComponent("Sound.js"), encoding: .utf8)) ?? "",
      injectionTime: .atDocumentStart, forMainFrameOnly: true))
  }
  /// The page keeps its mute: WebKit still renders what a muted page plays, so a
  /// recording hears it while the Mac does not.
  func listen(_ sink: @escaping ([Int16], Double) -> Void) async throws {
    soundSink = sink
    _ = try await evaluate("return window.__noodletSound?.start() ?? false")
  }
  /// Returns once the page has handed over everything it played.
  func stopListening() async throws {
    defer { soundSink = nil }
    _ = try await evaluate("return await window.__noodletSound?.stop() ?? false")
  }
  /// Where the page is on screen, while it is shown.
  var screenFrame: CGRect? {
    guard window.isVisible, window.alphaValue > 0 else { return nil }
    return window.convertToScreen(web.convert(web.bounds, to: nil))
  }
  var place: WindowPlace? {
    guard window.isVisible, window.alphaValue > 0 else { return nil }
    return WindowPlace(
      frame: mini.normalFrame ?? window.frame, focused: NSApp.isActive && window.isKeyWindow, window: window.windowNumber)
  }
  /// A page taking another's place comes up once it has loaded, over the one it replaces.
  func start(in place: WindowPlace? = nil) async throws {
    setMuted(!foreground)
    if !foreground { log.append("audio", "Muted: \(AppletFormat.indefinite) makes sound only while it is in the foreground.") }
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
    setMuted(false)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  func hide() {
    setMuted(true)
    window.orderOut(nil)
    if watched || recorded { presentUnseen() }
  }
  /// While a person watches from another device, or a recording runs, the page must draw as if
  /// seen, which WebKit only does for a window on screen, so a window the Mac does not show goes
  /// there transparent and out of the way. Its sound stays as it was.
  var watched = false {
    didSet { seenElsewhere(watched || recorded, was: oldValue || recorded) }
  }
  var recorded = false {
    didSet { seenElsewhere(watched || recorded, was: watched || oldValue) }
  }
  private func seenElsewhere(_ seen: Bool, was: Bool) {
    guard seen != was else { return }
    if seen, !window.isVisible { presentUnseen() }
    if !seen, window.alphaValue == 0 { window.orderOut(nil); restoreSeen() }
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
  func stop() {
    guard !stopped else { return }
    stopped = true
    stirring?.cancel()
    stirring = nil
    if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
    dragMonitor = nil
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    dragEvent = nil
    gamepad.detach()
    mini.rememberPlace()
    // Whatever still holds the view, the page's sound and scripts end with the noodlet.
    setMuted(true)
    page.stop()
    window.close()
    window.contentView = nil
  }
  func windowWillClose(_ notification: Notification) { if !stopped { closed?() } }
  var castChanged: (() -> Void)? {
    get { cast.changed }
    set { cast.changed = newValue }
  }
  var canCast: Bool { cast.canCast }
  var isCasting: Bool { cast.isCasting }
  func play(on screen: NSScreen) {
    setMuted(false)
    leaveMini()
    cast.play(on: screen)
  }
  func bringBack() { cast.bringBack() }
  func toggleMini() { if !mini.expand(), !isCasting { mini.shrink() } }
  /// Full screen and zoom are the noodlet's own window's, not its mini one's.
  func leaveMini() { mini.expand() }
  /// Tells the page, which lays itself out for the size, and lets the whole top of a mini window drag it.
  private func miniChanged(_ on: Bool) {
    let strip = on ? WindowPresentation.dragStripHeight : WindowPresentation.dragStrip(package.manifest.window ?? NoodletWindowOptions())
    castChanged?()
    Task {
      _ = try? await page.evaluate("""
        window.__noodletDragStrip = \(strip);
        document.documentElement.toggleAttribute('data-mini', \(on));
        window.dispatchEvent(new CustomEvent('minichange', {detail: {mini: \(on)}}));
        """)
    }
  }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) { cast.bringBack() }
  func handleBridge(operation: String, body: [String: Any]) async -> (Any?, String?) {
    await page.handleBridge(operation: operation, body: body)
  }
  /// What the page asks of its window and its recording.
  func perform(_ operation: String, body: [String: Any]) async throws -> Any {
    switch operation {
    case "rendering":
      let data = try JSONSerialization.data(withJSONObject: body["state"] ?? [:])
      rendering = try JSONDecoder().decode(AppletRenderingState.self, from: data)
      return true
    case "dragWindow":
      guard window.isVisible, let event = dragEvent, event.window === window,
        ProcessInfo.processInfo.systemUptime - event.timestamp < 1 else {
        throw AppletError("Window dragging requires a current user mouse-down inside this \(AppletFormat.noun).")
      }
      dragEvent = nil
      window.performDrag(with: event)
      return true
    case "window":
      let action = body["action"] as? String ?? ""
      if ["mini", "expand"].contains(action) {
        guard mini.available else { throw AppletError("Declare window.mini in noodlet.json first.") }
        guard window.isVisible, window.alphaValue > 0, !isCasting else { return false }
        return action == "mini" ? mini.shrink() : mini.expand()
      }
      if ["zoom", "toggleFullScreen"].contains(action) { leaveMini() }
      return try WindowPresentation.perform(action, on: window)
    case "sound":
      guard let sink = soundSink else { return false }
      guard let samples = AppletRecording.samples(body["pcm"]), let at = body["at"] as? Double
      else { throw AppletError("Sound must be base64 16-bit stereo within 2 MiB.") }
      sink(samples, at)
      return true
    default: throw NoodletPage.unknownOperation
    }
  }
  func evaluate(_ source: String) async throws -> String { try await page.evaluate(source) }
  /// A key the controller holds or lets go, as the key events a keyboard gives the page.
  private func press(_ change: GamepadKeyChange) {
    guard let script = PageKeys.script(for: .hold(key: change.key, pressed: change.pressed)) else { return }
    Task { _ = try? await page.evaluate(script) }
  }
  func perform(_ request: AppletRequest) async throws -> String {
    if request.operation == .eval { return try await evaluate(request.text ?? "") }
    let bytes = try JSONEncoder().encode(request)
    let json = String(decoding: bytes, as: UTF8.self)
    return try await evaluate("return await window.__noodletControl(\(json));")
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
  /// Puts the page on a recording's clock, which moves only as the recording films its frames.
  func beginFilm(framesPerSecond: Int32) async throws {
    _ = try await evaluate("return await window.__noodletAnimation.film.begin(\(framesPerSecond))")
  }
  /// Moves the page's clock on by one frame of the film, running what falls due in it.
  func advanceFilm() async throws {
    _ = try await evaluate("return await window.__noodletAnimation.film.frame()")
  }
  func endFilm() async {
    do { _ = try await evaluate("return window.__noodletAnimation.film.end()") } catch {
      log.append("recording", "The \(AppletFormat.noun) may not have its own clock back: \(error.localizedDescription)")
    }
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
private final class NoticeHost: NSHostingView<PageNotice> {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
