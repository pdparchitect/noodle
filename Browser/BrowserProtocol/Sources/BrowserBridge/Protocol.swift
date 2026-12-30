// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
// Apple platforms get live views as well; elsewhere only what crosses the wire.
#if canImport(Surface)
@_exported import Surface
#else
@_exported import SurfaceWire
#endif

public struct BrowserError: LocalizedError, Sendable {
    public let message: String
    public let unavailable: Bool
    public var errorDescription: String? { message }
    public init(_ message: String, unavailable: Bool = false) { self.message = message; self.unavailable = unavailable }
}

public enum BrowserOperation: String, Codable, CaseIterable, Sendable {
    case list, status, tabs, open, navigate, back, forward, reload, close
    case inspect, eval, click, fill, key, scroll, screenshot, upload, downloads, download, dialog, present
    case move, mouseReset = "mouse-reset"
    case history, bookmarks
    case webMCPList = "webmcp-list", webMCPCall = "webmcp-call"
    case bookmarkAdd = "bookmark-add", bookmarkUpdate = "bookmark-update", bookmarkRemove = "bookmark-remove"
    /// Managing browsers, for Noodle and Noodle Hub only: making one, changing one and deleting one.
    case create = "browser-create", update = "browser-update", delete = "browser-delete"
    /// A person watching and using a tab from Noodle or Noodle Hub, whatever bots are allowed:
    /// the connection stays open, video coming down it and what they do going up.
    case surfaceStream = "surface-stream"
    /// Noodle Hub saying whom a browser is kept for, or nobody.
    case setOwner = "browser-set-owner"
    /// An app outside Noodle asking the person to lend it one of their browsers.
    case borrow = "browser-borrow"
    /// A person watching a browser live asking for the sign-in fields of the page they see, once, and
    /// filling them with what they typed or picked from their passwords. Bots never do either.
    case signInForm = "sign-in-form", signInFill = "sign-in-fill"
    /// Noodle or Noodle Hub asking which tabs its bots opened and then left unused, each told once.
    case idle = "browser-idle"
    public var timeout: Int { isFileTransfer ? 600 : 60 }
    public var isFileTransfer: Bool { self == .upload || self == .download || self == .screenshot }
    public var isManagement: Bool { [.create, .update, .delete, .surfaceStream, .setOwner, .borrow, .signInForm, .signInFill, .idle].contains(self) }
    public var needsTab: Bool { ![.list, .status, .tabs, .open, .downloads, .download, .history, .bookmarks, .bookmarkAdd, .bookmarkUpdate, .bookmarkRemove, .create, .update, .delete, .setOwner, .borrow,
        .signInForm, .signInFill, .idle].contains(self) }
    /// What bots may call.
    public static var agentCases: [Self] { allCases.filter { !$0.isManagement } }
    /// What apps outside Noodle may call: what bots may, apart from posting into a conversation,
    /// and making, borrowing, changing and deleting browsers.
    public static var externalCases: [Self] { agentCases.filter { $0 != .present } + [.create, .borrow, .update, .delete] }
    /// The name people, apps and bots call it by, in the singular: `download` alone lists the downloads, as
    /// `download` naming one copies it.
    public var command: String {
        switch self {
        case .tabs: "tab"
        case .bookmarks: "bookmark"
        case .downloads: "download"
        default: rawValue
        }
    }
    /// The operation `command` names, given the options it came with.
    public init?(command: String, options: some Sequence<String>) {
        if command == "download" {
            self = options.contains("download") ? .download : .downloads
            return
        }
        guard let operation = Self.allCases.first(where: { $0.command == command }) else { return nil }
        self = operation
    }
    /// `cases`, each command once: listing downloads is `download` naming none.
    public static func commands(_ cases: [Self]) -> [Self] { cases.filter { $0 != .downloads } }
    /// The options each operation takes besides the browser and tab, by their command-line names.
    public var options: [String] {
        switch self {
        case .webMCPList: ["frame"]
        case .webMCPCall: ["tool", "args", "args-file", "frame"]
        case .history, .bookmarks: ["query", "limit", "offset"]
        case .bookmarkAdd: ["url", "title"]
        case .bookmarkUpdate: ["bookmark", "url", "title"]
        case .bookmarkRemove: ["bookmark"]
        case .open, .navigate: ["url"]
        case .inspect: ["frame"]
        case .eval: ["text", "file", "frame"]
        case .click: ["target", "x", "y", "frame", "count"]
        case .move, .scroll: ["target", "x", "y", "frame"]
        case .fill: ["target", "text", "frame"]
        case .key: ["text"]
        case .screenshot: ["output"]
        case .upload: ["source", "target", "frame"]
        case .download: ["download", "output"]
        case .dialog: ["accept", "text"]
        case .present: ["conversation", "message"]
        case .create, .update: ["name", "description"]
        default: []
        }
    }
}

