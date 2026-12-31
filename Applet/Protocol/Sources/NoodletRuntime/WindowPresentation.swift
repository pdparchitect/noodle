// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AppKit
import NoodletFormat
import WebKit

/// Where the window of a noodlet the user is watching sits, so its next version takes its place.
public struct WindowPlace: Codable, Equatable {
  public var frame: CGRect
  /// Whether the user was working in the noodlet, the only time its next version takes the keyboard.
  public var focused: Bool
  public var window: Int
  public init(frame: CGRect, focused: Bool, window: Int) {
    self.frame = frame
    self.focused = focused
    self.window = window
  }
}

@MainActor public enum WindowPresentation {
  /// Straight over the window it replaces, so nothing jumps or flashes.
  public static func present(_ window: NSWindow, in place: WindowPlace) {
    window.setFrame(place.frame, display: true)
    if place.focused {
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      window.order(.above, relativeTo: place.window)
    }
  }
  public static func make(_ options: NoodletWindowOptions, size: CGSize) -> NSWindow {
    let frame = CGRect(origin: .zero, size: size)
    if options.type == .preview {
      let panel = PagePanel(contentRect: frame, styleMask: [.titled, .closable, .resizable, .utilityWindow, .hudWindow, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.isFloatingPanel = true
      panel.becomesKeyOnlyIfNeeded = false
      return panel
    }
    let window =
      options.cornerRadius == nil
      ? PageWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
      : UntitledWindow(contentRect: frame, styleMask: [.closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }
  /// How far down a page drags its window without asking for it in CSS: where the title bar would
  /// be. The page does it, as only it knows its buttons there; a view above it would take their clicks.
  public static func dragStrip(_ options: NoodletWindowOptions) -> Int {
    if options.titlebar == .tall { return 52 }
    return options.titlebar == .hidden || (options.type == .preview && options.titlebar != .none) ? dragStripHeight : 0
  }
  public static let dragStripHeight = 30
  /// Tells the page how far down it drags its window, and in CSS the room its window's own buttons
  /// take at the top leading corner. The mini window has none of them.
  static func dragStripScript(_ options: NoodletWindowOptions, mini: Bool = false) -> String {
    let height = mini ? 0 : dragStrip(options), inset = height == 0 ? 0 : options.titlebar == .tall ? 98 : 78
    return """
      window.__noodletDragStrip = \(mini ? dragStripHeight : height);
      document.documentElement.style.setProperty('--\(AppletFormat.scriptName)-titlebar-height', '\(height)px');
      document.documentElement.style.setProperty('--\(AppletFormat.scriptName)-titlebar-inset', '\(inset)px');
      """
  }
  public static func addDragStrip(_ options: NoodletWindowOptions, to configuration: WKWebViewConfiguration) {
    configuration.userContentController.addUserScript(WKUserScript(
      source: dragStripScript(options), injectionTime: .atDocumentStart, forMainFrameOnly: true))
  }
  public static func apply(
    _ options: NoodletWindowOptions, to window: NSWindow, content: NSView,
    size: CGSize, key: String, remember: Bool
  ) {
    if !options.resizable { window.styleMask.remove(.resizable) }
    window.level = options.type != .standard ? .floating : .normal
    if options.type != .standard { window.collectionBehavior.insert(.fullScreenAuxiliary) }
    // Titled windows get this from AppKit.
    if options.cornerRadius != nil && options.type == .standard { window.collectionBehavior.insert(.fullScreenPrimary) }
    let ownTitlebar = options.titlebar == .none
    if options.titlebar != .visible || options.type == .preview {
      window.titleVisibility = .hidden
      window.titlebarAppearsTransparent = true
      window.styleMask.insert(.fullSizeContentView)
      window.isMovableByWindowBackground = true
    }
    if options.titlebar == .tall {
      window.toolbar = TallBar(in: window)
      window.toolbarStyle = .unified
      window.titlebarSeparatorStyle = .none
    }
    // Hidden, not removed, so the window keeps its actions and their shortcuts.
    if ownTitlebar {
      for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        window.standardWindowButton(button)?.isHidden = true
      }
    }
    if options.background != .opaque {
      window.isOpaque = false
      window.backgroundColor = .clear
    }
    var root = content
    if options.background == .translucent {
      let effect = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
      effect.material = .hudWindow
      effect.blendingMode = .behindWindow
      effect.state = .active
      content.frame = effect.bounds
      content.autoresizingMask = [.width, .height]
      effect.addSubview(content)
      root = effect
    }
    if let radius = options.cornerRadius, radius > 0 {
      window.isOpaque = false
      window.backgroundColor = .clear
      root = WindowShapeView(root, radius: radius, filled: options.background == .opaque)
    }
    window.contentView = root
    window.contentMinSize = CGSize(
      width: CGFloat(options.minWidth ?? 120), height: CGFloat(options.minHeight ?? 120))
    window.contentMaxSize = CGSize(
      width: CGFloat(options.maxWidth ?? 4096), height: CGFloat(options.maxHeight ?? 4096))
    window.setContentSize(size)
    window.center()
    if remember && options.rememberFrame {
      let name = "Noodlet.\(key)"
      window.setFrameUsingName(name)
      window.setFrameAutosaveName(name)
      // A manifest update can tighten limits after a frame was saved.
      let current = window.contentRect(forFrameRect: window.frame).size
      window.setContentSize(options.size(width: Int(current.width), height: Int(current.height)))
    }
  }
}

/// An empty toolbar, for which macOS lowers the window's buttons to the middle of a taller bar. Full
/// screen has no buttons to lower and would show it as an empty bar over the page. It comes back only
/// once full screen has closed; any sooner, macOS hides it again.
@MainActor private final class TallBar: NSToolbar {
  private var observers: [NSObjectProtocol] = []
  init(in window: NSWindow) {
    super.init(identifier: "tall")
    allowsUserCustomization = false
    allowsDisplayModeCustomization = false
    observers = [(NSWindow.willEnterFullScreenNotification, false), (NSWindow.didExitFullScreenNotification, true)].map { name, shown in
      NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.isVisible = shown }
      }
    }
  }
  isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}

extension WindowPresentation {
  /// Takes the window off screen while its noodlet runs on. Full screen has to end first, or its empty space stays.
  public static func putAway(_ window: NSWindow, then done: @escaping @MainActor () -> Void = {}) {
    guard window.styleMask.contains(.fullScreen) else {
      window.orderOut(nil)
      return done()
    }
    var observer: NSObjectProtocol?
    observer = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
      MainActor.assumeIsolated {
        observer.map(NotificationCenter.default.removeObserver)
        window.orderOut(nil)
        done()
      }
    }
    window.toggleFullScreen(nil)
  }
  /// What a noodlet's own window buttons do. False while the window is out of sight.
  public static func perform(_ action: String, on window: NSWindow) throws -> Bool {
    guard ["close", "minimize", "zoom", "toggleFullScreen"].contains(action) else {
      throw AppletError("Unknown window action.")
    }
    guard window.isVisible else { return false }
    switch action {
    case "close": window.performClose(nil)
    case "minimize": window.miniaturize(nil)
    case "zoom": window.zoom(nil)
    default: window.toggleFullScreen(nil)
    }
    return true
  }
}

