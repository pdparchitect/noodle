// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletCore
import AppletBridge
import Foundation
import NoodleSettingsUI
import NoodletRuntime
import UniformTypeIdentifiers

struct LibraryEntry: Identifiable, Equatable {
  let id: String
  let package: NoodletPackage
  var title: String { package.manifest.title }
  /// When any of its files last changed.
  let modified: Date
  private let previews: [PreviewStamp]

  init(package: NoodletPackage, thumbnails: URL) {
    self.package = package
    id = package.key
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
    let files = FileManager.default.enumerator(at: package.url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
    modified = files?.compactMap { file -> Date? in
      guard let values = try? (file as? URL)?.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
      return values.contentModificationDate
    }.max() ?? .distantPast
    previews = [thumbnails.appendingPathComponent("\(id).png"),
                package.url.appendingPathComponent("preview.png"),
                package.url.appendingPathComponent("icon.png")].map(PreviewStamp.init)
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.package.manifest == rhs.package.manifest && lhs.modified == rhs.modified && lhs.previews == rhs.previews
  }

  /// Capture metadata now; comparing live computed revisions would reread every
  /// package file and would compare both entries against the same current bytes.
  private struct PreviewStamp: Equatable {
    let modified: Date?
    let size: Int?
    init(_ url: URL) {
      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
      modified = values?.contentModificationDate
      size = values?.fileSize
    }
  }
}

extension BotFolder {
  /// Noodle's and Noodle Hub's, in their own containers, for this environment.
  static var system: [BotFolder] {
    // Applet is sandboxed too, so its own home is its container, not the user's.
    let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
    let identity = AppletBuildIdentity.current
    return [(identity.noodleID, false), (identity.hubID, true)].map { app, hub in
      // Both keep their bots in Application Support/Noodle/Agents.
      BotFolder(url: URL(fileURLWithPath: home).appendingPathComponent(
        "Library/Containers/\(app)/Data/Library/Application Support/Noodle/Agents", isDirectory: true), isHub: hub)
    }
  }
}

/// Reports changes anywhere under a set of existing folders, on the main queue.
@MainActor private final class FolderWatch {
  private let changed: () -> Void
  private var stream: FSEventStreamRef?
  private var paths: [String] = []

  init(changed: @escaping () -> Void) { self.changed = changed }