/// What a client sets on a browser it makes or edits. Nil fields stay as they are.
public struct BrowserDraft: Codable, Equatable, Sendable {
    public var name: String
    public var description: String?
    public var symbol: String?
    public var colour: Int?
    public init(name: String, description: String? = nil, symbol: String? = nil, colour: Int? = nil) {
        self.name = name; self.description = description; self.symbol = symbol; self.colour = colour
    }
}

public struct BrowserPointerState: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var visible: Bool
    public var pressed: Bool
    public init(x: Double, y: Double, visible: Bool, pressed: Bool) {
        self.x = x; self.y = y; self.visible = visible; self.pressed = pressed
    }
}

public struct BrowserHistoryEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var url: String
    public var title: String
    /// ISO 8601 UTC timestamp.
    public var visitedAt: String
    public init(id: UUID, url: String, title: String, visitedAt: String) {
        self.id = id; self.url = url; self.title = title; self.visitedAt = visitedAt
    }
}
public struct BrowserBookmark: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var url: String
    public var title: String
    public var createdAt: String
    public var updatedAt: String
    public init(id: UUID, url: String, title: String, createdAt: String, updatedAt: String) {
        self.id = id; self.url = url; self.title = title; self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

/// How much each browser holds. Noodle Browser enforces these and the Browser tool tells bots
/// about them, so both read them here.
public enum BrowserLimits {
    /// How many tabs a browser keeps open.
    public static let tabs = 100
    /// How many pages run at once in each browser. Every running page costs memory and processor
    /// time, so the least recently used ones stop, keeping their tab, and load again when used.
    public static let runningPages = 8
}

/// The person on Noodle Hub a browser is kept for.
public struct BrowserOwner: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public init(id: UUID, name: String) { self.id = id; self.name = name }
}