/// What a page asks of the window it is in: to drag it, and to act as its buttons.
@MainActor public final class NoodletWindowActions {
  private let window: NSWindow
  private let mini: NoodletMini
  private let casting: () -> Bool
  private var press: NSEvent?
  private var monitor: Any?

  /// `casting` says whether the window is full screen on another display, where it has no mini window.
  public init(_ window: NSWindow, mini: NoodletMini, casting: @escaping () -> Bool) {
    self.window = window
    self.mini = mini
    self.casting = casting
    monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      if event.window === self?.window { self?.press = event }
      return event
    }
  }

  public func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    press = nil
  }

  /// Uses up the person's last click in the window, for what a page may do only when they ask. The page cannot make one:
  /// its own events, and those of a person watching from another device, never come through here.
  public func takeClick() throws {
    guard window.isVisible, window.alphaValue > 0, let press, ProcessInfo.processInfo.systemUptime - press.timestamp < 5 else {
      throw AppletError("Showing a file in Finder needs a click in this \(AppletFormat.noun)'s window.")
    }
    self.press = nil
  }

  public func perform(_ operation: String, body: [String: Any]) throws -> Any {
    switch operation {
    case "dragWindow":
      guard window.isVisible, let press, press.window === window,
        ProcessInfo.processInfo.systemUptime - press.timestamp < 1 else {
        throw AppletError("Window dragging requires a current user mouse-down inside this \(AppletFormat.noun).")
      }
      self.press = nil
      window.performDrag(with: press)
      return true
    case "window":
      let action = body["action"] as? String ?? ""
      if ["mini", "expand"].contains(action) {
        guard mini.available else { throw AppletError("Declare window.mini in noodlet.json first.") }
        guard window.isVisible, window.alphaValue > 0, !casting() else { return false }
        return action == "mini" ? mini.shrink() : mini.expand()
      }
      // Full screen and zoom are the noodlet's own window's, not its mini one's.
      if ["zoom", "toggleFullScreen"].contains(action) { mini.expand() }
      return try WindowPresentation.perform(action, on: window)
    default: throw NoodletPage.unknownOperation
    }
  }
}

