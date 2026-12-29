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
  /// Only where a list of hidden noodlets can bring one back.
  var hides = true

  private func icon(_ size: CGFloat) -> some View {
    Image(nsImage: library.icon(of: entry) ?? NSImage()).resizable().frame(width: size, height: size).accessibilityHidden(true)
  }

  var body: some View {
    let thumbnail = library.thumbnail(of: entry)
    let running = runtime.isRunning(entry.id)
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
          if let image = NSImage(contentsOf: thumbnail) {
            NoodletThumbnail(image: image)
          } else {
            icon(72).shadow(color: .black.opacity(0.25), radius: 8, y: 3)
          }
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
      }.buttonStyle(.plain)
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
    .contextMenu {
      Button("Open") { runtime.open(entry.package) }
      if running {
        Button("Stop") { runtime.stop(entry.id) }
      }
      if let target = runtime.castTarget(for: entry.id) { NoodletCastMenu(target: target) }
      Button("Reveal Package") {
        NSWorkspace.shared.activateFileViewerSelecting([entry.package.url])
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

/// What a menu offers for publishing a noodlet; the pages are there once it is published.
struct NoodletPublishItems {
  let title: String
  let publish: () -> Void
  var installPage: URL?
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
    if let page = items.page { Button("Show on GitHub") { NSWorkspace.shared.open(page) } }
  }
}

/// A noodlet's preview image, filling the card's tile. An aspect-fill image is wider than the
/// tile, so it rides in an overlay: the card takes its width from the grid's column, not from
/// the preview, and never spills over the card beside it.
struct NoodletThumbnail: View {
  let image: NSImage
  var body: some View {
    Color.clear.frame(height: 160).overlay {
      Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
    }.clipped()
  }
}
