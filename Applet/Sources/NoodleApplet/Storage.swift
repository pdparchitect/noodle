// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletCore
import Foundation
import NoodletWeb
import WebKit

/// What each noodlet has saved: its data directory and its WebKit store. What its web requests may
/// use again is kept apart, where macOS clears it when space runs low.
@MainActor enum AppletStorage {
  /// How much each noodlet's cache may hold, in megabytes; 0 is off.
  nonisolated static let cacheLimitKey = "cacheLimit"
  static let cacheLimits = [0, 64, 256, 1024, 4096]
  static let defaultCacheLimit = WebNetwork.cacheLimit >> 20
  nonisolated static func cacheLimit(_ defaults: UserDefaults) -> Int {
    (defaults.object(forKey: cacheLimitKey) as? Int).map { $0 << 20 } ?? WebNetwork.cacheLimit
  }
  /// A library kept elsewhere, as in a test, keeps its caches with it.
  nonisolated static func caches(of root: URL) -> URL {
    let files = FileManager.default
    let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    guard root.deletingLastPathComponent().path == support.path else { return root.appendingPathComponent("Caches") }
    return files.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Noodlets")
  }
  static func clearCaches(root: URL, keeping inUse: Set<String>) async {
    let caches = caches(of: root)
    await Task.detached {
      for key in (try? FileManager.default.contentsOfDirectory(atPath: caches.path)) ?? [] where !inUse.contains(key) {
        try? FileManager.default.removeItem(at: caches.appendingPathComponent(key))
      }
    }.value
  }
  /// Bytes saved per noodlet. `stores` are its website data stores and `websiteData` the
  /// folder WebKit keeps them in; only the page's own data counts, not WebKit's bookkeeping.
  nonisolated static func sizes(root: URL, stores: [String: [UUID]] = [:], websiteData: URL? = nil) -> [String: Int] {
    var sizes = sizes(in: root.appendingPathComponent("Data"))
    guard let websiteData else { return sizes }
    for (key, ids) in stores {
      for id in ids {
        let store = websiteData.appendingPathComponent(id.uuidString.lowercased())
        // Every origin's folder holds a salt even before the page saves anything.
        let saved = bytes(in: store.appendingPathComponent("Origins")) { $0.lastPathComponent != "salt" }
          + bytes(in: store.appendingPathComponent("Cookies"))
        if saved > 0 { sizes[key, default: 0] += saved }
      }
    }
    return sizes
  }
  /// What each folder in `folder` holds, which are named by noodlet.
  nonisolated static func sizes(in folder: URL) -> [String: Int] {
    var sizes: [String: Int] = [:]
    for key in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
      sizes[key] = bytes(in: folder.appendingPathComponent(key))
    }
    return sizes
  }
  nonisolated static func bytes(in folder: URL, counting: (URL) -> Bool = { _ in true }) -> Int {
    let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
    var total = 0
    while let file = files?.nextObject() as? URL {
      guard counting(file) else { continue }
      total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
    return total
  }
  /// The website data stores each noodlet has used, as launch records them.
  static func stores(defaults: UserDefaults) -> [String: [UUID]] {
    var stores: [String: [UUID]] = [:]
    for (name, value) in defaults.dictionaryRepresentation() where name.hasPrefix("store.") {
      guard let id = (value as? String).flatMap(UUID.init(uuidString:)) else { continue }
      let key = name.dropFirst("store.".count).split(separator: ".").dropLast().joined(separator: ".")
      stores[key, default: []].append(id)
    }
    return stores
  }
  /// Where WebKit keeps identified stores: a sandboxed app's container has no bundle folder.
  nonisolated static var websiteData: URL? {
    guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
    else { return nil }
    let webKit = library.appendingPathComponent("WebKit")
    let candidates = [nil, Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName].map {
      ($0.map { webKit.appendingPathComponent($0) } ?? webKit).appendingPathComponent("WebsiteDataStore")
    }
    return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
  }
  /// Deletes what a noodlet saved, or with `testOnly` just what its bot's test runs did.
  static func remove(_ key: String, testOnly: Bool = false, root: URL, defaults: UserDefaults) async {
    // A large folder takes long to delete, so it goes off the main thread.
    let folder = testOnly ? "\(key)/Testing" : key
    let data = root.appendingPathComponent("Data/\(folder)")
    let cache = caches(of: root).appendingPathComponent(folder)
    await Task.detached { for folder in [data, cache] { try? FileManager.default.removeItem(at: folder) } }.value
    let scopes = testOnly ? ["test"] : ["user", "test"]
    guard scopes.contains(where: { defaults.object(forKey: "store.\(key).\($0)") != nil }) else { return }
    // WebKit crashes when removing a store is the first thing a process asks of it, as launch
    // does for a noodlet that is gone. A web view with no website data sets WebKit up first.
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let bootstrap = WKWebView(frame: .zero, configuration: configuration)
    defer { withExtendedLifetime(bootstrap) {} }
    for scope in scopes {
      let name = "store.\(key).\(scope)"
      if let id = defaults.string(forKey: name).flatMap(UUID.init(uuidString:)) {
        try? await WKWebsiteDataStore.remove(forIdentifier: id)
      }
      defaults.removeObject(forKey: name)
    }
  }
}

/// The last measured sizes, kept so Settings shows them at once while it measures again.
@MainActor final class AppletStorageUsage: ObservableObject {
  static let shared = AppletStorageUsage()
  @Published private(set) var sizes: [String: Int]?
  /// What each noodlet's cache holds, and what its own files take with the picture of its window.
  @Published private(set) var cached: [String: Int] = [:]
  @Published private(set) var files: [String: Int] = [:]
  func total(_ key: String) -> Int { (sizes?[key] ?? 0) + (cached[key] ?? 0) + (files[key] ?? 0) }
  /// Everything that takes space, the largest first.
  var largest: [String] {
    guard let sizes else { return [] }
    let totals = Set(sizes.keys).union(cached.keys).union(files.keys).map { (key: $0, total: total($0)) }
    return totals.sorted { ($1.total, $0.key) < ($0.total, $1.key) }.map(\.key)
  }
  private var generation = 0

  /// Measures off the main thread; a large library takes long to walk. Noodlets with nothing
  /// saved are left out.
  @discardableResult func refresh(
    root: URL, packages: [String: URL] = [:], defaults: UserDefaults = .standard, websiteData: URL? = AppletStorage.websiteData
  ) -> Task<Void, Never> {
    generation += 1
    let current = generation
    let stores = AppletStorage.stores(defaults: defaults)
    return Task {
      let (sizes, cached, files) = await Task.detached(priority: .utility) {
        let sizes = AppletStorage.sizes(root: root, stores: stores, websiteData: websiteData)
        // Without WebKit's folder, website data cannot be measured, so its noodlets stay listed.
        let unmeasured = websiteData == nil ? stores.mapValues { _ in 0 } : [:]
        return (sizes.merging(unmeasured) { size, _ in size }.filter { $0.value > 0 || unmeasured[$0.key] != nil },
                AppletStorage.sizes(in: AppletStorage.caches(of: root)).filter { $0.value > 0 },
                packages.reduce(into: [String: Int]()) { files, package in
                  // Its picture and its video.
                  files[package.key] = ["png", "mp4"].reduce(AppletStorage.bytes(in: package.value)) { size, kind in
                    let file = root.appendingPathComponent("Thumbnails/\(package.key).\(kind)")
                    return size + ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                  }
                })
      }.value
      guard current == generation else { return }
      self.sizes = sizes
      self.cached = cached
      self.files = files
    }
  }
}
