// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import Combine
import CryptoKit
import NoodletRuntime
import ProductIdentity

/// What makes noodlets' apps: Applet's helper, or a stand-in in tests.
@MainActor protocol NoodletAppMaker {
  /// Tells one version of the blank app from another.
  var runner: String { get }
  func make(_ request: NoodletAppRequest) async throws -> (app: URL, fingerprint: String)
  func has(_ noodlet: UUID) async throws -> Bool
  func remove(_ noodlet: UUID) async throws
  func isRunning(_ noodlet: UUID) -> Bool
}

/// The noodlets a person gave an app of their own in Applications. Each app follows its noodlet:
/// a new name or icon, or a new Noodle Applet, makes it again, and it goes when the noodlet does.
@MainActor final class InstalledApps {
  private let library: AppletLibrary
  private let maker: any NoodletAppMaker
  private var records: [UUID: NoodletApps.Record]
  private var watching: Set<AnyCancellable> = []
  /// Each change waits for the one before it.
  private var last: Task<Void, Never>?
  private let log = ProductLog(.applet, .lifecycle)
  /// Shows a new app in Finder. Replaced in tests.
  var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

  init(library: AppletLibrary, maker: (any NoodletAppMaker)? = nil) {
    self.library = library
    self.maker = maker ?? NoodletAppHelper()
    records = NoodletApps.records(in: library.root)
    publish()
  }

  func start() {
    let workspace = NSWorkspace.shared.notificationCenter
    library.$entries.map { _ in () }
      .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in () },
             // An open app is left as it is until it quits.
             workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification).filter {
               let app = $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
               return AppletBuildIdentity.current.noodlet(ofApp: app?.bundleIdentifier ?? "") != nil
             }.map { _ in () })
      .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
      .sink { [weak self] in Task { await self?.sync() } }
      .store(in: &watching)
  }

  /// Returns the new app.
  func add(_ entry: LibraryEntry) async throws -> URL {
    try await inTurn { try await self.make(self.library.linkID(for: entry.package), entry.package) }
  }

  func remove(_ entry: LibraryEntry) async throws {
    try await inTurn {
      let id = try self.library.linkID(for: entry.package)
      guard !self.maker.isRunning(id) else { throw AppletError("Quit “\(entry.title)” first, then remove it.") }
      try await self.maker.remove(id)
      try self.record(nil, for: id)
    }
  }

  /// What `AppletLibrary.appCommand` names: adds the noodlet's app and shows it in Finder, or removes the one it has.
  func toggle(_ entry: LibraryEntry) async throws {
    if library.installed.contains(entry.id) { try await remove(entry) } else { reveal(try await add(entry)) }
  }

  /// Brings every app up to date with its noodlet.
  func sync() async {
    guard !records.isEmpty else { return }
    try? await inTurn {
      for (id, record) in self.records where !self.maker.isRunning(id) {
        do {
          if !(try await self.maker.has(id)) {
            // The person deleted it.
            try self.record(nil, for: id)
          } else if !self.library.knows(id) {
            try await self.maker.remove(id)
            try self.record(nil, for: id)
          } else if let package = try? self.library.package(for: id), self.source(of: package) != record.source {
            _ = try await self.make(id, package)
          }
        } catch { self.log.error("Could not update a noodlet's app: \(error.localizedDescription)") }
      }
      self.publish()
    }
  }

  private func make(_ id: UUID, _ package: NoodletPackage) async throws -> URL {
    let manifest = package.manifest, source = source(of: package)
    guard let icon = NoodletIcon.file(manifest, package: package.url) else { throw AppletError("Could not draw the icon.") }
    let made = try await maker.make(NoodletAppRequest(
      noodlet: id, title: manifest.title, game: manifest.category == "games", permissions: manifest.permissions ?? [], icon: icon))
    try record(NoodletApps.Record(fingerprint: made.fingerprint, source: source), for: id)
    return made.app
  }

  private func record(_ record: NoodletApps.Record?, for id: UUID) throws {
    var next = records
    next[id] = record
    try NoodletApps.save(next, in: library.root)
    records = next
    publish()
  }

  private func publish() {
    let installed = Set(library.entries.filter { entry in
      (try? library.linkID(for: entry.package)).map { records[$0] != nil } ?? false
    }.map(\.id))
    if library.installed != installed { library.installed = installed }
  }

  /// Everything an app is made from.
  private func source(of package: NoodletPackage) -> String {
    let manifest = package.manifest
    let icon = (try? NoodletPath.child("icon.png", in: package.url)).flatMap { try? Data(contentsOf: $0) }
    let parts = [maker.runner, manifest.title, manifest.category == "games" ? "game" : "", (manifest.permissions ?? []).sorted().joined(separator: ","),
                 manifest.symbol ?? "", manifest.color ?? "", NoodletPackage.digest(icon ?? Data())]
    return NoodletPackage.digest(Data(parts.joined(separator: "\n").utf8))
  }

  private func inTurn<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
    let before = last
    let task = Task { @MainActor in
      await before?.value
      return try await work()
    }
    last = Task { _ = await task.result }
    return try await task.value
  }
}

/// Asks the helper in Applet's bundle, which runs only while it is asked.
@MainActor final class NoodletAppHelper: NoodletAppMaker {
  private(set) lazy var runner: String = {
    let app = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NoodletApp.app")
    return (try? NoodletAppBuilder.fingerprint(of: app)) ?? ""
  }()

  func isRunning(_ noodlet: UUID) -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: AppletBuildIdentity.current.appID(for: noodlet)).isEmpty
  }

  func make(_ request: NoodletAppRequest) async throws -> (app: URL, fingerprint: String) {
    let data = try JSONEncoder().encode(request)
    return try await ask { helper, answer in
      helper.make(data) { path, fingerprint, failure in
        guard let path, let fingerprint else { return answer(.failure(AppletError(failure ?? "Could not make the app."))) }
        answer(.success((URL(fileURLWithPath: path), fingerprint)))
      }
    }
  }

  func has(_ noodlet: UUID) async throws -> Bool {
    try await ask { helper, answer in helper.has(noodlet.uuidString) { answer(.success($0)) } }
  }

  func remove(_ noodlet: UUID) async throws {
    try await ask { helper, answer in
      helper.remove(noodlet.uuidString) { failure in answer(failure.map { .failure(AppletError($0)) } ?? .success(())) }
    }
  }

  /// One connection a question. XPC calls back once, with the answer or with why there is none.
  private func ask<T: Sendable>(_ question: (any NoodletAppMaking, @escaping @Sendable (Result<T, any Error>) -> Void) -> Void) async throws -> T {
    guard let team = Bundle.main.object(forInfoDictionaryKey: "NoodleSigningTeam") as? String, !team.isEmpty else {
      throw AppletError("Noodle Applet is not signed. Rebuild the signed app.")
    }
    let identity = AppletBuildIdentity.current
    let connection = NSXPCConnection(serviceName: identity.appMakerID)
    connection.setCodeSigningRequirement(AppletBuildIdentity.requirement(for: identity.appMakerID, team: team))
    connection.remoteObjectInterface = NSXPCInterface(with: NoodletAppMaking.self)
    connection.resume()
    defer { connection.invalidate() }
    return try await withCheckedThrowingContinuation { waiting in
      let helper = connection.remoteObjectProxyWithErrorHandler { waiting.resume(throwing: $0) } as! any NoodletAppMaking
      question(helper) { waiting.resume(with: $0) }
    }
  }
}
