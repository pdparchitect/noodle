// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletCore
import Combine
import CoreSpotlight
import ImageIO
import ProductIdentity
import UniformTypeIdentifiers

extension AppletLibrary {
  /// What is offered outside Applet: this Mac's own noodlets that are not hidden, as in the menu bar.
  var discoverable: [LibraryEntry] { entries.filter { !hidden.contains($0.id) && !hub.contains($0.id) } }
}

/// Keeps the Mac's search listing the library's noodlets, under the same IDs as their links.
@MainActor final class AppletSpotlight {
  typealias Write = @MainActor (_ added: [CSSearchableItem], _ removed: [String]) async throws -> Void
  private let library: AppletLibrary
  private let defaults: UserDefaults
  private let write: Write
  /// What this run has written, by ID.
  private var written: [String: LibraryEntry] = [:]
  private var watching: AnyCancellable?
  private var syncing = false
  private var again = false
  private let log = ProductLog(.applet, .lifecycle)

  init(library: AppletLibrary, defaults: UserDefaults = .standard, write: @escaping Write = AppletSpotlight.system) {
    self.library = library
    self.defaults = defaults
    self.write = write
  }

  /// Lists the noodlets now, and again whenever the library changes.
  func start() {
    watching = Publishers.CombineLatest3(library.$entries, library.$hidden, library.$hub)
      .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
      .sink { [weak self] _ in Task { await self?.sync() } }
  }

  func sync() async {
    again = true
    guard !syncing else { return }
    syncing = true
    defer { syncing = false }
    while again {
      again = false
      await update()
    }
  }

  private func update() async {
    let current = Dictionary(library.discoverable.compactMap { entry in
      (try? library.linkID(for: entry.package)).map { ($0.uuidString, entry) }
    }, uniquingKeysWith: { $1 })
    let changed = current.filter { written[$0.key] != $0.value }
    // Kept between runs, so one that went while Applet was closed is taken out too.
    let listed = Set(defaults.stringArray(forKey: "spotlight") ?? [])
    let removed = listed.subtracting(current.keys)
    guard !changed.isEmpty || !removed.isEmpty else { return }
    defaults.set(listed.union(current.keys).sorted(), forKey: "spotlight")
    do {
      try await write(changed.map { item($0.key, $0.value) }, removed.sorted())
      written = current
      defaults.set(current.keys.sorted(), forKey: "spotlight")
    } catch { log.error("Spotlight was not updated: \(error.localizedDescription)") }
  }

  private func item(_ id: String, _ entry: LibraryEntry) -> CSSearchableItem {
    let shown = CSSearchableItemAttributeSet(contentType: .content)
    shown.title = entry.title
    shown.contentDescription = entry.package.manifest.summary
    shown.keywords = [AppletFormat.noun] + [entry.package.manifest.category].compactMap { $0 }
    shown.thumbnailData = Self.picture(library.thumbnail(of: entry))
    let item = CSSearchableItem(uniqueIdentifier: id, domainIdentifier: "noodlets", attributeSet: shown)
    // Otherwise it goes after a month.
    item.expirationDate = .distantFuture
    return item
  }

  /// Previews are as large as the noodlet's window; Spotlight shows a small picture.
  private static func picture(_ url: URL) -> Data? {
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
    let data = NSMutableData()
    guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(output, image, nil)
    return CGImageDestinationFinalize(output) ? data as Data : nil
  }

  private static func system(_ added: [CSSearchableItem], _ removed: [String]) async throws {
    let index = CSSearchableIndex.default()
    if !removed.isEmpty { try await index.deleteSearchableItems(withIdentifiers: removed) }
    if !added.isEmpty { try await index.indexSearchableItems(added) }
  }

  /// The noodlet someone chose in Spotlight.
  static func noodlet(in activity: NSUserActivity) -> UUID? {
    guard activity.activityType == CSSearchableItemActionType else { return nil }
    return (activity.userInfo?[CSSearchableItemActivityIdentifier] as? String).flatMap(UUID.init)
  }
}