  /// Watches `paths` instead of what it watched before, and says whether they differ; the same
  /// paths keep the stream running.
  @discardableResult func watch(_ paths: [String]) -> Bool {
    guard paths != self.paths else { return false }
    defer { self.paths = paths }
    stop()
    guard !paths.isEmpty else { return true }
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    guard
      let stream = FSEventStreamCreate(
        nil,
        { _, info, _, _, _, _ in
          guard let info else { return }
          MainActor.assumeIsolated { Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue().changed() }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
        FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
    else { return true }
    FSEventStreamSetDispatchQueue(stream, .main)
    FSEventStreamStart(stream)
    self.stream = stream
    return true
  }

  private func stop() {
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    self.stream = nil
  }

  deinit {
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
  }
}

/// Someone on Noodle Hub, as their bot's agent.json names them.
struct HubPerson: Hashable, Identifiable, Decodable {
  let id: UUID
  let name: String
}

@MainActor final class AppletLibrary: ObservableObject, NoodletLibrary {
  let root: URL
  let documents: URL
  let botFolders: [BotFolder]
  @Published var entries: [LibraryEntry] = []
  var listed: [NoodletPackage] { entries.map(\.package) }
  @Published var error: String?
  @Published var recent: [String]
  private(set) var openedAt: [String: Date]
  @Published var pinned: [String]
  /// Kept in the library but listed only under Hidden, and Running while up: never in All, Recent, Pinned or the menu bar.
  @Published var hidden: [String]
  /// Made or opened by Noodle Hub's bots; listed only under Hub, apart from this Mac's own.
  @Published var hub: [String]
  /// Those with an app of their own in Applications.
  @Published var installed: Set<String> = []
  /// One to find in the library's window, by its key, until the window shows it.
  @Published var showing: String?
  /// Brings the library's window forward; nil in an app that has none.
  var openWindow: (() -> Void)?
  func appCommand(for entry: LibraryEntry) -> String {
    installed.contains(entry.id) ? "Remove from Applications" : "Add to Applications"
  }
  /// Whose bot made each of Noodle Hub's noodlets, where the Hub names them.
  @Published private(set) var hubOwners: [String: HubPerson] = [:]
  private let defaults: UserDefaults
  private struct Registration {
    let url: URL
    let bookmark: Data
    let scoped: Bool
  }
  private var registrations: [Registration] = []
  private var timer: Timer?
  private var refreshing = false
  private var watch: FolderWatch?
  private var changed = false
  private var walked = Date()
  /// Reads the noodlets in places and those already known. Replaced in tests.
  var walk: @Sendable (_ places: [URL], _ known: [URL], _ thumbnails: URL) -> Discovery = AppletLibrary.discover
  /// Noodlets bots used only without a window: known, so their data is kept, but listed only once their bot presents them.
  private var unlisted: Set<String>
  /// Those still on this Mac, by key, as `readUnlisted` last found them, for Settings to name what they keep.
  @Published private(set) var unlistedEntries: [String: LibraryEntry] = [:]
  private var links: NoodletRegistry?
  private var icons: [String: (entry: LibraryEntry, image: NSImage)] = [:]
  /// Where noodlets keep their secrets, whichever device their page runs on.
  let secrets: AppletSecrets

  init(
    root: URL? = nil, defaults: UserDefaults = .standard, installExamples: Bool = true,
    watchChanges: Bool = true, botFolders: [BotFolder]? = nil, secrets: AppletSecrets = .shared
  ) {
    self.defaults = defaults
    self.secrets = secrets
    // A library kept elsewhere, as in a test, finds only the bots it is given.
    self.botFolders = botFolders ?? (root == nil ? BotFolder.system : [])
    self.root =
      root
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("NoodleApplet")
    documents = self.root.appendingPathComponent("Noodlets")
    recent = defaults.stringArray(forKey: "recent") ?? []
    openedAt = defaults.dictionary(forKey: "openedAt") as? [String: Date] ?? [:]
    pinned = defaults.stringArray(forKey: "pinned") ?? []
    hidden = defaults.stringArray(forKey: "hidden") ?? []
    hub = defaults.stringArray(forKey: "hub") ?? []
    unlisted = Set(defaults.stringArray(forKey: "unlisted") ?? [])
    // Those opened before dates were kept come after the rest, in their order.
    for (index, key) in recent.enumerated() where openedAt[key] == nil { openedAt[key] = Date(timeIntervalSince1970: -Double(index)) }
    do {
      try FileManager.default.createDirectory(
        at: documents, withIntermediateDirectories: true)
      links = try NoodletRegistry(file: self.root.appendingPathComponent("NoodletLinks.json"))
      if installExamples, !defaults.bool(forKey: "examplesInstalled"),
        let source = AppletResources.bundle.url(
          forResource: "Resources", withExtension: nil)?.appendingPathComponent(
            "Examples")
      {
        for item
          in (try? FileManager.default.contentsOfDirectory(
            at: source, includingPropertiesForKeys: nil)) ?? []
        where item.pathExtension == AppletBuildIdentity.current.fileExtension {
          let target = documents.appendingPathComponent(item.lastPathComponent)
          if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.copyItem(at: item, to: target)
          }
        }
        defaults.set(true, forKey: "examplesInstalled")
      }
    } catch { self.error = error.localizedDescription }
    // Restore each opened package independently. A missing or damaged
    // bookmark must never prevent other creations from appearing.
    for data in defaults.array(forKey: "libraryBookmarks") as? [Data] ?? [] {
      do {
        var stale = false
        let url = try URL(
          resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
          bookmarkDataIsStale: &stale)
        let active = url.startAccessingSecurityScopedResource()
        if Self.missing(url)
          || registrations.contains(where: {
            Self.canonical($0.url) == Self.canonical(url)
          })
        {
          if active { url.stopAccessingSecurityScopedResource() }
          continue
        }
        let refreshed =
          stale
          ? try? url.bookmarkData(
            options: [.withSecurityScope], includingResourceValuesForKeys: nil,
            relativeTo: nil) : nil
        registrations.append(
          Registration(url: url, bookmark: refreshed ?? data, scoped: active))
      } catch { continue }
    }
    persistRegistrations()
    scan()
    if watchChanges {
      watch = FolderWatch { [weak self] in self?.foldersChanged() }
      watch?.watch(watchedPaths())
      timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
        Task { @MainActor in await self?.refreshIfChanged() }
      }
    }
  }
  /// The bot whose workspace holds `url`, by the name of its folder; nil for anything else.
  func owner(of url: URL) -> String? { bot(holding: url)?.owner }
  /// The name of the bot whose workspace holds `url`, as its agent.json gives it.
  func botName(of url: URL) -> String? {
    struct Configuration: Decodable { let displayName: String? }
    guard let bot = bot(holding: url),
      let data = try? Data(contentsOf: bot.folder.url.appendingPathComponent(bot.owner).appendingPathComponent("agent.json"))
    else { return nil }
    return (try? JSONDecoder().decode(Configuration.self, from: data))?.displayName
  }
  /// Whether `url` is in the workspace of one of Noodle Hub's bots.
  func isHub(_ url: URL) -> Bool { bot(holding: url)?.folder.isHub == true }
  private func bot(holding url: URL) -> (folder: BotFolder, owner: String)? {
    BotFolder.bot(holding: url, in: botFolders)
  }
  nonisolated private static func canonical(_ url: URL) -> URL {
    url.resolvingSymlinksInPath().standardizedFileURL
  }
  private static func missing(_ url: URL) -> Bool {
    do { return !(try url.checkResourceIsReachable()) } catch {
      let error = error as NSError
      return
        (error.domain == NSCocoaErrorDomain
        && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code))
        || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
    }
  }
  private func persistRegistrations() {
    let bookmarks = registrations.map(\.bookmark)
    if bookmarks != defaults.array(forKey: "libraryBookmarks") as? [Data] {
      defaults.set(bookmarks, forKey: "libraryBookmarks")
    }
  }
  func scan() {
    changed = false
    walked = Date()
    let places = forget()
    apply(walk(places, listedKnown(), root.appendingPathComponent("Thumbnails", isDirectory: true)).entries)
  }
  /// What the watch timer runs. Reading every package takes a while, and recordings and live
  /// views capture on the main thread, so it happens off it.
  func refresh() async {
    guard !refreshing else { return }
    refreshing = true
    defer { refreshing = false }
    // Cleared before the read: a change while it runs brings another.
    changed = false
    walked = Date()
    let places = forget(), known = listedKnown(), walk = walk
    let thumbnails = root.appendingPathComponent("Thumbnails", isDirectory: true)
    apply(await Task.detached { walk(places, known, thumbnails) }.value.entries)
  }
  /// The known noodlets the library lists: those a person opened or a bot presented.
  private func listedKnown() -> [URL] { (links?.packages() ?? []).filter { lists(NoodletPackage.digest(Data($0.path.utf8))) } }
  private func lists(_ key: String) -> Bool { !unlisted.contains(key) || isPresented(key) }
  /// Something changed under a folder the library reads, so the next tick reads again.
  func foldersChanged() { changed = true }
  /// What the watch timer runs: a read only once something changed, and now and then anyway, as
  /// bots change the noodlets they keep, which nothing watches.
  func refreshIfChanged() async {
    if watch?.watch(watchedPaths()) == true { changed = true }
    guard changed || Date().timeIntervalSince(walked) >= 60 else { return }
    await refresh()
  }
  /// The folders the library reads that exist: FSEvents reports nothing under one made later,
  /// so the watch starts on it once it appears.
  private func watchedPaths() -> [String] {
    ([documents, root.appendingPathComponent("Thumbnails", isDirectory: true)]
      + registrations.map(\.url)).map(\.path)
      .filter { FileManager.default.fileExists(atPath: $0) }
  }
  /// Deletes what noodlets Applet no longer knows saved, as when one was deleted or moved outside
  /// Applet, or removed from the library. Nothing goes when the library could not read everywhere,
  /// nor for noodlets `inUse` or on a drive that is not connected.
  func removeOrphanedData(keeping inUse: () -> Set<String>) async {
    guard let links else { return }
    let places = forget(), known = links.packages(), walk = walk, root = root
    let listed = listedKnown()
    let thumbnails = root.appendingPathComponent("Thumbnails", isDirectory: true)
    let found = await Task.detached { walk(places, listed, thumbnails) }.value
    apply(found.entries)
    guard found.complete else { return }
    let kept = Set((known + links.away).map { NoodletPackage.digest(Data($0.path.utf8)) })
    let data = root.appendingPathComponent("Data")
    let saved = await Task.detached { (try? FileManager.default.contentsOfDirectory(atPath: data.path)) ?? [] }.value
    // Checked again before each one: a noodlet opened meanwhile keeps its data.
    for key in Set(saved).union(AppletStorage.stores(defaults: defaults).keys).sorted()
    where !entries.contains(where: { $0.id == key }) && !kept.contains(key) && !inUse().contains(key) {
      await AppletStorage.remove(key, root: root, defaults: defaults)
    }
  }
  /// Deletes what bots' test runs saved in noodlets no person has opened in a window, except those `inUse`. What a
  /// noodlet saved outside a test run stays.
  func removeTestData(keeping inUse: () -> Set<String>) async {
    // Checked again before each one: a person may open it, or its bot test it, meanwhile.
    for key in unlisted.sorted() where unlisted.contains(key) && !inUse().contains(key) {
      await AppletStorage.remove(key, testOnly: true, root: root, defaults: defaults)
    }
  }
  /// Reads the noodlets the library knows but does not list.
  func readUnlisted() async {
    let thumbnails = root.appendingPathComponent("Thumbnails", isDirectory: true)
    let known = (links?.packages() ?? []).filter { !lists(NoodletPackage.digest(Data($0.path.utf8))) }
    let found = await Task.detached {
      known.compactMap { try? NoodletPackage(url: $0) }.map { LibraryEntry(package: $0, thumbnails: thumbnails) }
    }.value
    unlistedEntries = Dictionary(found.map { ($0.id, $0) }) { first, _ in first }
  }
  /// Drops what was deleted and returns where to look for noodlets.
  private func forget() -> [URL] {
    let deleted = Set(entries.filter { Self.missing($0.package.url) }.map(\.id))
    registrations.removeAll { registration in
      guard Self.missing(registration.url) else { return false }
      if registration.scoped { registration.url.stopAccessingSecurityScopedResource() }
      return true
    }
    persistRegistrations()
    if !deleted.isEmpty {
      recent.removeAll { deleted.contains($0) }
      pinned.removeAll { deleted.contains($0) }
      hidden.removeAll { deleted.contains($0) }
      hub.removeAll { deleted.contains($0) }
      openedAt = openedAt.filter { !deleted.contains($0.key) }
      defaults.set(openedAt, forKey: "openedAt")
      defaults.set(recent, forKey: "recent")
      defaults.set(pinned, forKey: "pinned")
      defaults.set(hidden, forKey: "hidden")
      defaults.set(hub, forKey: "hub")
    }
    return [documents] + registrations.map(\.url)
  }
  /// What a walk found, and whether it looked everywhere: an unreadable folder or a walk cut
  /// short may hide noodlets.
  struct Discovery: Sendable {
    var entries: [String: LibraryEntry] = [:]
    var complete = true
  }
  /// The noodlets in `places`, each a package or a folder holding packages, without looking in
  /// subfolders, and the `known` packages outside hidden folders and the Trash.
  nonisolated static func discover(in places: [URL], known: [URL], thumbnails: URL) -> Discovery {
    var complete = true
    var packages: [URL] = []
    for place in places {
      if AppletBuildIdentity.document(place) == .current { packages.append(place); continue }
      guard let items = try? FileManager.default.contentsOfDirectory(
        at: place, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
      else { complete = false; continue }
      packages += items.filter { AppletBuildIdentity.document($0) == .current }
    }
    packages += known.filter { url in
      !url.pathComponents.contains { $0.hasPrefix(".") }
    }
    var found: [String: LibraryEntry] = [:]
    for url in packages {
      guard let package = try? NoodletPackage(url: url) else { continue }
      let entry = LibraryEntry(package: package, thumbnails: thumbnails)
      found[entry.id] = entry
    }
    return Discovery(entries: found, complete: complete)
  }
  private func apply(_ found: [String: LibraryEntry]) {
    let next = found.values.sorted {
      let order = $0.title.localizedStandardCompare($1.title)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
    if entries != next { entries = next }
    for entry in entries where isHub(entry.package.url) { markHub(entry.id) }
    // Read once for each bot: agent.json holds its picture too.
    var people: [URL: HubPerson?] = [:]
    let owners = entries.reduce(into: [String: HubPerson]()) { owners, entry in
      guard let bot = bot(holding: entry.package.url), bot.folder.isHub else { return }
      let folder = bot.folder.url.appendingPathComponent(bot.owner)
      if people[folder] == nil { people[folder] = .some(Self.person(owning: folder)) }
      owners[entry.id] = people[folder] ?? nil
    }
    if hubOwners != owners { hubOwners = owners }
    for entry in entries {
      do { _ = try linkID(for: entry.package) } catch { self.error = error.localizedDescription }
    }
  }
  func linkID(for package: NoodletPackage) throws -> UUID {
    guard let links else { throw NSError(domain: "NoodletRegistry", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "\(AppletFormat.title) link registry is unavailable."]) }
    return try links.id(for: package.url)
  }
  /// Whether the noodlet is still somewhere on this Mac or on a drive that is not connected now; one that cannot be told
  /// is taken to be.
  func knows(_ id: UUID) -> Bool { links.map { $0.resolve(id) != nil || $0.isAway(id) } ?? true }
  func package(for id: UUID) throws -> NoodletPackage {
    guard let url = links?.resolve(id) else { throw NSError(domain: "NoodletRegistry", code: 2,
        userInfo: [NSLocalizedDescriptionKey: "This \(AppletFormat.noun) is no longer available."]) }
    let package = try NoodletPackage(url: url)
    // An external bookmark can follow a moved file before the library's next scan.
    // A readable package in a bot's workspace already has access, even before it is listed.
    if !entries.contains(where: { $0.package.url == package.url }), owner(of: package.url) == nil {
      try grant(url)
    }
    return package
  }
  /// Lists a noodlet a person opened, and puts it first among the recent ones.
  func remember(_ package: NoodletPackage, at date: Date = Date()) {
    _ = try? linkID(for: package)
    if unlisted.remove(package.key) != nil { defaults.set(unlisted.sorted(), forKey: "unlisted") }
    recent.removeAll { $0 == package.key }
    recent.insert(package.key, at: 0)
    recent = Array(recent.prefix(30))
    defaults.set(recent, forKey: "recent")
    openedAt[package.key] = date
    defaults.set(openedAt, forKey: "openedAt")
    let entry = LibraryEntry(package: package, thumbnails: root.appendingPathComponent("Thumbnails", isDirectory: true))
    apply(Dictionary(entries.map { ($0.id, $0) } + [(entry.id, entry)], uniquingKeysWith: { $1 }))
  }
  /// Notes a noodlet a bot builds, validates or opens, so Applet keeps its data. It is listed only
  /// once a person opens it or its bot presents it.
  func know(_ package: NoodletPackage) throws {
    _ = try linkID(for: package)
    guard !entries.contains(where: { $0.id == package.key }), unlisted.insert(package.key).inserted else { return }
    defaults.set(unlisted.sorted(), forKey: "unlisted")
  }
  /// The noodlets Applet knows that `bot` made, listed or not, outside hidden folders.
  func packages(madeBy bot: String) -> [NoodletPackage] {
    (links?.packages() ?? []).filter { url in
      owner(of: url) == bot && !url.pathComponents.contains { $0.hasPrefix(".") }
    }.compactMap { try? NoodletPackage(url: $0) }
  }
  /// Whether the noodlet can leave the library without being deleted: Applet lists everything in its own folder.
  func canRemove(_ package: NoodletPackage) -> Bool {
    Self.canonical(package.url.deletingLastPathComponent()) != Self.canonical(documents)
  }
  /// Takes a noodlet out of the library and leaves its package where it is, deleting what it saved,
  /// its secrets, permissions, thumbnail and video, as moving it to the Trash does. Opening it with a
  /// window lists it again.
  func remove(_ package: NoodletPackage, secrets: AppletSecrets = .shared) async throws {
    try links?.forget(package.url)
    if let index = registrations.firstIndex(where: { Self.canonical($0.url) == package.url }) {
      if registrations[index].scoped { registrations[index].url.stopAccessingSecurityScopedResource() }
      registrations.remove(at: index)
      persistRegistrations()
    }
    for list in [\AppletLibrary.recent, \.pinned, \.hidden, \.hub] { self[keyPath: list].removeAll { $0 == package.key } }
    for (name, list) in [("recent", recent), ("pinned", pinned), ("hidden", hidden), ("hub", hub)] { defaults.set(list, forKey: name) }
    openedAt[package.key] = nil
    defaults.set(openedAt, forKey: "openedAt")
    if unlisted.remove(package.key) != nil { defaults.set(unlisted.sorted(), forKey: "unlisted") }
    apply(Dictionary(entries.filter { $0.id != package.key }.map { ($0.id, $0) }, uniquingKeysWith: { $1 }))
    await forgetData(of: package, secrets: secrets)
  }
  /// The noodlet's picture: the one Applet took, else the one it came with. Neither may exist.
  func thumbnail(of entry: LibraryEntry) -> URL {
    let cached = root.appendingPathComponent("Thumbnails/\(entry.id).png")
    return FileManager.default.fileExists(atPath: cached.path) ? cached
      : ((try? NoodletPath.child("preview.png", in: entry.package.url)) ?? cached)
  }
  /// Where the noodlet's short video is kept, beside its picture. It may not exist.
  func clip(of key: String) -> URL { root.appendingPathComponent("Thumbnails/\(key).mp4") }
  /// The noodlet's video and picture to look at, each as a file of its name; none that doesn't exist.
  func previews(of entry: LibraryEntry) -> [URL] {
    do {
      let files = [clip(of: entry.id), thumbnail(of: entry)].filter { FileManager.default.fileExists(atPath: $0.path) }
      return try named(files, for: entry, in: "Shown Preview")
    } catch {
      self.error = error.localizedDescription
      return []
    }
  }
  /// Copies of these files called what the noodlet is, as here they have names nobody would know, and change with it.
  /// `folder` keeps only the last ones.
  private func named(_ files: [URL], for entry: LibraryEntry, in folder: String) throws -> [URL] {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = String(entry.title.map { "/:".contains($0) ? "-" : $0 }.drop { $0 == "." }.prefix(80))
    return try files.map { file in
      let copy = folder.appendingPathComponent((name.isEmpty ? "Preview" : name) + "." + file.pathExtension)
      try FileManager.default.copyItem(at: file, to: copy)
      return copy
    }
  }
  /// Puts the noodlet's picture or video on the clipboard as a file of the noodlet's name, and a picture as an image too,
  /// for what takes only one of them.
  func copyPreview(_ file: URL, of entry: LibraryEntry, to pasteboard: NSPasteboard = .general) {
    do {
      let copy = try named([file], for: entry, in: "Copied Preview")[0]
      let item = NSPasteboardItem()
      item.setString(copy.absoluteString, forType: .fileURL)
      if file.pathExtension == "png" { item.setData(try Data(contentsOf: copy), forType: .png) }
      pasteboard.clearContents()
      guard pasteboard.writeObjects([item]) else { throw AppletError("The clipboard didn’t take it. Try again.") }
    } catch { self.error = error.localizedDescription }
  }
  /// The noodlet's icon, drawn again only once the noodlet changes.
  func icon(of entry: LibraryEntry) -> NSImage? {
    if let known = icons[entry.id], known.entry == entry { return known.image }
    guard let drawn = NoodletIcon.image(entry.package.manifest, package: entry.package.url) else { return nil }
    let image = NSImage(cgImage: drawn, size: NSSize(width: 18, height: 18))
    icons[entry.id] = (entry, image)
    return image
  }
  /// The noodlets whose files were made or changed last, first.
  var newest: [LibraryEntry] { entries.sorted { $0.modified > $1.modified } }
  /// Pinned noodlets, in the person's own order.
  var menuPinned: [LibraryEntry] {
    pinned.filter { !hidden.contains($0) }.compactMap { key in entries.first { $0.id == key } }
  }
  /// The most recent noodlets for the menu bar that are not already pinned there.
  var menuRecent: [LibraryEntry] {
    Array(
      recent.filter { !pinned.contains($0) && !hidden.contains($0) && !hub.contains($0) }
        .compactMap { key in entries.first { $0.id == key } }.prefix(8))
  }
  struct Category: Identifiable {
    let id: String
    let entries: [LibraryEntry]
  }

  /// Libraries without an All section also need a row for applets with no manifest category.
  func categoryGroups(in space: CompanionSpace, includeOther: Bool = true) -> [Category] {
    let hiddenIDs = Set(hidden), hubIDs = Set(hub)
    let visible = entries.filter { !hiddenIDs.contains($0.id) && hubIDs.contains($0.id) == (space == .hub) }
    let groups = Dictionary(grouping: visible) { $0.package.manifest.category ?? "other" }
    let order = NoodletManifest.knownCategories + (includeOther ? ["other"] : [])
    return order.compactMap { category in
      groups[category].map { Category(id: category, entries: $0) }
    }
  }

  func categories(in space: CompanionSpace) -> [String] {
    categoryGroups(in: space, includeOther: false).map(\.id)
  }

  /// Whether Noodle Hub's bots made any of the noodlets, giving the library a Hub space.
  var hasHub: Bool { entries.contains { hub.contains($0.id) } }
  /// People with noodlets under Hub that are not hidden, by name.
  var hubPeople: [HubPerson] {
    let people = Set(hubOwners.filter { !hidden.contains($0.key) }.values)
    return people.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
  private static func person(owning bot: URL) -> HubPerson? {
    struct Configuration: Decodable { let owner: HubPerson? }
    guard let data = try? Data(contentsOf: bot.appendingPathComponent("agent.json")) else { return nil }
    return (try? JSONDecoder().decode(Configuration.self, from: data))?.owner
  }
  func markHub(_ key: String) {
    guard !hub.contains(key) else { return }
    hub.append(key)
    defaults.set(hub, forKey: "hub")
  }
  /// Hides a noodlet, or shows a hidden one again. Its pin is kept for when it is shown.
  func hide(_ key: String) {
    if hidden.contains(key) { hidden.removeAll { $0 == key } } else { hidden.append(key) }
    defaults.set(hidden, forKey: "hidden")
  }
  /// Moves a noodlet from outside into Applet's own folder, beside any other of its name, with nothing saved or
  /// allowed yet: one deleted from the same place before may have left either behind.
  func add(_ package: NoodletPackage, picture: Data? = nil) async throws -> NoodletPackage {
    var name = String(package.manifest.title.map { "/:".contains($0) || $0.isNewline ? "-" : $0 }.prefix(60))
      .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    if name.hasPrefix(".") { name = "-" + name.dropFirst() }
    var place = documents.appendingPathComponent(name), number = 2
    place.appendPathExtension(AppletBuildIdentity.current.fileExtension)
    while FileManager.default.fileExists(atPath: place.path) {
      place = documents.appendingPathComponent("\(name) \(number).\(AppletBuildIdentity.current.fileExtension)")
      number += 1
    }
    try FileManager.default.moveItem(at: package.url, to: place)
    let added = try NoodletPackage(url: place)
    try? links?.forget(added.url)
    await forgetData(of: added, secrets: secrets)
    if let picture {
      let thumbnail = root.appendingPathComponent("Thumbnails/\(added.key).png")
      try? FileManager.default.createDirectory(at: thumbnail.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? picture.write(to: thumbnail, options: .atomic)
      try? PreviewCache.save(picture, for: added.url)
    }
    scan()
    return added
  }
  /// Moves a noodlet to the Trash, then deletes what it saved, its secrets, permissions, thumbnail and video.
  /// Nothing is deleted when the move fails.
  func trash(
    _ package: NoodletPackage, secrets: AppletSecrets = .shared,
    moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
  ) async throws {
    try moveToTrash(package.url)
    try? links?.forget(package.url)
    scan()
    await forgetData(of: package, secrets: secrets)
  }
  private func forgetData(of package: NoodletPackage, secrets: AppletSecrets) async {
    await AppletStorage.remove(package.key, root: root, defaults: defaults)
    AppletPermissions.revoke(packageKey: package.key, defaults: defaults)
    for scope in ["user", "test"] { try? secrets.storage.save([:], account: "\(package.key).\(scope)") }
    try? FileManager.default.removeItem(at: root.appendingPathComponent("Thumbnails/\(package.key).png"))
    try? FileManager.default.removeItem(at: clip(of: package.key))
  }
  func pin(_ key: String) {
    if pinned.contains(key) { pinned.removeAll { $0 == key } } else { pinned.append(key) }
    defaults.set(pinned, forKey: "pinned")
  }
  /// Moves a pinned noodlet to where another one is.
  func movePin(_ key: String, to other: String) {
    guard key != other, let from = pinned.firstIndex(of: key), let to = pinned.firstIndex(of: other) else { return }
    pinned.insert(pinned.remove(at: from), at: to)
    defaults.set(pinned, forKey: "pinned")
  }
  func grant(_ url: URL) throws {
    let active = url.startAccessingSecurityScopedResource()
    var retained = false
    defer { if active && !retained { url.stopAccessingSecurityScopedResource() } }
    let package = try NoodletPackage(url: url)
    if !registrations.contains(where: { Self.canonical($0.url) == package.url }) {
      let bookmark = try url.bookmarkData(
        options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
      registrations.append(Registration(url: url, bookmark: bookmark, scoped: active))
      retained = true
      persistRegistrations()
    }
    scan()
  }
  deinit {
    timer?.invalidate()
    for registration in registrations where registration.scoped {
      registration.url.stopAccessingSecurityScopedResource()
    }
  }
  func choosePackage(open: @escaping (NoodletPackage) -> Void) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.treatsFilePackagesAsDirectories = false
    panel.allowedContentTypes = [UTType(AppletBuildIdentity.current.contentType) ?? .package]
    panel.prompt = "Open \(AppletFormat.title)"
    panel.begin { [weak self] result in
      Task { @MainActor in
        guard result == .OK, let url = panel.url else { return }
        do {
          try self?.grant(url)
          open(try NoodletPackage(url: url))
        } catch { self?.error = error.localizedDescription }
      }
    }
  }
}
