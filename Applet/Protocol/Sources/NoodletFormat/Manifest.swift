// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import SurfaceWire

/// An embedding app and its command-line helper declare the same <product>[-channel]-applet
/// scheme. Only the product names files and the page API. Signing and IPC identities are separate.
public enum AppletFormat {
    public static let embeddedScheme = Bundle.main.object(forInfoDictionaryKey: "EmbeddedAppletScheme") as? String
    private static let product = embeddedScheme?.split(separator: "-").first.map(String.init)
    public static let title = product == nil ? "Noodlet" : "Applet"
    public static let noun = title.lowercased()
    public static let indefinite = product == nil ? "a noodlet" : "an applet"
    public static let scriptName = product ?? "noodle"
    public static let packageExtension = product.map { $0 + "applet" }
    public static let manifest = product == nil ? "noodlet.json" : "applet.json"

    // Packages created before the host had its own format keep their original paths and saved data.
    public static func manifestName(in package: URL) -> String {
        package.pathExtension == "noodlet" ? "noodlet.json" : manifest
    }
}

/// Where a noodlet's files are published, and the version this copy last matched.
public struct NoodletSource: Codable, Sendable, Equatable {
  public var repository: String
  public var commit: String
  public var folder: String?
  /// A digest of this copy's files as they were in that version, which says whether they have changed since.
  public var content: String?
  /// Someone else's noodlet this one started as, `owner/name/folder`, until its first publish has gone through.
  public var startedAs: String?
  /// Which kind of page Applet had written for it, to tell when a newer one is waiting to be published.
  public var page: Int?
  public init(repository: String, commit: String, folder: String? = nil, content: String? = nil) {
    self.repository = repository
    self.commit = commit
    self.folder = folder
    self.content = content
  }
}

