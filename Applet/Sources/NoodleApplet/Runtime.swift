// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import NoodletRuntime

extension NoodletSession {
  /// The noodlet's page and window on this Mac, while it is up.
  var web: WebRunner? { page as? WebRunner }
}

extension SurfaceStreamer: @retroactive NoodletLiveView {}

/// An app's own library. Its broker calls the runtime directly, without registering a
/// socket, installing examples or searching a different app's workspaces.
@MainActor final class EmbeddedAppletHost {
  let library: AppletLibrary
  let runtime: AppletRuntime

  init(root: URL, agents: URL, defaults: UserDefaults = .standard) throws {
    library = AppletLibrary(root: root, defaults: defaults, installExamples: false,
                            botFolders: [BotFolder(url: agents, isHub: false)])
    if let error = library.error { throw AppletError(error) }
    runtime = AppletRuntime(library: library, defaults: defaults, embedded: true)
  }

  func call(_ request: AppletRequest) async -> AppletResponse {
    guard request.viewer == nil else { return AppletResponse(error: "Only the host may open a viewer.") }
    return await runtime.perform(request)
  }

  /// Only the personal Hub holds this connection. Bot tools use call(_:).
  func hub(_ request: AppletRequest) async throws -> AppletResponse {
    let refused = AppletError("This operation is unavailable in embedded applets.")
    guard request.agentID == nil, request.path == nil, request.includePreview != true else { throw refused }
    // Rebuild each request using only what this host accepts from its own Hub.
    var local = AppletRequest(request.operation)
    switch request.operation {
    case .list: break
    case .info:
      guard let id = request.noodletID else { throw refused }
      local.noodletID = id
      local.owner = request.owner
    case .open:
      guard let id = request.noodletID, request.owner == nil, request.mode == "background",
            request.forPerson == true, request.viewer == nil, request.streamed == nil else { throw refused }
      local.noodletID = id
      local.mode = "background"
      local.forPerson = true
      local.viewer = AppletStoreContext(storeID: UUID(), localOwner: true)
      local.streamed = false
      // The phone sends its exact layout in points on attaching the surface.
      local.width = 390
      local.height = 844
    case .close:
      guard request.owner == nil, let id = request.sessionID, runtime.dispatcher.localViewer(id) != nil else { throw refused }
      local.sessionID = id
    default: throw refused
    }
    return try await runtime.perform(local).checked()
  }

  func surface(_ request: AppletRequest) async throws -> SurfaceSocket {
    guard request.operation == .surfaceStream, request.owner == nil, request.agentID == nil,
          let id = request.sessionID, let session = runtime.dispatcher.localViewer(id), session.liveView == nil else {
      throw AppletError("Open this applet on the Hub first.")
    }
    var ends: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw AppletError("Could not open a live view.") }
    let host = SurfaceSocket(fd: ends[0]), viewer = SurfaceSocket(fd: ends[1])
    do {
      _ = try await runtime.perform(AppletRequest(.surfaceStream, sessionID: id), surface: host).checked()
      return viewer
    } catch {
      host.close()
      viewer.close()
      throw error
    }
  }

  func shutdown() { runtime.shutdown() }
}

