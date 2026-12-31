// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletCore
import NoodletRuntime
import SwiftUI

/// A noodlet in a library grid: its preview, which opens it, its name and summary, Pin, and whether it runs. The
/// Applet library and an app that embeds Applet's engine show the same card.
struct NoodletCard: View {
  @ObservedObject var library: AppletLibrary
  @ObservedObject var runtime: AppletRuntime
  let entry: LibraryEntry
  /// Each asks first; without them the card offers neither.
  var remove: ((LibraryEntry) -> Void)? = nil
  var trash: ((LibraryEntry) -> Void)? = nil
  /// Gives the noodlet an app of its own, or takes it away.
  var install: ((LibraryEntry) -> Void)? = nil
  /// The items for publishing it, where it can be.
  var publishing: ((LibraryEntry) -> NoodletPublishItems?)? = nil
  /// Shows its video and picture larger.
  var quickLook: ((LibraryEntry) -> Void)? = nil
  /// Only where a list of hidden noodlets can bring one back.
  var hides = true

  @State private var picture: CGImage?
  @State private var unreadable = false
  @State private var hovered = false
  @FocusState private var selected: Bool
  /// Whether its video plays in place of its picture.
  @State private var plays = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private func icon(_ size: CGFloat) -> some View {
    Image(nsImage: library.icon(of: entry) ?? NSImage()).resizable().frame(width: size, height: size).accessibilityHidden(true)
  }

  var body: some View {
    let wanted = CardPicture(library.thumbnail(of: entry))
    // The last one stays until a new one is read.
    let image = wanted.flatMap { $0.ready ?? picture }
    let running = runtime.isRunning(entry.id)
    let unsupported = entry.package.manifest.category == "games" && entry.package.manifest.playCategory == nil
    return VStack(alignment: .leading, spacing: 0) {
      Button {
        runtime.open(entry.package)
      } label: {
        ZStack {
          LinearGradient(
            colors: [
              Color(red: 0.2, green: 0.3, blue: 0.28),
              Color(red: 0.53, green: 0.61, blue: 0.39),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
          if let image {
            NoodletThumbnail(image: Image(decorative: image, scale: 1)).transition(.opacity)
          } else if wanted == nil || unreadable {
            icon(72).shadow(color: .black.opacity(0.25), radius: 8, y: 3)
          }
          // Clicks are the card's.
          if plays { ClipView(url: library.clip(of: entry.id)).allowsHitTesting(false).accessibilityHidden(true) }
          VStack {
            HStack {
              if running {
                HStack(spacing: 5) {
                  Circle().fill(.green).frame(width: 6, height: 6)
                  Text("Running").font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                }.padding(.horizontal, 9).padding(.vertical, 5).background(.black.opacity(0.45), in: Capsule())
              }
              Spacer()
              Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(
                .white
              ).padding(9).background(.black.opacity(0.25), in: Circle())
            }
            Spacer()
          }.padding(12)
        }.frame(height: 160).clipped()
          .overlay(alignment: .bottomLeading) {
            if ControllerNote.isVisible(unsupported: unsupported, selected: selected, hovered: hovered) {
              ControllerNote()
            }
          }
      }.buttonStyle(.plain)
        .focused($selected)
        .accessibilityLabel(unsupported ? entry.title + ", " + ControllerNote.text : entry.title)
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          icon(22)
          Text(entry.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            .help(entry.title)
          Spacer()
          Button {
            library.pin(entry.id)
          } label: {
            Image(systemName: library.pinned.contains(entry.id) ? "pin.fill" : "pin")
              .foregroundStyle(
                library.pinned.contains(entry.id) ? .orange : .secondary)
          }.buttonStyle(.plain)
        }
        Text(entry.package.manifest.summary ?? "A little creation for your computer.").font(
          .system(size: 12)
        ).foregroundStyle(.secondary).lineLimit(2).frame(height: 32, alignment: .topLeading)
      }.padding(15)
    }.background(
      Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14)
    ).clipShape(RoundedRectangle(cornerRadius: 14)).overlay(
      RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.06))
    )
    .task(id: wanted) {
      unreadable = false
      guard let wanted, wanted.ready == nil else { return }
      let read = await wanted.load()
      guard !Task.isCancelled else { return }
      unreadable = read == nil
      withAnimation(.easeOut(duration: 0.15)) { picture = read }
    }
    .onHover { hovered = $0 }
    .task(id: hovered) {
      plays = false
      // Only where the pointer rests, not on every card it crosses.
      guard hovered, !reduceMotion, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
      plays = FileManager.default.fileExists(atPath: library.clip(of: entry.id).path)
    }
    .contextMenu {
      Button("Open") { runtime.open(entry.package) }
      if running {
        Button("Stop") { runtime.stop(entry.id) }
      }
      if let target = runtime.castTarget(for: entry.id) { NoodletCastMenu(target: target) }
      Button("Reveal Package") {
        NSWorkspace.shared.activateFileViewerSelecting([entry.package.url])
      }
      let video = library.clip(of: entry.id), hasVideo = FileManager.default.fileExists(atPath: video.path)
      if wanted != nil || hasVideo {
        Divider()
        if let quickLook { Button("Quick Look") { quickLook(entry) } }
        if wanted != nil { Button("Copy Preview Image") { library.copyPreview(library.thumbnail(of: entry), of: entry) } }
        if hasVideo { Button("Copy Preview Video") { library.copyPreview(video, of: entry) } }
      }
      Divider()
      Button(library.pinned.contains(entry.id) ? "Unpin" : "Pin") { library.pin(entry.id) }
      if hides { Button(library.hidden.contains(entry.id) ? "Unhide" : "Hide") { library.hide(entry.id) } }
      if let install {
        Divider()
        Button(library.appCommand(for: entry)) { install(entry) }
      }
      if let items = publishing?(entry) {
        Divider()
        NoodletPublishMenu(items: items)
      }
      Divider()
      if let remove, library.canRemove(entry.package) {
        Button("Remove from Library") { remove(entry) }.disabled(running)
      }
      if let trash { Button("Move to Trash") { trash(entry) }.disabled(running) }
    }
  }
}

