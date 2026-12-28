// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AppKit
import NoodletFormat
import SwiftUI

/// What a manifest made of a window, kept while the window is something else for a time.
@MainActor public struct NoodletWindowState {
  public let frame: CGRect
  private let styleMask: NSWindow.StyleMask
  private let minSize: CGSize
  private let maxSize: CGSize
  private let level: NSWindow.Level
  private let behavior: NSWindow.CollectionBehavior
  public init(_ window: NSWindow) {
    frame = window.frame
    styleMask = window.styleMask
    minSize = window.contentMinSize
    maxSize = window.contentMaxSize
    level = window.level
    behavior = window.collectionBehavior
  }
  public func restore(_ window: NSWindow, animate: Bool = false) {
    window.styleMask = styleMask
    window.contentMinSize = minSize
    window.contentMaxSize = maxSize
    window.level = level
    window.collectionBehavior = behavior
    window.setFrame(frame, display: true, animate: animate)
  }
}

/// Turns a noodlet's window into a small one that floats over other apps, in every space, and
/// back. It stays the same window with the same page, so a game or a song carries on.
@MainActor public final class NoodletMini {
  private let window: NSWindow
  private let size: CGSize?
  /// Where the mini window's place is kept, nil for a run that remembers nothing.
  private let frameName: String?
  public var changed: ((Bool) -> Void)?
  private struct Saved {
    let state: NoodletWindowState
    let titleVisibility: NSWindow.TitleVisibility
    let transparent: Bool
    let toolbar: NSToolbar?
    let buttons: [(NSButton, Bool)]
    let autosave: String
  }
  private var saved: Saved?
  private var controls: NoodletMiniControls?

  public init(_ window: NSWindow, options: NoodletWindowOptions, key: String, remember: Bool) {
    self.window = window
    size = options.mini.map { CGSize(width: $0.width, height: $0.height) }
    frameName = remember ? "Noodlet.\(key).mini" : nil
  }

  public var available: Bool { size != nil }
  public var isMini: Bool { saved != nil }
  /// Where the window goes back to, while it is mini.
  public var normalFrame: CGRect? { saved?.state.frame }

  @discardableResult public func shrink() -> Bool {
    guard let size, saved == nil, !window.styleMask.contains(.fullScreen) else { return false }
    let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
      .compactMap { window.standardWindowButton($0) }.map { ($0, $0.isHidden) }
    saved = Saved(
      state: NoodletWindowState(window), titleVisibility: window.titleVisibility,
      transparent: window.titlebarAppearsTransparent, toolbar: window.toolbar, buttons: buttons, autosave: window.frameAutosaveName)
    // The mini window's moves are not where the noodlet next opens.
    window.setFrameAutosaveName("")
    keepingFocus {
      if window.styleMask.contains(.titled) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.toolbar = nil
        for (button, _) in buttons { button.isHidden = true }
      }
      window.level = .floating
      window.collectionBehavior.remove(.fullScreenPrimary)
      window.collectionBehavior.insert([.fullScreenAuxiliary, .canJoinAllSpaces])
      window.contentMinSize = CGSize(width: 120, height: 120)
      window.contentMaxSize = CGSize(width: 4096, height: 4096)
    }
    window.setFrame(place(size), display: true, animate: animates)
    if let content = window.contentView {
      let controls = NoodletMiniControls(expand: { [weak self] in self?.expand() }, close: { [weak window] in window?.performClose(nil) })
      controls.frame = content.bounds
      controls.autoresizingMask = [.width, .height]
      content.addSubview(controls, positioned: .above, relativeTo: nil)
      self.controls = controls
    }
    changed?(true)
    return true
  }

  public func toggle() { if !expand() { shrink() } }

  @discardableResult public func expand() -> Bool {
    guard let saved else { return false }
    rememberPlace()
    self.saved = nil
    controls?.removeFromSuperview()
    controls = nil
    keepingFocus {
      window.titleVisibility = saved.titleVisibility
      window.titlebarAppearsTransparent = saved.transparent
      window.toolbar = saved.toolbar
      saved.state.restore(window, animate: animates)
      for (button, hidden) in saved.buttons { button.isHidden = hidden }
    }
    window.setFrameAutosaveName(saved.autosave)
    changed?(false)
    return true
  }

  public func rememberPlace() {
    if isMini, let frameName { window.saveFrame(usingName: frameName) }
  }

  private var animates: Bool {
    window.isVisible && window.alphaValue > 0 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  /// Where the person last left it, else the bottom trailing corner of the window's screen.
  private func place(_ size: CGSize) -> CGRect {
    if let frameName {
      let current = window.frame
      if window.setFrameUsingName(frameName, force: true) {
        let remembered = window.frame
        window.setFrame(current, display: false)
        return remembered
      }
    }
    let frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: size)).size
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
    return CGRect(origin: CGPoint(x: visible.maxX - frame.width - 20, y: visible.minY + 20), size: frame)
  }

  /// Changing a window's style drops keyboard focus, which a game needs back.
  private func keepingFocus(_ change: () -> Void) {
    let responder = window.firstResponder
    change()
    if let responder { window.makeFirstResponder(responder) }
  }
}

/// Close and Expand over the top leading corner of a mini window while the pointer is in it, so
/// there is always a way back, whatever the page draws. Every other click is the page's.
@MainActor final class NoodletMiniControls: NSView {
  let buttons: NSView
  var shown = false {
    didSet {
      guard shown != oldValue else { return }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.15
        buttons.animator().alphaValue = shown ? 1 : 0
      }
    }
  }

  init(expand: @escaping () -> Void, close: @escaping () -> Void) {
    let host = MiniButtonsHost(rootView: MiniButtons(expand: expand, close: close))
    host.safeAreaRegions = []
    buttons = host
    super.init(frame: .zero)
    buttons.alphaValue = 0
    buttons.translatesAutoresizingMaskIntoConstraints = false
    addSubview(buttons)
    NSLayoutConstraint.activate([
      buttons.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      buttons.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
    ])
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { nil }

  override func mouseEntered(with event: NSEvent) { shown = true }
  override func mouseExited(with event: NSEvent) { shown = false }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard shown, let hit = super.hitTest(point), hit !== self else { return nil }
    return hit
  }
}

/// Takes a click while another app is in front, which is when a mini window is used.
private final class MiniButtonsHost: NSHostingView<MiniButtons> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct MiniButtons: View {
  let expand: () -> Void
  let close: () -> Void
  var body: some View {
    HStack(spacing: 6) {
      button("Close", symbol: "xmark", action: close)
      button("Expand", symbol: "arrow.up.left.and.arrow.down.right", action: expand)
    }
  }
  private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 10, weight: .bold))
        .frame(width: 24, height: 24).background(.regularMaterial, in: Circle()).contentShape(Circle())
    }
    .buttonStyle(.plain).help(title).accessibilityLabel(title)
  }
}

/// Switches the noodlet in front between its mini window and its own.
@MainActor public struct NoodletMiniToggle: View {
  /// The menu bar keeps its items after the noodlet closes, so they must not keep it running.
  private weak var mini: NoodletMini?
  private let enabled: Bool
  public init(_ mini: NoodletMini?, enabled: Bool = true) {
    self.mini = mini
    self.enabled = enabled
  }
  public var body: some View {
    Toggle("Mini Player", isOn: Binding(
      get: { mini?.isMini == true }, set: { [weak mini] _ in mini?.toggle() }))
      .keyboardShortcut("m", modifiers: [.command, .control])
      .disabled(mini?.available != true || !enabled)
  }
}
#endif
