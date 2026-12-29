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
  /// Its picture; nil when it has none.
  let picture: NSImage?
  /// What its link shows wherever it is shared; nil when it has no picture.
  private let card: NSImage?
  /// The text Applet's parts go around, from the noodlet's own README or else the repo's.
  private let base: String?
  /// The noodlet someone else published that this one started as, as a link.
  private let basedOn: String?
  private let now: Drawn, there: Drawn?
  /// Whether its picture is one of its files, and where the repo has one already.
  private let ownsPicture: Bool, kept: String?

  /// `own` is the noodlet's README and `there` the repo's, nil in a new one. Nil when Applet has no part in it:
  /// the noodlet's has an install button already, or the person took Applet's marks out of the repo's.
  /// `kept` is where the repo has a picture for the page already.
  init?(_ package: NoodletPackage, own: String?, there: String?, picture: Data?, kept: String? = nil, original: GitHubNoodlet?) {
    if let own, !Self.isMarked(own), own.contains("https://get.usenoodle.app/") { return nil }
    if let there, !Self.isMarked(there) { return nil }
    manifest = package.manifest
    ownsPicture = (try? NoodletPath.child("preview.png", in: package.url)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    self.kept = kept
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
    self.picture = image
    card = image.flatMap { ImageRenderer(content: NoodletCardPicture(title: package.manifest.title, icon: icon, picture: $0)).nsImage }
  }

  /// Whether its picture is one the repo doesn't show yet.
  var hasNewPicture: Bool { now.picture != nil && (now.picture != there?.picture || !ownsPicture && kept == nil) }

  /// Whether the repo's page was made from `picture`.
  static func shows(_ picture: Data, in readme: String) -> Bool { Drawn(in: readme)?.picture == mark(picture) }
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
    if drawn.card != there?.card, let data = card.flatMap(Self.png) { files.append((Self.cardName, data)) }
    return files
  }

  func text(for target: GitHubNoodlet?, picture: Bool) -> String {
    let drawn = drawn(picture: picture)
    let top = "<!-- noodlet-top \(drawn.mark) Noodle Applet writes this part -->\n" + top(target, picture: drawn.picture == nil ? nil : ownsPicture ? "preview.png" : picture && hasNewPicture ? NoodletPublisher.pictureName : kept) + "\n<!-- /noodlet-top -->"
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

  /// The page's button, drawn by the site it opens. One that runs on the web is offered there first; Install is on the
  /// same page.
  var button: (image: String, label: String) {
    guard manifest.web == true else { return ("button.svg", "Install in Noodle Applet") }
    return manifest.category == "games" ? ("button-play.svg", "Play in Browser") : ("button-try.svg", "Try in Browser")
  }

  /// Its last words stay together, so none is left on a line of its own. GitHub has no other say in how a line wraps.
  var summary: String? {
    guard let text = manifest.summary, !text.isEmpty else { return nil }
    let end = text.suffix(32)
    guard end.count < text.count, let space = end.firstIndex(of: " ") else { return text }
    return text[...space] + text[text.index(after: space)...].replacingOccurrences(of: " ", with: "\u{a0}")
  }

  /// How wide a tall picture is shown, or it would fill the page; nil for one that fits.
  var width: Int? {
    guard let pixels = picture?.representations.first, pixels.pixelsWide > 0, pixels.pixelsHigh > 0 else { return nil }
    let shape = Double(pixels.pixelsWide) / Double(pixels.pixelsHigh), height = 620.0
    return min(Double(pixels.pixelsWide), 838) / shape > height ? Int(height * shape) : nil
  }

  private func top(_ target: GitHubNoodlet?, picture: String?) -> String {
    let title = Self.html(manifest.title)
    var lines = ["<p align=\"center\"><img src=\"\(Self.iconName)\" width=\"104\" alt=\"\"></p>", "<h1 align=\"center\">\(title)</h1>"]
    if let summary { lines.append("<p align=\"center\">\(Self.html(summary).replacingOccurrences(of: "\u{a0}", with: "&nbsp;"))</p>") }
    lines.append("<p align=\"center\"><a href=\"\(Self.html(target?.installPage.absoluteString ?? ""))\"><img src=\"https://get.usenoodle.app/\(button.image)\" alt=\"\(button.label)\"></a></p>")
    if let picture { lines.append("<p align=\"center\"><img src=\"\(picture)\"\(width.map { " width=\"\($0)\"" } ?? "") alt=\"\(title)\"></p>") }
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
        if let summary = readme.summary { Text(summary) }
        HStack(spacing: 5) {
          if readme.manifest.web == true { Image(systemName: "play.fill").imageScale(.small) }
          Text(readme.button.label)
        }
        .font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 24)
        .background(Color(red: 0.04, green: 0.49, blue: 1), in: RoundedRectangle(cornerRadius: 5))
        if let shown = readme.picture, picture || !readme.hasNewPicture {
          Image(nsImage: shown).resizable().scaledToFit().frame(maxWidth: readme.width.map { CGFloat($0) / 2 })
        }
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