/// A picture on disk as a card shows it: read off the main thread at the size of a card, decoded, and kept in memory,
/// so that scrolling never waits for it.
struct CardPicture: Equatable, Sendable {
  private let file: URL
  private let modified: Date

  /// Nil when there is no picture.
  init?(_ file: URL) {
    guard let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return nil }
    self.file = file
    self.modified = modified
  }

  /// The largest card, in pixels on a Retina display.
  private static let card = CGSize(width: 800, height: 320)
  private static let kept: NSCache<NSString, CGImage> = {
    let kept = NSCache<NSString, CGImage>()
    kept.totalCostLimit = 256 << 20
    return kept
  }()
  private var key: NSString { "\(file.path) \(modified.timeIntervalSince1970)" as NSString }

  var ready: CGImage? { Self.kept.object(forKey: key) }

  func load() async -> CGImage? {
    if let ready { return ready }
    let file = file
    let reading = Task.detached(priority: .userInitiated) { Task.isCancelled ? nil : Self.read(file) }
    guard let image = await withTaskCancellationHandler(operation: { await reading.value }, onCancel: { reading.cancel() }) else { return nil }
    Self.kept.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
    return image
  }

  private static func read(_ file: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double,
      width > 0, height > 0
    else { return nil }
    let scale = min(1, max(card.width / width, card.height / height))
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: (max(width, height) * scale).rounded(),
    ] as CFDictionary)
  }
}

/// The library's cards. With `move`, dragging a card to another's place asks to move it there.
struct NoodletGrid<Card: View>: View {
  let entries: [LibraryEntry]
  var move: ((String, String) -> Void)?
  @ViewBuilder let card: (LibraryEntry) -> Card
  @State private var frames: [String: CGRect] = [:]
  /// The card being dragged, where in it the pointer took hold, and where the pointer is.
  @State private var dragged: (id: String, grip: CGPoint, pointer: CGPoint)?

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 400), spacing: 18)], spacing: 22) {
      ForEach(entries) { entry in
        card(entry)
          .offset(offset(of: entry.id))
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[entry.id] = $0 }
          // The one in hand stays under the pointer while the others make room.
          .transaction { if dragged?.id == entry.id { $0.animation = nil } }
          .zIndex(dragged?.id == entry.id ? 1 : 0)
          // A press that moves is a drag, not a click on the card.
          .highPriorityGesture(drag(entry.id), including: move == nil ? .subviews : .all)
      }
    }.coordinateSpace(.named(Self.space))
  }

  private static var space: String { "cards" }
  private func offset(of id: String) -> CGSize {
    guard let dragged, dragged.id == id, let frame = frames[id] else { return .zero }
    return CGSize(width: dragged.pointer.x - dragged.grip.x - frame.minX, height: dragged.pointer.y - dragged.grip.y - frame.minY)
  }
  private func drag(_ id: String) -> some Gesture {
    DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
      .onChanged { value in
        guard let frame = frames[id] else { return }
        let grip = dragged?.grip ?? CGPoint(x: value.startLocation.x - frame.minX, y: value.startLocation.y - frame.minY)
        dragged = (id, grip, value.location)
        if let place = entries.first(where: { $0.id != id && frames[$0.id]?.contains(value.location) == true }) {
          withAnimation(.snappy) { move?(id, place.id) }
        }
      }
      .onEnded { _ in withAnimation(.snappy) { dragged = nil } }
  }
}

/// What a menu offers for publishing a noodlet; the pages are there once it is published.
struct NoodletPublishItems {
  let title: String
  let publish: () -> Void
  /// A private one still offers publishing, which then says it can't be.
  let isPrivate: Bool
  let togglePrivate: () throws -> Void
  var installPage: URL?
  var share: (() -> Void)?
  var page: URL?
}

/// The same items in a card's menu and in the File menu.
struct NoodletPublishMenu: View {
  let items: NoodletPublishItems
  var body: some View {
    Button(items.title) { items.publish() }
    if let page = items.installPage {
      Button("Copy Install Link") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(page.absoluteString, forType: .string)
      }
    }
    if let share = items.share { Button("Share on X") { share() } }
    if let page = items.page { Button("Show on GitHub") { NSWorkspace.shared.open(page) } }
    Toggle("Private", isOn: Binding(get: { items.isPrivate }, set: { _ in
      do { try items.togglePrivate() } catch { NSAlert(error: error).runModal() }
    }))
  }
}

/// A noodlet's preview image, filling the card's tile. An aspect-fill image is wider than the
/// tile, so it rides in an overlay: the card takes its width from the grid's column, not from
/// the preview, and never spills over the card beside it.
struct NoodletThumbnail: View {
  let image: Image
  var body: some View {
    Color.clear.frame(height: 160).overlay {
      image.resizable().aspectRatio(contentMode: .fill)
    }.clipped()
  }
}