public struct RemoteBrowser: Codable, Identifiable, Hashable, Sendable {
    public static let maximumDescriptionLength = 500
    public var id: UUID
    public var name: String
    /// What the user keeps this browser for; tells an agent which assigned browser fits a task.
    public var description: String?
    public var symbol: String
    public var colour: Int
    public var icon: Data?
    public var muted: Bool
    public var paused: Bool
    public var tabCount: Int
    /// Whom Noodle Hub keeps it for, as the Hub last said.
    public var owner: BrowserOwner?
    /// Whether it is Noodle Hub's, for one of its people or for nobody any more, rather than this Mac's own.
    public var hub: Bool?
    public init(id: UUID, name: String, description: String? = nil, symbol: String = "globe", colour: Int = 0, icon: Data? = nil, muted: Bool = true, paused: Bool = false, tabCount: Int = 0,
                owner: BrowserOwner? = nil) {
        self.id = id; self.name = name; self.description = description; self.symbol = symbol; self.colour = colour
        self.icon = icon
        self.muted = muted; self.paused = paused; self.tabCount = tabCount; self.owner = owner
    }
}
public struct BrowserTabInfo: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var url: String
    public var loading: Bool
    public var error: String?
    /// When a person, a bot or someone watching live last used the tab. Tabs unused for
    /// long enough are closed.
    public var lastUsed: Date?
    /// The bot that opened the tab; nil for a person, or an app outside Noodle. Only that bot is told the tab went unused.
    public var openedBy: UUID?
    public init(id: UUID = UUID(), title: String = "New Tab", url: String = "about:blank", loading: Bool = false, error: String? = nil,
                lastUsed: Date? = nil, openedBy: UUID? = nil) {
        self.id = id; self.title = title; self.url = url; self.loading = loading; self.error = error; self.lastUsed = lastUsed
        self.openedBy = openedBy
    }
}
public struct BrowserDownloadInfo: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var filename: String
    public var state: String
    public var byteCount: Int64
    public var error: String?
    public init(id: UUID = UUID(), filename: String, state: String = "downloading", byteCount: Int64 = 0, error: String? = nil) {
        self.id = id; self.filename = filename; self.state = state; self.byteCount = byteCount; self.error = error
    }
}
public struct BrowserDialog: Codable, Equatable, Sendable {
    public var kind: String
    public var message: String
    public var defaultText: String?
    public var origin: String
    public init(kind: String, message: String, defaultText: String? = nil, origin: String) {
        self.kind = kind; self.message = message; self.defaultText = defaultText; self.origin = origin
    }
}
public struct BrowserRequest: Codable, Sendable {
    public var version = 1
    public var id = UUID()
    public var operation: BrowserOperation
    public var browserID: UUID?
    public var tabID: UUID?
    public var url: String?
    public var target: String?
    public var frame: String?
    public var text: String?
    public var x: Double?
    public var y: Double?
    public var clickCount: Int?
    public var fileID: UUID?
    public var transferID: UUID?
    public var filename: String?
    public var accept: Bool?
    public var bookmarkID: UUID?
    public var title: String?
    public var query: String?
    public var limit: Int?
    public var offset: Int?
    public var toolID: String?
    /// JSON object encoded as UTF-8 text; never interpreted as JavaScript source.
    public var arguments: String?
    public var profile: BrowserDraft?
    /// For setOwner; nil clears it.
    public var owner: BrowserOwner?
    /// For signInFill alone: what the person typed or picked. Its description leaves the values out.
    public var signIn: BrowserSignInValues?
    /// The bot asking, as Noodle's broker knows it; nil for a person or an app outside Noodle.
    public var agentID: UUID?
    public init(_ operation: BrowserOperation, browserID: UUID? = nil, tabID: UUID? = nil) {
        self.operation = operation; self.browserID = browserID; self.tabID = tabID
    }
    /// A request as the companion reads it. One from a newer app it cannot read says which app
    /// to update, rather than that the data could not be read.
    public static func read(_ data: Data) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: data) }
        catch { throw BrowserError("This needs a newer \(BrowserBuildIdentity.current.appName). Update it.") }
    }
    public func validate() throws {
        try validateWebMCP()
        guard version == 1 else { throw BrowserError("Update Noodle and Noodle Browser to compatible versions.") }
        guard [.list, .create, .borrow, .idle].contains(operation) || browserID != nil else { throw BrowserError("Specify --browser UUID.") }
        if [.create, .update].contains(operation) {
            let name = profile?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, name.count <= 120 else { throw BrowserError("Enter a browser name of 1–120 characters.") }
            guard (profile?.description?.count ?? 0) <= RemoteBrowser.maximumDescriptionLength else {
                throw BrowserError("Enter a browser description of at most \(RemoteBrowser.maximumDescriptionLength) characters.")
            }
        } else if profile != nil {
            throw BrowserError("Browser details require a create or update operation.")
        }
        guard !operation.needsTab || tabID != nil else { throw BrowserError("Specify --tab UUID from tab or open.") }
        for value in [target, frame, filename] { if let value, value.utf8.count > 4096 || value.utf8.contains(0) { throw BrowserError("Invalid browser argument.") } }
        if let text, text.utf8.count > 1_048_576 { throw BrowserError("Browser script or text exceeds 1 MiB.") }
        for value in [x, y] { if let value, !value.isFinite || abs(value) > 100_000 { throw BrowserError("Invalid coordinate.") } }
        if operation == .navigate || (operation == .open && url != nil) { _ = try Self.navigationURL(url ?? "") }
        if [.fill, .upload].contains(operation), target?.isEmpty != false { throw BrowserError("Specify --target CSS_SELECTOR.") }
        if operation == .click, target?.isEmpty != false, x == nil || y == nil { throw BrowserError("Specify --target or --x and --y.") }
        if [.move, .click].contains(operation) {
            if target != nil && (x != nil || y != nil) { throw BrowserError("Use --target or --x and --y, not both.") }
            if (x == nil) != (y == nil) { throw BrowserError("Specify both --x and --y.") }
            if let target, target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw BrowserError("Specify a nonempty --target.") }
            if operation == .move && target == nil && x == nil { throw BrowserError("Specify --target or --x and --y.") }
            if frame != nil && target == nil { throw BrowserError("--frame requires --target; coordinates use the main viewport.") }
        }
        if let clickCount, operation != .click || !(1...2).contains(clickCount) { throw BrowserError("Use --count 1 or 2 with click.") }
        if [.eval, .fill, .key].contains(operation), text == nil { throw BrowserError("Specify --text or --file.") }
        if operation == .signInFill {
            guard let signIn else { throw BrowserError("Enter something to sign in with.") }
            try signIn.validate()
        } else if signIn != nil {
            throw BrowserError("Sign-in values go with sign-in-fill alone.")
        }
        if operation == .download, fileID == nil { throw BrowserError("Specify --download UUID from download.") }
        if operation == .dialog, accept == nil { throw BrowserError("Specify --accept true or false.") }
        if let query, query.utf8.count > 1000 || query.utf8.contains(0) { throw BrowserError("Search must be at most 1,000 UTF-8 bytes without null characters.") }
        if let limit, !(1...200).contains(limit) { throw BrowserError("Use --limit 1–200.") }
        if let offset, !(0...Int(Int32.max)).contains(offset) { throw BrowserError("Use a nonnegative --offset up to 2147483647.") }
        if let title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.utf8.count > 2048 || title.utf8.contains(0) { throw BrowserError("Bookmark title must be 1–2,048 UTF-8 bytes without null characters.") }
        if operation == .bookmarkAdd || (operation == .bookmarkUpdate && url != nil) { _ = try Self.navigationURL(url ?? "") }
        if [.bookmarkUpdate, .bookmarkRemove].contains(operation), bookmarkID == nil { throw BrowserError("Specify --bookmark UUID from bookmark.") }
        if operation == .bookmarkUpdate, url == nil && title == nil { throw BrowserError("Specify --title and/or --url to update.") }
    }
    public static func navigationURL(_ input: String) throws -> URL {
        guard input.utf8.count <= 16_384, let url = URL(string: input),
              (url.scheme == "http" || url.scheme == "https"), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, !input.utf8.contains(0) else { throw BrowserError("Use an HTTP or HTTPS URL without embedded credentials.") }
        return url
    }
}
public struct BrowserResponse: Codable, Sendable {
    public var version = 1
    public var browsers: [RemoteBrowser]?
    /// What this Noodle Browser can do beyond its first version, on `list`.
    public var features: [String]?
    public var browser: RemoteBrowser?
    public var tabs: [BrowserTabInfo]?
    public var tabID: UUID?
    public var downloads: [BrowserDownloadInfo]?
    public var reference: BrowserReference?
    public var attachmentID: UUID?
    public var dialog: BrowserDialog?
    public var pointer: BrowserPointerState?
    /// For signInForm.
    public var signInForm: BrowserSignInForm?
    /// For signInFill: whether the form was submitted.
    public var submitted: Bool?
    public var text: String?
    public var byteCount: Int64?
    public var filename: String?
    public var history: [BrowserHistoryEntry]?
    public var bookmarks: [BrowserBookmark]?
    public var bookmark: BrowserBookmark?
    public var totalCount: Int?
    public var offset: Int?
    public var limit: Int?
    /// For idle: tabs the caller's bots opened and then left unused, one notice per bot.
    public var idle: [BrowserIdleNotice]?
    public var error: String?
    public init(error: String? = nil) { self.error = error }
    public func checked() throws -> Self {
        if let error { throw BrowserError(error) }
        guard version == 1 else { throw BrowserError("Incompatible Browser protocol.") }
        return self
    }
}

/// Tabs a bot opened and then left unused, with the note it is given.
public struct BrowserIdleNotice: Codable, Equatable, Sendable {
    public var agentID: UUID
    public var tabIDs: [UUID]
    public var note: String
    public init(agentID: UUID, tabIDs: [UUID], note: String) {
        self.agentID = agentID; self.tabIDs = tabIDs; self.note = note
    }
}