/// This Mac's own part around the dispatcher: who may call, its windows, what an embedding app leaves out,
/// and what the person does in the app. What a request does is the dispatcher's, the same on every host.
@MainActor final class AppletRuntime: ObservableObject {
  /// The caller an embedding app's own requests have.
  private static let embedder = "embedded"
  let library: AppletLibrary
  let dispatcher: AppletDispatcher
  var sessions: [UUID: NoodletSession] { dispatcher.sessions }
  @Published var error: String? { didSet { errorSettingsURL = nil } }
  private(set) var errorSettingsURL: URL?
  /// The noodlet whose window is key, which File > Show in Finder reveals.
  @Published private(set) var frontPackage: NoodletPackage?
  private var server: AppletConnectionServer?
  private let embedded: Bool
  private enum PlayRequest { case opening, cancelled, running(UUID) }
  private var playRequests: [UUID: PlayRequest] = [:]
  init(library: AppletLibrary, defaults: UserDefaults = .standard, embedded: Bool = false) {
    self.embedded = embedded
    self.library = library
    let identity = AppletBuildIdentity.current
    dispatcher = AppletDispatcher(
      library: library, engine: WebKitEngine(defaults: defaults, caches: AppletStorage.caches(of: library.root), offline: embedded),
      callers: .init(noodle: embedded ? Self.embedder : identity.noodleID, hub: identity.hubID),
      authorize: {
        if embedded {
          return $0.manifest.permissions?.isEmpty == false ? "Offline applets cannot request device or network permissions." : nil
        }
        return await AppletPermissions.authorize($0, defaults: defaults)
      },
      permissions: {
        embedded ? $0.manifest.permissions?.reduce(into: [:]) { $0[$1] = "denied" } : AppletPermissions.status($0, defaults: defaults)
      },
      recorder: { url, size, film in
        NoodletRecorder(url: url, film: film, writer: try AppletVideoWriter(url: url, size: size, filmed: film != nil))
      },
      liveView: Self.liveView,
      capabilities: ["inspect", "eval", "synthetic-input", "screenshot", "silent-video", "storage", "foreground-file-dialogs"])
    dispatcher.allows = { owner, noodlet in identity.noodlet(ofApp: owner) == noodlet }
    if embedded {
      dispatcher.presented = { session, _ in library.remember(session.package) }
    } else {
      dispatcher.preview = { PreviewCache.file(for: $0.url) }
      dispatcher.presented = { session, png in try PreviewCache.save(png, for: session.package.url) }
    }
    dispatcher.presenting = { [weak self] session, request in try await self?.film(session, for: request) }
    dispatcher.changed = { [weak self] in self?.objectWillChange.send() }
    dispatcher.prepared = { [weak self] session in
      // Someone may have started watching before the page was there.
      if let streamer = session.liveView as? SurfaceStreamer { Self.passNotices(of: session, to: streamer) }
      if !embedded { session.web?.revealRoot = session.dataRoot }
      session.web?.castChanged = { self?.objectWillChange.send() }
      session.web?.annotate = { [weak session] event in session.map { Self.annotate(event, in: $0) } ?? false }
    }
    for change in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      NotificationCenter.default.addObserver(forName: change, object: nil, queue: .main) { [weak self] note in
        let key = change == NSWindow.didBecomeKeyNotification
        MainActor.assumeIsolated {
          guard let self else { return }
          let package = self.package(showing: note.object as? NSWindow)
          if key { self.frontPackage = package } else if package != nil { self.frontPackage = nil }
        }
      }
    }
    // Play On lists the displays, and AirPlay adds and removes a TV while Applet runs.
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.objectWillChange.send() } }
  }
  /// Sets the short video a presented noodlet's install page plays: the one its bot gives, or else what the noodlet
  /// shows in the seconds after this, or while it runs the bot's script, in slow motion. Only one the person can
  /// publish has any use for it.
  private func film(_ session: NoodletSession, for request: AppletRequest) async throws {
    if let picture = request.picture, NSBitmapImageRep(data: picture) == nil {
      throw AppletError("The picture could not be read. Use a PNG.")
    }
    guard !embedded, !library.isHub(session.package.url) else { return }
    let take = try request.text.map { try dispatcher.take($0, in: session) }
    if take != nil, session.recording != nil { throw AppletError("Recording is already active.") }
    if take != nil, session.testClock { throw AppletError("--script needs a session without --test-clock.") }
    let clip = library.clip(of: session.package.key), captures = library.root.appendingPathComponent("Captures")
    for folder in [clip.deletingLastPathComponent(), captures] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let raw = captures.appendingPathComponent("\(UUID().uuidString).mp4")
    await session.stopFilming()
    if let given = request.video {
      defer { try? FileManager.default.removeItem(at: raw) }
      try given.write(to: raw)
      return try await AppletVideoWriter.clip(of: raw, to: clip)
    }
    // The one before showed the noodlet as it was.
    try? FileManager.default.removeItem(at: clip)
    guard session.recording == nil, !session.testClock else { return }
    let film = session.film(slowed: 2)
    let recording = NoodletRecorder(
      url: raw, film: film, writer: try AppletVideoWriter(url: raw, size: session.size, filmed: film != nil))
    let width = Int(session.size.width)
    recording.start(
      picture: { [weak session] in
        guard let session else { throw AppletError("Session ended.") }
        return try await session.picture(width: width)
      }, duration: take == nil ? AppletVideoWriter.clipLength : AppletVideoWriter.longestClip, take: take)
    session.previewing = Task { [weak session] in
      await recording.played()
      let whole = !Task.isCancelled
      do {
        try await recording.finish()
        if let freezes = recording.freezes { session?.log.append("recording", freezes) }
        if whole, !Task.isCancelled { try await AppletVideoWriter.clip(of: raw, to: clip) }
      } catch { session?.log.append("recording", "No video of what it showed when presented: \(error.localizedDescription)") }
      try? FileManager.default.removeItem(at: raw)
      session?.previewing = nil
    }
  }
  /// A session's live view: its page as WebKit draws it, and what viewers do delivered as the
  /// dispatcher delivers it on every host.
  private static func liveView(of session: NoodletSession, in dispatcher: AppletDispatcher) -> any NoodletLiveView {
    let streamer = SurfaceStreamer(capture: { [weak session] in
      guard let session else { return nil }
      guard let web = try session.runningPage() as? WebRunner else { return nil }
      return (try await web.surface(), session.isLocalViewer ? web.web.bounds.size : session.size)
    }, canPaste: { true }, apply: { [weak session, weak dispatcher] input in
      guard let session, let dispatcher else { throw CocoaError(.featureUnsupported) }
      try await dispatcher.deliver(input, to: session)
    })
    if session.isLocalViewer {
      streamer.resizeViewport = { [weak session] size in
        await session?.web?.resizeViewport(size) ?? true
      }
    }
    streamer.watchingChanged = { [weak session] _ in session?.watchingChanged() }
    passNotices(of: session, to: streamer)
    return streamer
  }
  /// Shows whoever watches live what the page's window says of it, such as that it is not responding.
  private static func passNotices(of session: NoodletSession, to streamer: SurfaceStreamer) {
    guard let activity = session.web?.page.activity else { return }
    streamer.notice = activity.notice
    activity.noticeChanged = { [weak streamer] in streamer?.notice = $0 }
  }
  /// Tells Noodle that a key pressed in the noodlet asks it to annotate, if it does.
  private static func annotate(_ event: NSEvent, in session: NoodletSession) -> Bool {
    guard let annotation = session.annotation,
      let kind = annotation.region?.matches(event) == true ? "region"
        : annotation.selection?.matches(event) == true ? "selection" : nil
    else { return false }
    // Noodle comes in front only with the keyboard handed over, or its first click would only bring it there.
    NSApp.yieldActivation(toApplicationWithBundleIdentifier: annotation.application)
    DistributedNotificationCenter.default().postNotificationName(
      .init("\(annotation.notification).\(kind)"), object: session.id.uuidString, userInfo: nil,
      deliverImmediately: true)
    return true
  }
  /// The running window a noodlet can play on another display.
  func castTarget(for key: String) -> NoodletCastTarget? {
    sessions.values.lazy.filter { $0.package.key == key }.compactMap(\.web).first
  }
  /// The running noodlet whose window is key, for the Window menu.
  var frontRunner: WebRunner? {
    frontPackage.flatMap { front in sessions.values.first { $0.package.key == front.key && $0.web?.window.isKeyWindow == true }?.web }
  }
  func package(showing window: NSWindow?) -> NoodletPackage? {
    guard let window else { return nil }
    return sessions.values.first { $0.web?.window === window }?.package
  }
  func startServer() {
    guard !embedded else { return }
    for entry in library.entries {
      let thumbnail = library.root.appendingPathComponent("Thumbnails/\(entry.id).png")
      if let data = try? Data(contentsOf: thumbnail) {
        try? PreviewCache.save(data, for: entry.package.url)
      }
    }
    do {
      server = try AppletConnectionServer(
        socket: AppletConnection.socketURL(), team: AppletConnection.signingTeam(),
        apps: { [root = library.root] in NoodletApps.made(in: root) },
        handler: { [weak self] request, identity in
          await self?.handle(request, identity: identity)
            ?? AppletResponse(error: "Noodle Applet is shutting down.")
        },
        surface: { [weak self] request, identity, socket in
          await self?.handle(request, identity: identity, surface: socket)
            ?? AppletResponse(error: "Noodle Applet is shutting down.")
        })
    } catch { self.error = error.localizedDescription }
  }
  func handle(_ input: AppletRequest, identity: String, surface socket: SurfaceSocket? = nil) async -> AppletResponse {
    // Only a Mac has noodlets' own apps, so a server has no such caller.
    if !embedded, let noodlet = AppletBuildIdentity.current.noodlet(ofApp: identity) {
      // A noodlet's own app runs its page from its files, and keeps its data here; whatever else
      // it asks for, or whichever noodlet it names, it gets only that.
      guard [.archive, .artifact, .store, .reveal].contains(input.operation) else {
        return AppletResponse(error: "This app only reaches its own \(AppletFormat.noun).", errorCode: "app-only-its-noodlet")
      }
      var request = input
      request.noodletID = input.operation == .artifact ? nil : noodlet
      request.path = nil
      request.owner = identity
      if input.operation == .reveal { return reveal(input.text ?? "", of: noodlet) }
      return await perform(request, caller: identity)
    }
    guard !embedded, AppletBuildIdentity.current.clientIDs.contains(identity) else {
      var response = AppletResponse(error: "The caller belongs to a different Applet environment.")
      response.errorCode = "environment-mismatch"
      return response
    }
    if let id = input.cancelPlay {
      guard identity == AppletBuildIdentity.current.noodleID, input.operation == .close, input.owner == nil else {
        return AppletResponse(error: "Only Noodle can cancel its Play launch.")
      }
      switch playRequests[id] {
      case .opening: playRequests[id] = .cancelled
      case .running(let session): sessions[session]?.web?.leavePlay()
      case .cancelled, nil: break
      }
      return AppletResponse()
    }
    if input.operation == .list, identity == AppletBuildIdentity.current.noodleID {
      var response = await perform(input, caller: identity, surface: socket)
      response.features = (response.features ?? []) + [AppletResponse.playFeature]
      return response
    }
    guard let display = input.playDisplay else { return await perform(input, caller: identity, surface: socket) }
    guard identity == AppletBuildIdentity.current.noodleID, input.operation == .open, input.mode == "foreground", input.owner == nil else {
      return AppletResponse(error: "Only Noodle can open Play on this display.")
    }
    let launch = input.id
    guard playRequests[launch] == nil else { return AppletResponse(error: "Play is already opening this game.") }
    playRequests[launch] = .opening
    let existing = Set(sessions.keys)
    var response = await PlayAlert.$display.withValue(display) {
      await perform(input, caller: identity, surface: socket)
    }
    let state = playRequests.removeValue(forKey: launch)
    if case .cancelled = state {
      discardPlay(response, existing: existing)
      NSApp.yieldActivation(toApplicationWithBundleIdentifier: identity)
      return AppletResponse(error: "Play cancelled.")
    }
    guard response.error == nil, let session = response.sessionID else {
      NSApp.yieldActivation(toApplicationWithBundleIdentifier: identity)
      return response
    }
    do {
      try beginPlay(response, display: display) { [weak self] in
        self?.playRequests[launch] = nil
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: identity)
        DistributedNotificationCenter.default().postNotificationName(
          PlayWindow.gameEnded, object: launch.uuidString, userInfo: nil, deliverImmediately: true)
      }
      playRequests[launch] = .running(session)
      response.playProcessID = ProcessInfo.processInfo.processIdentifier
      return response
    } catch { return AppletResponse(error: error.localizedDescription) }
  }

  /// A slow launch must not take focus after cancellation. Never stop an older
  /// session or a game another launch has since taken over.
  func discardPlay(_ response: AppletResponse, existing: Set<UUID>) {
    guard let id = response.sessionID, !existing.contains(id), let session = sessions[id],
          session.web?.isPlaying != true else { return }
    session.web?.window.close()
  }

  /// A local launch and a request from Noodle use the very same game window.
  func beginPlay(_ response: AppletResponse, display: UInt32, ended: @escaping () -> Void) throws {
    guard let id = response.sessionID, let runner = sessions[id]?.web else {
      throw AppletError("The game closed before it could start.")
    }
    let screen = NSScreen.screens.first { ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == display }
    guard let screen = screen ?? NSScreen.main else { throw AppletError("There is no screen to play on.") }
    try runner.startPlay(on: screen, ended: ended)
  }

  /// Shows what a noodlet's own app asks for in Finder. No other caller reaches this, so nobody opens Finder from another device.
  private func reveal(_ path: String, of noodlet: UUID) -> AppletResponse {
    do {
      let data = try NoodletSession.dataRoot(of: library.package(for: noodlet), test: false, root: library.root)
      var response = AppletResponse()
      response.stored = .bool(try NoodletFiles.reveal(path, in: data))
      return response
    } catch { return AppletResponse(error: error.localizedDescription) }
  }

  fileprivate func perform(_ request: AppletRequest, caller: String? = nil, surface socket: SurfaceSocket? = nil) async -> AppletResponse {
    if embedded && request.operation.isAppOnly && request.operation != .idle && !(request.operation.isSurface && socket != nil) {
      return AppletResponse(error: "This operation is unavailable in embedded applets.")
    }
    if let path = request.path, AppletBuildIdentity.document(URL(fileURLWithPath: path)) != .current {
      return AppletResponse(error: "Use a .\(AppletBuildIdentity.current.fileExtension) package in this environment.",
                            errorCode: "environment-mismatch")
    }
    return await dispatcher.perform(request, caller: caller ?? Self.embedder, surface: socket)
  }
  /// Whether any session of the noodlet is up, seen or not.
  func isRunning(_ key: String) -> Bool { dispatcher.isRunning(key) }
  func stop(_ key: String) { dispatcher.stop(key) }
  func open(_ package: NoodletPackage) {
    Task { await openAsking(package) }
  }
  /// Asks the user whether to close a bot's test session, given what Applet says about it.
  var confirmClosingTestSession: (String) async -> Bool = AppletRuntime.askToCloseTestSession
  /// Opens a noodlet the user clicked, asking first whether to close a test session in its way.
  @discardableResult func openAsking(_ package: NoodletPackage) async -> AppletResponse {
    var response = await openInForeground(package)
    if response.errorCode == "test-session-open", let question = response.error {
      guard await confirmClosingTestSession(question), !Task.isCancelled else { return response }
      response = await openInForeground(package, closingTestSession: true)
    }
    if let error = response.error {
      self.error = error
      errorSettingsURL = AppletPermissions.settingsURL(for: response.failure)
    }
    return response
  }
  static func askToCloseTestSession(_ text: String) async -> Bool {
    let alert = NSAlert()
    alert.messageText = "Open this \(AppletFormat.noun)?"
    alert.informativeText = text
    alert.addButton(withTitle: "Open")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate(ignoringOtherApps: true)
    return await PlayAlert.ask(alert)
  }
  /// The user clicking a noodlet asks to see and hear it. A session the agent left out of sight
  /// cannot be given the audio output or the user's data after the fact; a test session makes
  /// way for one that starts in the foreground when `closingTestSession`.
  func openInForeground(_ package: NoodletPackage, closingTestSession: Bool = false) async -> AppletResponse {
    var request = AppletRequest(.open)
    request.path = package.url.path
    request.mode = "foreground"
    request.owner = "local"
    if closingTestSession { request.closeTestSession = true }
    return await perform(request, caller: embedded ? nil : AppletBuildIdentity.current.noodleID)
  }
  func shutdown() { dispatcher.shutdown() }
}
