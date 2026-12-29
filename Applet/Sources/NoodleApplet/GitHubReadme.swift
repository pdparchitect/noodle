// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import NoodletRuntime
import SwiftUI

/// The README a published noodlet's repo shows. Applet writes its top and bottom from what the noodlet says about
/// itself, between marks, and every publish renews them; what is between and around them is the noodlet's or the person's.
@MainActor struct NoodletReadme {
  static let name = "README.md", iconName = ".github/icon.png", bannerName = ".github/banner.png", cardName = ".github/card.png"
  /// Raise this when what Applet writes changes and the pages already on GitHub need it too, as when the install link
  /// moves. Every noodlet published before then is listed under Changed until it is published again.
  nonisolated static let format = 1

  /// What the pictures in the repo were drawn from, kept in the README: two drawings of the same are never the same file.
  /// `words` tells one version of the noodlet's own README from another, so a page changed on GitHub stays until that does.
  struct Drawn: Equatable {
    var icon: String, picture: String?, card: String?, words: String?
    var mark: String { "icon:\(icon)" + (picture.map { " picture:\($0)" } ?? "") + (card.map { " card:\($0)" } ?? "") + (words.map { " words:\($0)" } ?? "") }
    init(icon: String, picture: String?, card: String?, words: String?) { (self.icon, self.picture, self.card, self.words) = (icon, picture, card, words) }
    init?(in readme: String) {
      guard let found = readme.firstMatch(of: #/<!-- noodlet-top icon:([0-9a-f]+)(?: picture:([0-9a-f]+))?(?: card:([0-9a-f]+))?(?: words:([0-9a-f]+))?/#) else { return nil }
      (icon, picture, card, words) = (String(found.1), found.2.map(String.init), found.3.map(String.init), found.4.map(String.init))
    }
  }

  let manifest: NoodletManifest
  let icon: NSImage?
  /// Its window on its own colour; nil when it has no picture.
  let banner: NSImage?
  /// What its link shows wherever it is shared; nil when it has no picture.
  private let card: NSImage?
  /// The text Applet's parts go around, from the noodlet's own README or else the repo's.
  private let base: String?
  /// The noodlet someone else published that this one started as, as a link.
  private let basedOn: String?
  private let now: Drawn, there: Drawn?