/// WebKit passes a key the page did not cancel back up to the window, where AppKit beeps, so a game
/// reading the arrow keys without preventDefault beeped on every press. Escape comes back as a
/// cancel command instead, which AppKit beeps at too. The page had the key either way.
@MainActor private func pageHasKeys(in window: NSWindow) -> Bool {
  var view = window.firstResponder as? NSView
  while let current = view, !(current is WKWebView) { view = current.superview }
  return view != nil
}

/// What WebKit sends for a shortcut the page did not use, which AppKit then offers the menus. Kept
/// from it, ⌘Q, ⌘W and every other shortcut did nothing while a noodlet had the keyboard.
private let menuShortcut = Selector(("noop:"))

@MainActor private class PageWindow: NSWindow {
  // Play removes the title bar while this window fills the screen.
  override var canBecomeKey: Bool { !styleMask.contains(.titled) || super.canBecomeKey }
  override func performClose(_ sender: Any?) {
    if styleMask.contains(.titled) { super.performClose(sender) }
    else if delegate?.windowShouldClose?(self) != false { close() }
  }

  override func noResponder(for eventSelector: Selector) {
    if eventSelector != #selector(NSResponder.keyDown(with:)) || !pageHasKeys(in: self) { super.noResponder(for: eventSelector) }
  }
  override func doCommand(by selector: Selector) {
    if selector == menuShortcut || !pageHasKeys(in: self) { super.doCommand(by: selector) }
  }
}

@MainActor private final class PagePanel: NSPanel {
  // Play removes the title bar while this window fills the screen.
  override var canBecomeKey: Bool { !styleMask.contains(.titled) || super.canBecomeKey }
  override func performClose(_ sender: Any?) {
    if styleMask.contains(.titled) { super.performClose(sender) }
    else if delegate?.windowShouldClose?(self) != false { close() }
  }

  override func noResponder(for eventSelector: Selector) {
    if eventSelector != #selector(NSResponder.keyDown(with:)) || !pageHasKeys(in: self) { super.noResponder(for: eventSelector) }
  }
  override func doCommand(by selector: Selector) {
    if selector == menuShortcut || !pageHasKeys(in: self) { super.doCommand(by: selector) }
  }
}

/// A noodlet window with a cornerRadius: no title bar, yet it takes the keyboard and closes with ⌘W.
@MainActor private final class UntitledWindow: PageWindow {
  override var canBecomeMain: Bool { true }
}

/// Clips a noodlet window to its cornerRadius, over the window background when opaque.
/// Full screen is square, like the screen.
@MainActor private final class WindowShapeView: NSView {
  private let radius: CGFloat
  private let filled: Bool
  init(_ content: NSView, radius: CGFloat, filled: Bool) {
    self.radius = radius
    self.filled = filled
    super.init(frame: content.frame)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    content.frame = bounds
    content.autoresizingMask = [.width, .height]
    addSubview(content)
    shape()
  }
  required init?(coder: NSCoder) { nil }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() { layer?.backgroundColor = filled ? NSColor.windowBackgroundColor.cgColor : nil }
  override func layout() {
    super.layout()
    shape()
  }
  private func shape() {
    let radius = window?.styleMask.contains(.fullScreen) == true ? 0 : radius
    // Material behind the window is shaped only by its mask.
    if let effect = subviews.first as? NSVisualEffectView {
      effect.maskImage = radius > 0 ? Self.mask(radius) : nil
    } else {
      layer?.cornerRadius = radius
    }
    window?.invalidateShadow()
  }
  private static func mask(_ radius: CGFloat) -> NSImage {
    let side = radius * 2 + 1
    let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }
}
#endif
