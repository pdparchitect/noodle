// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import NoodletRuntime
import OSLog
import Surface
import SwiftUI
import WebKit

/// One noodlet as an app of its own. It holds none of the noodlet: Noodle Applet gives it the files
/// each time it opens, and keeps the data and secrets.
@main struct NoodletApp: App {
  @NSApplicationDelegateAdaptor private var delegate: NoodletAppDelegate

  var body: some Scene {
    // The noodlet's window is AppKit's, made as Applet makes it; this only brings the menus.
    Settings { EmptyView() }.commands {
      CommandGroup(replacing: .appSettings) {}
      CommandGroup(replacing: .help) {}
      NoodletAppCommands(run: delegate.run)
    }
  }
}

private struct NoodletAppCommands: Commands {
  @ObservedObject var run: NoodletAppRun
  var body: some Commands {
    // SwiftUI brings a Close only with windows of its own.
    CommandGroup(replacing: .newItem) {
      if let cast = run.cast {
        NoodletCastMenu(target: cast)
        Divider()
      }
      Button("Close") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
    }
    NoodletMenuCommands(run.page)
    CommandGroup(after: .windowSize) {
      if let mini = run.mini, mini.available { NoodletMiniToggle(mini, enabled: run.cast?.isCasting != true) }
    }
  }
}

@MainActor final class NoodletAppDelegate: NSObject, NSApplicationDelegate {
  let run = NoodletAppRun()

  func applicationDidFinishLaunching(_ notification: Notification) {
    Task {
      do { try await run.start() } catch { fail(error.localizedDescription) }
    }
    run.failed = { [weak self] in self?.fail($0) }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !run.hides }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { run.reopen() }
    return true
  }

  /// The noodlet's own items, above the ones macOS adds. Choosing one leaves the window as it is.
  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { run.page?.dockMenu() }

  func applicationWillTerminate(_ notification: Notification) { run.stop() }

  private func fail(_ message: String) {
    let alert = NSAlert()
    alert.messageText = "\(NoodletAppRun.name) could not open"
    alert.informativeText = message
    alert.runModal()
    NSApp.terminate(nil)
  }
}

/// The noodlet's data and secrets, each call going to Noodle Applet.
private struct AppletStore: NoodletStore {
  let noodlet: UUID
  let provider: AppletProvider
  func perform(_ call: NoodletStoreCall) async throws -> NoodletValue {
    var request = AppletRequest(.store)
    request.noodletID = noodlet
    request.store = call
    guard let stored = try await provider.call(request).checked().stored else { throw AppletError("The noodlet’s data did not answer.") }
    return stored
  }
}

/// The noodlet's page in the window its manifest asks for.
@MainActor final class NoodletAppRun: NSObject, ObservableObject, NoodletPageHost, NSWindowDelegate {
  static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Noodlet"
  var failed: ((String) -> Void)?
  private(set) var page: NoodletPage?
  private var window: NSWindow?
  private(set) var mini: NoodletMini?
  private(set) var cast: NoodletCast?
  private var actions: NoodletWindowActions?
  private let gamepad = HardwareGamepad()
  private var id: UUID?
  private let provider = AppletProvider(missing: "Install \(AppletBuildIdentity.current.appName) to open \(NoodletAppRun.name).")
  private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "noodlet", category: "page")

  func start() async throws {
    guard let id = AppletBuildIdentity.current.noodlet(ofApp: Bundle.main.bundleIdentifier ?? "") else {
      throw AppletError("This app was not made by Noodle Applet.")
    }
    self.id = id
    let provider = provider
    var request = AppletRequest(.archive)
    request.noodletID = id
    let archive = try await provider.call(request).checked()
    guard let artifact = archive.artifactID, let revision = archive.revision else { throw AppletError("The noodlet arrived damaged.") }
    let root = try await NoodletCache(root: URL.cachesDirectory.appendingPathComponent("Noodlet")).package(id, revision: revision, packingPause: .milliseconds(50)) { offset in
      var piece = AppletRequest(.artifact)
      piece.artifactID = artifact
      piece.offset = offset
      let read = try await provider.call(piece).checked()
      return (read.data ?? Data(), read.byteCount ?? 0)
    }
    let (page, _) = try await NoodletDeviceHost.page(
      id, from: root, store: AppletStore(noodlet: id, provider: provider), dataStore: .default(), features: ["files", "window", "menu", "reveal"],
      log: { Self.log.notice("\($0, privacy: .public): \($1, privacy: .private)") },
      configure: { configuration, manifest in
        configuration.preferences.inactiveSchedulingPolicy = .none
        WindowPresentation.addDragStrip(manifest.window ?? NoodletWindowOptions(), to: configuration)
      },
      ask: NoodletDeviceHost.ask)
    page.host = self
    page.menusChanged = { [weak self] in self?.objectWillChange.send() }
    page.failed = { [weak self] in self?.failed?($0) }
    self.page = page
    show(page, id: id)
    try await page.load()
  }

  private func show(_ page: NoodletPage, id: UUID) {
    let options = page.manifest.window ?? NoodletWindowOptions(), size = options.size()
    let window = WindowPresentation.make(options, size: size)
    self.window = window
    window.delegate = self
    let key = id.uuidString.lowercased(), mini = NoodletMini(window, options: options, key: key, remember: true)
    mini.changed = { [weak self, weak page] mini in
      self?.objectWillChange.send()
      page?.tellMini(mini)
    }
    self.mini = mini
    let cast = NoodletCast(window, mini: mini)
    cast.changed = { [weak self] in self?.objectWillChange.send() }
    self.cast = cast
    // Play On lists the displays, and AirPlay adds and removes a TV while the noodlet runs.
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.objectWillChange.send() } }
    actions = NoodletWindowActions(window, mini: mini, casting: { [cast] in cast.isCasting })
    window.title = page.manifest.title
    if options.background != .opaque { _ = page.seeThrough() }
    WindowPresentation.apply(options, to: window, content: page.web, size: size, key: key, remember: true)
    if let controls = page.manifest.controls {
      gamepad.attach(controls, in: window) { [weak page] change in
        guard let page, let script = PageKeys.script(for: .hold(key: change.key, pressed: change.pressed)) else { return }
        Task { _ = try? await page.evaluate(script) }
      }
    }
    window.makeKeyAndOrderFront(nil)
    objectWillChange.send()
  }

  /// Whether the noodlet runs on once its window is closed.
  var hides: Bool { page?.manifest.window?.close == .hide }
  private var putAway = false

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard hides else { return true }
    putAway = true
    page?.tellHidden(true)
    WindowPresentation.putAway(sender) { [weak self] in _ = self?.mini?.expand() }
    return false
  }

  /// Brings back the window the person closed, as a click in the Dock does.
  func reopen() {
    guard putAway else { return }
    putAway = false
    page?.tellHidden(false)
    window?.makeKeyAndOrderFront(nil)
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) { cast?.bringBack() }

  func perform(_ operation: String, body: [String: Any]) async throws -> Any {
    guard let actions else { throw NoodletPage.unknownOperation }
    if operation == "reveal" {
      // Applet keeps the data, so it is the one to show it, once this app has seen the click.
      try actions.takeClick()
      var request = AppletRequest(.reveal)
      request.noodletID = id
      request.text = body["path"] as? String
      return try await provider.call(request).checked().stored == .bool(true)
    }
    return try actions.perform(operation, body: body)
  }

  func stop() {
    mini?.rememberPlace()
    actions?.stop()
    gamepad.detach()
    page?.stop()
  }
}