public struct NoodletManifest: Codable, Sendable, Equatable {
  public var version: Int
  public var title: String
  public var runtime: String
  public var entry: String
  public var summary: String?
  public var symbol: String?
  /// A hex colour its icon has behind its symbol; none takes one from its title.
  public var color: String?
  /// How its icon is drawn; none takes a style from its title. A package's own icon.png comes first.
  public var iconStyle: IconStyle?
  public var window: NoodletWindowOptions?
  /// Protected resources the user is asked about before the noodlet starts.
  public var permissions: [String]?
  /// Groups the noodlet under one library sidebar category; untagged noodlets appear only in All.
  public var category: String?
  /// The keys a game listens for, shown as a controller to people watching on a phone.
  public var controls: Gamepad?
  public var playCategory: String? { Gamepad.playCategory(category: category, hasControls: controls != nil) }
  public var isGame: Bool { Gamepad.isGame(category: category, hasControls: controls != nil) }
  public var legacyIsGame: Bool { Gamepad.legacyIsGame(category: category, hasControls: controls != nil) }
  /// Whether the page keeps running as a floating picture. Games pause by default.
  public enum Minimized: String, Codable, Sendable { case pause, play }
  public var minimized: Minimized?
  public var pausesWhenSmall: Bool { minimized.map { $0 == .pause } ?? isGame }
  /// What the page is laid out for; none means a desktop window.
  public var layout: Layout?
  /// Where it works best when opened from another device; none means either.
  public var runs: Placement?
  /// The look its page sees; none follows the device's appearance.
  public var theme: Theme?
  /// How it presents itself, as in a web app's manifest; none is a web page.
  public var display: Display?
  /// Which way a phone shows it; none turns with the phone.
  public var orientation: Orientation?
  /// A hex colour shown until the page paints its own, such as while it loads.
  public var backgroundColor: String?
  /// Web sites the page may show in its frames, each an https origin such as
  /// https://player.vimeo.com. The page itself always stays on its package.
  public var embeds: [String]?
  /// Whether it also runs in an ordinary browser, from its own files alone, so its install page can play it.
  public var web: Bool?
  /// Whether everything in it works by touch, so its install page can play it on a phone too. Only of use with `web`.
  public var touch: Bool?
  /// Files it can't start without, which its install page downloads before it plays it. Applet has them already.
  public var assets: [String]?
  /// Menus it adds to the Mac's menu bar while it is in front.
  public var menus: [NoodletMenu]?
  /// Whether it is only for the person: one with personal things or other people's work in it is never published.
  public var isPrivate: Bool?
  /// Files publishing leaves out, as patterns in the form a `.gitignore` has them.
  public var ignore: [String]?
  /// The repo it was installed from or published to; only information, and none when it can't be read.
  public var source: NoodletSource?
  public enum Layout: String, Codable, Sendable, CaseIterable {
    /// A window with a pointer, which a phone shows at desktop width.
    case desktop
    /// A phone's touch screen.
    case phone
    /// Any size.
    case adaptive
  }
  public enum IconStyle: String, Codable, Sendable, CaseIterable {
    /// Its symbol on its colour.
    case plain
    /// Its symbol over shapes in shades of its colour.
    case pattern
    /// Its symbol as a solid object.
    case toy
    /// Its symbol large and tilted, over a bold shape.
    case poster
  }
  public enum Theme: String, Codable, Sendable, CaseIterable {
    case system, light, dark
  }
  public enum Display: String, Codable, Sendable, CaseIterable {
    /// A web page: it scrolls and zooms, and its text can be selected.
    case browser
    /// An app: it fits its view, without page scrolling, zoom, text selection or long-press menu.
    case standalone
    /// An app that also takes the whole screen, with the device's and Noodle's bars out of the way.
    case fullscreen
    /// Whether it fits its view as an app does.
    public var fitsView: Bool { self != .browser }
  }
  public enum Orientation: String, Codable, Sendable, CaseIterable {
    case any, portrait, landscape
  }
  public enum Placement: String, Codable, Sendable, CaseIterable {
    /// On the device it is opened on, such as a noodlet that picks the phone's files or uses its camera.
    case device
    /// On the Hub that keeps it, shown live, such as one that does heavy work.
    case hub
  }
  public static let knownCategories = [
    "games", "productivity", "utilities", "developer", "data",
    "creativity", "media", "writing", "learning", "lifestyle",
  ]
  private static let categorySymbols = [
    "games": "gamecontroller", "productivity": "checklist", "utilities": "wrench.and.screwdriver",
    "developer": "chevron.left.forwardslash.chevron.right", "data": "chart.bar",
    "creativity": "paintbrush", "media": "play.rectangle", "writing": "text.alignleft",
    "learning": "graduationcap", "lifestyle": "heart",
  ]
  public static func symbol(forCategory category: String) -> String { categorySymbols[category] ?? "square.grid.2x2" }
  public static let knownPermissions = ["microphone", "camera", "speech-recognition", "screen-capture", "local-network", "bluetooth"]
  /// Each permission as a question names it.
  public static let permissionNames = [
    "microphone": "the microphone", "camera": "the camera", "speech-recognition": "speech recognition",
    "screen-capture": "screen recording", "local-network": "devices on your local network",
    "bluetooth": "Bluetooth",
  ]
  /// Each permission as a list of them shows it.
  public static let permissionTitles = [
    "microphone": "Microphone", "camera": "Camera", "speech-recognition": "Speech Recognition",
    "screen-capture": "Screen Recording", "local-network": "Local Network",
    "bluetooth": "Bluetooth",
  ]
  /// Content rules that keep a page's own loads off the device it runs on and the network it is
  /// on, for one not allowed local-network. They match the address as written, after WebKit
  /// writes an IPv4 address the usual way; a name for a local address gets past them.
  public static let localNetworkRules: String = {
    let rules = localNetworkPatterns.map { ["trigger": ["url-filter": $0], "action": ["type": "block"]] }
    return String(decoding: try! JSONSerialization.data(withJSONObject: rules), as: UTF8.self)
  }()
  /// Whether `url` is on this machine or its local network, as the rules have it.
  public static func isLocalNetwork(_ url: String) -> Bool {
    let url = url.lowercased()
    return localNetworkFilters.contains { $0.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil }
  }
  private static let localNetworkFilters = localNetworkPatterns.map { try! NSRegularExpression(pattern: $0) }
  private static let localNetworkPatterns: [String] = {
    let hosts = [
      // A name may end in a dot and still be the same name.
      "localhost\\.?[:/]", "[^/]*\\.localhost\\.?[:/]", "[^/]*\\.local\\.?[:/]", "[^/]*@", "\\[",
      "127\\.", "10\\.", "0\\.", "192\\.168\\.", "169\\.254\\.", "172\\.1[6-9]\\.", "172\\.2[0-9]\\.", "172\\.3[01]\\.",
      "100\\.6[4-9]\\.", "100\\.[7-9][0-9]\\.", "100\\.1[01][0-9]\\.", "100\\.12[0-7]\\.", "198\\.1[89]\\.",
      "22[4-9]\\.", "2[3-5][0-9]\\.",
    ]
    return hosts.map { "^[a-z]+://" + $0 }
  }()
  public init(
    title: String, runtime: String = "html", entry: String = "index.html",
    summary: String? = nil, symbol: String? = nil
  ) {
    version = 1
    self.title = title
    self.runtime = runtime
    self.entry = entry
    self.summary = summary
    self.symbol = symbol
  }
  enum CodingKeys: String, CodingKey {
    case version, title, runtime, entry, summary, symbol, color, iconStyle, window, permissions, category, controls, layout, runs, theme
    case display, orientation, minimized, backgroundColor, embeds, web, touch, assets, menus, ignore, source
    case isPrivate = "private"
  }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    title = try c.decode(String.self, forKey: .title)
    runtime = try c.decode(String.self, forKey: .runtime)
    entry = try c.decode(String.self, forKey: .entry)
    summary = try c.decodeIfPresent(String.self, forKey: .summary)
    symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
    color = try c.decodeIfPresent(String.self, forKey: .color)
    if let color, !Self.isHexColour(color) {
      throw AppletError("Unknown color \(color.prefix(40)). Use a hex colour such as #1d1d1f.")
    }
    iconStyle = try Self.hint(.iconStyle, in: c, known: "plain, pattern, toy or poster")
    window = try c.decodeIfPresent(NoodletWindowOptions.self, forKey: .window)
    // One named twice is asked for once.
    permissions = try c.decodeIfPresent([String].self, forKey: .permissions)?.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    category = try c.decodeIfPresent(String.self, forKey: .category)
    controls = try c.decodeIfPresent(Gamepad.self, forKey: .controls)
    layout = try Self.hint(.layout, in: c, known: "desktop, phone or adaptive")
    runs = try Self.hint(.runs, in: c, known: "device or hub")
    theme = try Self.hint(.theme, in: c, known: "system, light or dark")
    display = try Self.hint(.display, in: c, known: "browser, standalone or fullscreen")
    minimized = try Self.hint(.minimized, in: c, known: "pause or play")
    orientation = try Self.hint(.orientation, in: c, known: "any, portrait or landscape")
    backgroundColor = try c.decodeIfPresent(String.self, forKey: .backgroundColor)
    // Only a hex colour: it goes into the page's style as it is.
    if let colour = backgroundColor, !Self.isHexColour(colour) {
      throw AppletError("Unknown backgroundColor \(colour.prefix(40)). Use a hex colour such as #1d1d1f.")
    }
    embeds = try c.decodeIfPresent([String].self, forKey: .embeds)
    web = try c.decodeIfPresent(Bool.self, forKey: .web)
    touch = try c.decodeIfPresent(Bool.self, forKey: .touch)
    assets = try c.decodeIfPresent([String].self, forKey: .assets)
    menus = try c.decodeIfPresent([NoodletMenu].self, forKey: .menus)
    isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate)
    ignore = try c.decodeIfPresent([String].self, forKey: .ignore)
    source = try? c.decodeIfPresent(NoodletSource.self, forKey: .source)
  }
  /// The sites it embeds as a person reads them: their hosts, with a port other than 443.
  public var embeddedSites: [String] {
    (embeds ?? []).compactMap(Self.embedOrigin).map { String($0.dropFirst("https://".count)) }
  }
  /// Whether its page may show `url` in a frame.
  public func mayEmbed(_ url: URL) -> Bool { Self.mayEmbed(url, in: embeds ?? []) }
  /// Whether `url` belongs to one of the sites `embeds` lists, by scheme, host and port, whatever
  /// its path. A wildcard or a path never matches: each listed site is a whole https origin.
  public static func mayEmbed(_ url: URL, in embeds: [String]) -> Bool {
    guard let origin = origin(of: url) else { return false }
    return embeds.contains { embedOrigin($0) == origin }
  }
  /// `url`'s https origin as embeds are compared: its host in lower case, and its port unless 443.
  private static func origin(of url: URL) -> String? {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), isSiteName(host) else { return nil }
    return "https://" + host + (url.port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? "")
  }
  /// An embeds entry as the origin it names, or nil unless it is a whole https site: no user,
  /// path, query, fragment or wildcard.
  private static func embedOrigin(_ entry: String) -> String? {
    guard let url = URL(string: entry), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path)
    else { return nil }
    return origin(of: url)
  }
  /// A host as a name or address, with nothing that could stand for more than one.
  private static func isSiteName(_ host: String) -> Bool {
    !host.isEmpty && host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
  }
  /// Says plainly what is wrong with an embeds entry that is not a whole https site.
  private static func checkEmbed(_ entry: String) throws {
    let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
    let shown = entry.prefix(80)
    guard !text.isEmpty else { throw AppletError("An embed is empty. Use a site such as https://player.vimeo.com.") }
    let scheme = text.range(of: "://").map { text[..<$0.lowerBound].lowercased() }
    guard scheme == "https" else {
      let rest = text.range(of: "://").map { text[$0.upperBound...] } ?? Substring(text)
      let site = rest.prefix { !"/?#".contains($0) }
      throw AppletError("Embed \(shown) must use https, such as https://\(site.prefix(80)).")
    }
    if text.contains("*") {
      throw AppletError("Embed \(shown) cannot use a wildcard. List each site, such as https://player.vimeo.com.")
    }
    guard embedOrigin(entry) == nil else { return }
    if let url = URL(string: text), let host = url.host?.lowercased(), isSiteName(host) {
      let port = url.port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? ""
      throw AppletError("Embed \(shown) is not a whole site. List only https://\(host)\(port).")
    }
    throw AppletError("Embed \(shown) is not a site. Use one such as https://player.vimeo.com.")
  }
  public static func isHexColour(_ text: String) -> Bool {
    let digits = text.dropFirst()
    return text.first == "#" && [3, 6].contains(digits.count) && digits.allSatisfy(\.isHexDigit)
  }
  /// A hint the manifest names, refusing a value it does not know with what it may be instead.
  private static func hint<Hint: RawRepresentable<String>>(
    _ key: CodingKeys, in c: KeyedDecodingContainer<CodingKeys>, known: String
  ) throws -> Hint? {
    guard let value = try c.decodeIfPresent(String.self, forKey: key) else { return nil }
    guard let hint = Hint(rawValue: value) else {
      throw AppletError("Unknown \(key.rawValue) \(value.prefix(40)). Use \(known).")
    }
    return hint
  }
  /// Whether the Hub may stream it to another device. Everything a noodlet can ask for, the
  /// camera, microphone, screen and Bluetooth, belongs to the device showing it; streamed from the Hub it
  /// would get the Hub's, so one that asks runs on the device.
  public var streams: Bool { (permissions ?? []).isEmpty }
  /// Where it runs when opened from another device: where the person last chose, else where its
  /// bot said, else on the device, unless only the device can run it or `hubRuns` says its Hub may not.
  public func placement(chosen: Placement?, hubRuns: Bool = true) -> Placement {
    streams && hubRuns ? chosen ?? runs ?? .device : .device
  }
  public func validate() throws {
    try window?.validate()
    do { try controls?.validate() } catch let error as Gamepad.Invalid { throw AppletError(error.message) }
    for permission in permissions ?? [] where !Self.knownPermissions.contains(permission) {
      throw AppletError("Unknown permission \(permission.prefix(40)). Use \(Self.knownPermissions.joined(separator: ", ")).")
    }
    if web == true, let permission = permissions?.first {
      throw AppletError("With \"web\": true it runs in an ordinary browser too, which can't give it \(permission). Remove one of them.")
    }
    for asset in assets ?? [] { try NoodletPath.validate(asset) }
    for entry in embeds ?? [] { try Self.checkEmbed(entry) }
    try NoodletMenu.validate(menus ?? [])
    if let category, !Self.knownCategories.contains(category) {
      throw AppletError("Unknown category \(category.prefix(40)). Use \(Self.knownCategories.joined(separator: ", ")).")
    }
    guard version == 1 else { throw AppletError("Unsupported \(AppletFormat.noun) version \(version).") }
    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 200
    else { throw AppletError("\(AppletFormat.embeddedScheme == nil ? "A noodlet" : "An applet") needs a title of 1–200 characters.") }
    guard runtime == "html" else { throw AppletError("Runtime must be html.") }
    try NoodletPath.validate(entry)
    guard entry.hasSuffix(".html") else { throw AppletError("The entry must be an .html file.") }
  }
}