  /// `own` is the noodlet's README and `there` the repo's, nil in a new one. Nil when Applet has no part in it:
  /// the noodlet's has an install button already, or the person took Applet's marks out of the repo's.
  init?(_ package: NoodletPackage, own: String?, there: String?, picture: Data?, original: GitHubNoodlet?) {
    if let own, !Self.isMarked(own), own.contains("https://get.usenoodle.app/") { return nil }
    if let there, !Self.isMarked(there) { return nil }
    manifest = package.manifest
    let drawnThere = there.flatMap(Drawn.init(in:)), written = own.map { String(NoodletPackage.digest(Data(Self.words(in: $0).utf8)).prefix(12)) }
    // The page was made from this same README: what differs in it is the person's.
    base = written != nil && written == drawnThere?.words ? there : own ?? there
    self.there = drawnThere
    basedOn = original.map { "Based on <a href=\"\(Self.html($0.page().absoluteString))\">\(Self.html($0.name))</a>" }
      ?? there?.firstMatch(of: #/Based on <a href="https://github\.com/[^"<>]+">[^<>]+</a>/#).map { String($0.0) }
    let image = picture.flatMap(NSImage.init(data:)), bar = manifest.window?.titlebar
    let drawnFrom = [NoodletIcon.fingerprint(manifest, package: package.url), bar.map { "\($0)" } ?? ""]
    let iconMark = String(NoodletPackage.digest(Data(drawnFrom.joined(separator: "\n").utf8)).prefix(12))
    let pictureMark = image == nil ? nil : picture.map(Self.mark)
    let cardMark = pictureMark.map { String(NoodletPackage.digest(Data([iconMark, $0, package.manifest.title].joined(separator: "\n").utf8)).prefix(12)) }
    now = Drawn(icon: iconMark, picture: pictureMark, card: cardMark, words: written)
    let icon = NoodletIcon.image(manifest, package: package.url).map { NSImage(cgImage: $0, size: NSSize(width: 256, height: 256)) }
    self.icon = icon
    banner = image.flatMap { ImageRenderer(content: NoodletBanner(manifest: package.manifest, picture: $0)).nsImage }
    card = image.flatMap { ImageRenderer(content: NoodletCardPicture(title: package.manifest.title, icon: icon, picture: $0)).nsImage }
  }

  /// Whether its picture is one the repo doesn't show yet.
  var hasNewPicture: Bool { now.picture != nil && now.picture != there?.picture }

  /// Whether the repo's page was made from `picture`.
  func shows(_ picture: Data) -> Bool { there?.picture == Self.mark(picture) }
  private static func mark(_ picture: Data) -> String { String(NoodletPackage.digest(picture).prefix(12)) }

  /// Without `picture` the repo's own one stays, if it has one.
  private func drawn(picture: Bool) -> Drawn {
    let picture = picture || !hasNewPicture
    return Drawn(icon: now.icon, picture: picture ? now.picture ?? there?.picture : there?.picture,
                 card: picture ? now.card ?? there?.card : there?.card, words: now.words)
  }

  /// The pictures the repo lacks.
  func pictures(picture: Bool) -> [(name: String, data: Data)] {
    let drawn = drawn(picture: picture)
    guard drawn != there, text(for: nil, picture: picture).contains("<!-- noodlet-top ") else { return [] }
    var files: [(name: String, data: Data)] = []
    if drawn.icon != there?.icon, let data = icon.flatMap(Self.png) { files.append((Self.iconName, data)) }
    if let shown = drawn.picture, shown == now.picture, let data = banner.flatMap(Self.png) { files.append((Self.bannerName, data)) }
    if drawn.card != there?.card, let data = card.flatMap(Self.png) { files.append((Self.cardName, data)) }
    return files
  }

  func text(for target: GitHubNoodlet?, picture: Bool) -> String {
    let drawn = drawn(picture: picture)
    let top = "<!-- noodlet-top \(drawn.mark) Noodle Applet writes this part -->\n" + top(target, banner: drawn.picture != nil) + "\n<!-- /noodlet-top -->"
    let bottom = "<!-- noodlet-bottom Noodle Applet writes this part -->\n" + bottom + "\n<!-- /noodlet-bottom -->"
    guard let base, Self.isMarked(base) else { return [top, words, bottom].filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n" }
    return base.replacing(Self.topPart, maxReplacements: 1) { _ in top }.replacing(Self.bottomPart, maxReplacements: 1) { _ in bottom }
  }

  private static var topPart: Regex<Substring> { #/(?s)<!-- noodlet-top .*?<!-- /noodlet-top -->/# }
  private static var bottomPart: Regex<Substring> { #/(?s)<!-- noodlet-bottom .*?<!-- /noodlet-bottom -->/# }
  private static func isMarked(_ text: String) -> Bool { text.contains(topPart) || text.contains(bottomPart) }

  /// What isn't Applet's, without a title of its own, as the page has one.
  var words: String { Self.words(in: base ?? "") }
  private static func words(in readme: String) -> String {
    let text = readme.replacing(Self.topPart, with: "").replacing(Self.bottomPart, with: "")
      .replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasPrefix("# ") else { return text }
    return text.drop { $0 != "\n" }.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The keys it says it listens for and what each does.
  var controls: [(keys: [String], does: String)] {
    guard let pad = manifest.controls else { return [] }
    let names = ["left": "←", "right": "→", "up": "↑", "down": "↓", "escape": "Esc"]
    func key(_ name: String) -> String { names[name] ?? name.capitalized }
    return pad.pads.filter { !$0.keys.isEmpty }.map { ($0.keys.map(key), "Directions") }
      + pad.buttons.compactMap { button in button.label.map { ([key(button.key)], $0) } }
      + (pad.menu.map { [([key($0)], "Menu")] } ?? [])
  }

  var facts: [String] {
    let asks = (manifest.permissions ?? []).compactMap { NoodletManifest.permissionNames[$0] }
    var facts = [asks.isEmpty ? "Asks for no permissions." : "Asks before it uses \(asks.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))."]
    if manifest.window?.mini != nil { facts.append("Has a mini window that floats over other apps.") }
    let sites = (manifest.embeds ?? []).compactMap { URL(string: $0)?.host() }
    if !sites.isEmpty { facts.append("Shows content from \(sites.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))).") }
    return facts
  }

  private func top(_ target: GitHubNoodlet?, banner: Bool) -> String {
    let title = Self.html(manifest.title)
    var lines = ["<p align=\"center\"><img src=\"\(Self.iconName)\" width=\"104\" alt=\"\"></p>", "<h1 align=\"center\">\(title)</h1>"]
    if let summary = manifest.summary, !summary.isEmpty { lines.append("<p align=\"center\">\(Self.html(summary))</p>") }
    lines.append("<p align=\"center\"><a href=\"\(Self.html(target?.installPage.absoluteString ?? ""))\"><img src=\"https://get.usenoodle.app/button.svg\" alt=\"Install in Noodle Applet\"></a></p>")
    if banner { lines.append("<p align=\"center\"><img src=\"\(Self.bannerName)\" alt=\"\(title)\"></p>") }
    return lines.joined(separator: "\n")
  }

  private var bottom: String {
    var parts: [String] = []
    if !controls.isEmpty {
      parts.append("### Controls")
      parts.append((["| Key | What it does |", "| --- | --- |"] + controls.map { row in
        "| \(row.keys.map { "<kbd>\(Self.html($0))</kbd>" }.joined(separator: " ")) | \(Self.html(row.does).replacingOccurrences(of: "|", with: "&#124;")) |"
      }).joined(separator: "\n"))
    }
    parts.append("### Good to Know")
    parts.append(facts.map { "- " + Self.html($0) }.joined(separator: "\n"))
    parts.append("---")
    parts.append("<p align=\"center\"><sub>\(basedOn.map { $0 + ". " } ?? "")Made with <a href=\"https://usenoodle.app\">Noodle</a>. Runs in <a href=\"https://usenoodle.app\">Noodle Applet</a>, for Mac.</sub></p>")
    // The blank line lets GitHub read what follows the mark as Markdown.
    return "\n" + parts.joined(separator: "\n\n") + "\n"
  }

  /// Its own words, shown as they are.
  private static func html(_ text: String) -> String {
    text.map { $0.isNewline ? " " : ["&": "&amp;", "<": "&lt;", ">": "&gt;", "\"": "&quot;"][$0] ?? String($0) }.joined()
  }
  private static func png(_ image: NSImage) -> Data? {
    image.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
  }
}

/// A noodlet's window on its own colour, whatever its shape.
private struct NoodletBanner: View {
  let manifest: NoodletManifest
  let picture: NSImage

  var body: some View {
    let colour = NoodletIcon.colour(of: manifest), pixels = picture.representations.first.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? picture.size
    let shape = max(pixels.width, 1) / max(pixels.height, 1), width = min(1180, 760 * shape), bar = manifest.window?.titlebar ?? .visible
    let edge = RoundedRectangle(cornerRadius: 18, style: .continuous)
    ZStack {
      LinearGradient(colors: [colour.mix(with: .white, by: 0.35), colour, colour.mix(with: .black, by: 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
      Circle().fill(.white.opacity(0.16)).frame(width: 900).blur(radius: 160).offset(x: -480, y: -340)
      VStack(spacing: 0) {
        if bar == .visible {
          buttons.frame(width: width, height: 40, alignment: .leading).background(Color(white: 0.13))
            .overlay { Text(manifest.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1).padding(.horizontal, 90) }
        }
        Image(nsImage: picture).resizable().interpolation(.high).frame(width: width, height: width / shape)
          .overlay(alignment: .topLeading) { if bar == .hidden || bar == .tall { buttons.frame(height: 40) } }
      }
      .clipShape(edge).overlay(edge.strokeBorder(.white.opacity(0.22), lineWidth: 1))
      .shadow(color: .black.opacity(0.45), radius: 50, y: 28)
    }
    .frame(width: 1600, height: width / shape + (bar == .visible ? 40 : 0) + 180)
    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
  }

  private var buttons: some View {
    HStack(spacing: 9) {
      ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { value in
        Circle().fill(Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)).frame(width: 14)
      }
    }.padding(.leading, 18)
  }
}

/// Its picture with a badge in the corner that offers it, in the shape X and others show a link in. X writes the page's
/// title over the bottom left.
struct NoodletCardPicture: View {
  let title: String
  let icon: NSImage?
  let picture: NSImage

  var body: some View {
    let shape = max(picture.size.width, 1) / max(picture.size.height, 1)
    ZStack {
      image.scaledToFill().frame(width: 1200, height: 628)
      // A tall window would lose most of itself.
      if shape < 1.4 {
        image.scaledToFill().frame(width: 1200, height: 628).blur(radius: 40).overlay(.black.opacity(0.35))
        image.scaledToFit().frame(height: 628).shadow(color: .black.opacity(0.5), radius: 40)
      }
    }
    .frame(width: 1200, height: 628)
    .overlay(alignment: .bottomTrailing) {
      HStack(spacing: 18) {
        if let icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 64, height: 64) }
        Text(title).font(.system(size: 32, weight: .bold)).lineLimit(1)
        Text("Install").font(.system(size: 26, weight: .semibold)).padding(.horizontal, 34).frame(height: 58)
          .background(Color(red: 0.04, green: 0.49, blue: 1), in: Capsule())
      }
      .foregroundStyle(.white).padding(16).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 30, style: .continuous)).padding(32)
      // A long name is cut before it reaches X's title.
      .padding(.leading, 480)
    }
    .clipped()
  }

  private var image: Image { Image(nsImage: picture).resizable().interpolation(.high) }
}

/// The page as people will see it, before it goes anywhere.
struct NoodletReadmeView: View {
  let readme: NoodletReadme
  let picture: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(spacing: 8) {
        if let icon = readme.icon { Image(nsImage: icon).resizable().frame(width: 52, height: 52) }
        Text(readme.manifest.title).font(.title2.bold())
        if let summary = readme.manifest.summary, !summary.isEmpty { Text(summary) }
        Text("Install in Noodle Applet").font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 24)
          .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 5))
          .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.18)))
        if let banner = readme.banner, picture || !readme.hasNewPicture { Image(nsImage: banner).resizable().scaledToFit() }
      }.frame(maxWidth: .infinity).multilineTextAlignment(.center)
      ForEach(Array(readme.words.components(separatedBy: "\n").enumerated()), id: \.offset) { line in
        if !line.element.trimmingCharacters(in: .whitespaces).isEmpty { words(line.element) }
      }
      if !readme.controls.isEmpty {
        Text("Controls").font(.headline)
        ForEach(Array(readme.controls.enumerated()), id: \.offset) { row in
          HStack { Text(row.element.keys.joined(separator: " ")).monospaced().frame(width: 90, alignment: .leading); Text(row.element.does) }
        }
      }
      Text("Good to Know").font(.headline)
      ForEach(readme.facts, id: \.self) { Text("• " + $0) }
    }
    .font(.callout).padding(16).frame(maxWidth: .infinity, alignment: .leading)
  }

  private func words(_ line: String) -> some View {
    let heading = line.prefix { $0 == "#" }.count, item = line.firstMatch(of: #/^\s*[-*+] /#) != nil
    let text = heading > 0 ? line.dropFirst(heading).trimmingCharacters(in: .whitespaces) : item ? line.replacing(#/^\s*[-*+] /#, with: "• ") : line
    return Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
      .font(heading > 0 ? .headline : .callout)
  }
}
