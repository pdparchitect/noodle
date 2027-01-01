// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

/// A bot as the Home Screen widgets show it. The widget extension sees this and nothing else.
struct WidgetBot: Identifiable, Codable, Hashable, Sendable {
    /// Its Hub's key, as spaces name the Hub, so a widget keeps its bot when the Hub is left and joined again.
    var hub: String
    var conversationID: UUID
    var name: String
    var hubName: String
    /// The avatar as the app draws it, as PNG.
    var image: Data?
    /// Whether it takes voice calls, as the chat's Call button shows, so its widget offers a call.
    var callable = false

    /// What iOS keeps for a widget showing this bot.
    var id: String { Self.id(hub: hub, conversationID: conversationID) }

    static func id(hub: String, conversationID: UUID) -> String { "\(hub)/\(conversationID.uuidString)" }

    private enum CodingKeys: String, CodingKey {
        case hub, conversationID, name, hubName, image, callable
    }
}

extension WidgetBot {
    /// Bots an earlier version left have no `callable` and offer no call until the app runs again.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(hub: try container.decode(String.self, forKey: .hub),
                  conversationID: try container.decode(UUID.self, forKey: .conversationID),
                  name: try container.decode(String.self, forKey: .name),
                  hubName: try container.decode(String.self, forKey: .hubName),
                  image: try container.decodeIfPresent(Data.self, forKey: .image),
                  callable: try container.decodeIfPresent(Bool.self, forKey: .callable) ?? false)
    }

    /// Whether its Bot widget shows the call button: only while it takes calls, and the widget's Show Call Button,
    /// on until the person turns it off, is on.
    func showsCallButton(setting: Bool = true) -> Bool { callable && setting }
}

/// A space a widget can show: a Hub's own or one the person made, with its bots in the list's order.
struct WidgetSpace: Identifiable, Codable, Hashable, Sendable {
    /// All, which holds every bot. No Hub's key or space's ID is ever this.
    static let allID = "all"

    /// A Hub's key, or the ID of a space the person made, as the app's space menu names them.
    var id: String
    var name: String
    /// `WidgetBot.id`s.
    var bots: [String]
}

/// What the app leaves for its widgets: every bot in All's order, and the spaces.
struct WidgetShelf: Codable, Equatable, Sendable {
    var bots: [WidgetBot] = []
    var spaces: [WidgetSpace] = []
    /// Hub space key to pairing folder name. A space key can contain slashes.
    var folders: [String: String]?
    var pins: [String: [String]]?
    var games: [WidgetNoodlet]?

    func bot(_ id: String) -> WidgetBot? { bots.first { $0.id == id } }

    /// A space's bots in its order, every bot for All, and nil for a space no longer there.
    func bots(in space: String) -> [WidgetBot]? {
        if space == WidgetSpace.allID { return bots }
        guard let space = spaces.first(where: { $0.id == space }) else { return nil }
        let byID = Dictionary(bots.map { ($0.id, $0) }) { first, _ in first }
        return space.bots.compactMap { byID[$0] }
    }

    /// Bots of several Hubs are told apart by their Hub's name.
    var namesHubs: Bool { Set(bots.map(\.hub)).count > 1 }
}

/// A widget's link to a bot's conversation: noodle://conversation/ID, as on the Mac, with its Hub's key.
/// Its call button's is noodle://call/ID, which opens the conversation and calls the bot.
struct WidgetLink: Equatable, Sendable {
    private static let host = "conversation"
    private static let callHost = "call"
    /// What a Hub's key, which is base64, keeps unescaped in the link.
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    let hub: String
    let conversationID: UUID
    /// Whether it calls the bot as well.
    let call: Bool
    var request: UUID?

    init(hub: String, conversationID: UUID, call: Bool = false) {
        self.hub = hub
        self.conversationID = conversationID
        self.call = call
    }

    init(_ bot: WidgetBot, call: Bool = false) { self.init(hub: bot.hub, conversationID: bot.conversationID, call: call) }

    /// Call Agent's link: a call to a bot that takes calls, otherwise its chat.
    init(calling bot: WidgetBot) { self.init(bot, call: bot.callable) }

    /// Nil for any other link, such as a Hub's invitation.
    init?(url: URL) {
        guard let host = url.host, host == Self.host || host == Self.callHost, url.pathComponents.count == 2,
              let conversationID = UUID(uuidString: url.pathComponents[1]),
              let hub = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "hub" })?.value,
              !hub.isEmpty else { return nil }
        self.init(hub: hub, conversationID: conversationID, call: host == Self.callHost)
        if !call, let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "request" })?.value {
            request = UUID(uuidString: value)
        }
    }

    var url: URL {
        let hub = hub.addingPercentEncoding(withAllowedCharacters: Self.plain) ?? hub
        return URL(string: "noodle://\(call ? Self.callHost : Self.host)/\(conversationID.uuidString.lowercased())?hub=\(hub)" + (request.map { "&request=\($0.uuidString)" } ?? ""))!
    }
}

/// Where the app leaves its widgets' bots, in the group it shares with its extensions.
struct BotWidgetShelf: Sendable {
    let fileURL: URL

    init(rootURL: URL) { fileURL = rootURL.appendingPathComponent("bots.json") }

    static func configured(bundle: Bundle = .main) -> BotWidgetShelf? {
        guard let identifier = bundle.object(forInfoDictionaryKey: "NoodleAppGroup") as? String,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else { return nil }
        return BotWidgetShelf(rootURL: container.appendingPathComponent("Library/Application Support/Widgets", isDirectory: true))
    }

    func load() -> WidgetShelf {
        (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(WidgetShelf.self, from: $0) } ?? WidgetShelf()
    }

    /// Returns whether anything changed, so widgets reload only then.
    @discardableResult
    func save(_ shelf: WidgetShelf) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(shelf)
        guard (try? Data(contentsOf: fileURL)) != data else { return false }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        return true
    }
}

/// One complete answer. A failed fetch cannot advance this Hub's clock or remove its bots.
struct WidgetSnapshot: Codable, Sendable, Equatable {
    let heardAt: Date
    let rows: [LinkWidgetBot]
}

struct WidgetActivity: Sendable {
    var bot: WidgetBot
    var row: LinkWidgetBot?
    var heardAt: Date?

    /// A presentation copy keeps the shelf and its request-first ordering intact.
    func displayed(showWaitingForYou: Bool = false, showStatus: Bool = true) -> Self {
        var copy = self
        if !showWaitingForYou { copy.row?.waiting = nil }
        if !showStatus {
            copy.row?.working = false
            copy.row?.unread = false
        }
        return copy
    }

    var detail: String {
        guard let row else { return bot.hubName }
        if let request = row.waiting {
            if let title = request.title, !title.isEmpty { return "Waiting for you · \(title)" }
            return "Waiting for you"
        }
        return row.status ?? (row.working ? "Working" : row.unread ? "Unread" : bot.hubName)
    }

    var summary: String {
        var words = [bot.name]
        if row?.waiting != nil { words.append("Waiting for you") }
        if row?.working == true { words.append("Working") }
        if row?.unread == true { words.append("Unread") }
        return words.joined(separator: ", ")
    }

    var link: WidgetLink {
        var link = WidgetLink(bot)
        link.request = row?.waiting?.id
        return link
    }
}

extension WidgetShelf {
    /// A successful Hub response is authoritative, including deletions. Only All and the Hub's own space
    /// can include newly arrived bots before the app has published their pictures and custom spaces.
    func activity(in space: String, snapshots: [String: WidgetSnapshot], now: Date, latest: Bool,
                  privateDetails: Bool = true) -> [WidgetActivity]? {
        guard let bots = bots(in: space) else { return nil }
        var known = Dictionary(bots.map { ($0.id, $0) }) { first, _ in first }
        var result = bots.filter { snapshots[$0.hub] == nil }.map { WidgetActivity(bot: $0) }
        for hub in spaces where hub.id == space || space == WidgetSpace.allID || bots.contains(where: { $0.hub == hub.id }) {
            guard let snapshot = snapshots[hub.id] else { continue }
            for value in snapshot.rows {
                let row = value.shown(heardAt: snapshot.heardAt, now: now, privateDetails: privateDetails)
                let id = WidgetBot.id(hub: hub.id, conversationID: row.conversationID)
                guard known[id] != nil || space == WidgetSpace.allID || space == hub.id else { continue }
                var bot = known.removeValue(forKey: id) ?? WidgetBot(hub: hub.id, conversationID: row.conversationID,
                                                                     name: row.name, hubName: hub.name)
                bot.name = row.name
                result.append(WidgetActivity(bot: bot, row: row, heardAt: snapshot.heardAt))
            }
        }
        let positions = Dictionary(bots.enumerated().map { ($1.id, $0) }) { a, _ in a }
        result.sort { positions[$0.bot.id, default: .max] < positions[$1.bot.id, default: .max] }
        if latest {
            result.sort { a, b in
                guard let left = a.row else { return false }
                guard let right = b.row else { return true }
                return LinkWidgetBot.latestFirst(left, right)
            }
        }
        return result
    }
}

extension BotWidgetShelf {
    /// The existing App Group is shared, not a sandbox between extensions. Never open the app's Hubs
    /// folder or fall back to its credentials here. The Hub authorizes this key for widgetBots alone.
    var keys: URL { fileURL.deletingLastPathComponent().appendingPathComponent("WidgetKeys", isDirectory: true) }

    func folder(_ name: String) -> URL? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return keys.appendingPathComponent(name, isDirectory: true)
    }

    func prune(keeping names: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: keys.path)) ?? [] where !names.contains(name) {
            if let url = folder(name) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Each process writes its own file atomically. A slow widget response cannot overwrite a newer app update.
    func snapshot(_ folder: URL) -> WidgetSnapshot? {
        ["app.json", "remote.json"].compactMap { file -> WidgetSnapshot? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { return nil }
            return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        }.max { $0.heardAt < $1.heardAt }
    }

    func publish(_ rows: [LinkWidgetBot], in folder: URL, now: Date) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(WidgetSnapshot(heardAt: now, rows: rows))
            .write(to: folder.appendingPathComponent("app.json"), options: .atomic)
    }

    func snapshots(for shelf: WidgetShelf, space: String, refresh: Bool,
                   read: @Sendable @escaping (URL) async throws -> [LinkWidgetBot] = { try await HubPairing.widgetBots(in: $0) })
                   async -> [String: WidgetSnapshot] {
        let members = Set((shelf.bots(in: space) ?? []).map(\.hub))
        return await withTaskGroup(of: (String, WidgetSnapshot?).self) { group in
            for (hub, name) in shelf.folders ?? [:] where space == WidgetSpace.allID || hub == space || members.contains(hub) {
                guard let folder = folder(name) else { continue }
                group.addTask {
                    if refresh, let rows = try? await read(folder), !Task.isCancelled {
                        let value = WidgetSnapshot(heardAt: Date(), rows: rows)
                        try? JSONEncoder().encode(value).write(to: folder.appendingPathComponent("remote.json"), options: .atomic)
                    }
                    return (hub, snapshot(folder))
                }
            }
            var result: [String: WidgetSnapshot] = [:]
            for await (hub, value) in group { result[hub] = value }
            return result
        }
    }
}

/// Keep the same selection and ordering rules in both widget providers. The caller supplies the
/// space's entries in their usual or latest order. Explicit selections and pins keep their order.
enum WidgetChoice: String, Sendable, CaseIterable {
    case space, pinned, latest, picked

    func items<T>(_ entries: [T], id: KeyPath<T, String>, pins: [String], picks: [String],
                  pickSource: [T]? = nil, isPrivate: (T) -> Bool = { _ in false }) -> [T] {
        var seen = Set<String>()
        func ordered(_ ids: [String], from source: [T]) -> [T] {
            let keyed = Dictionary(source.map { ($0[keyPath: id], $0) }) { first, _ in first }
            return ids.compactMap { seen.insert($0).inserted ? keyed[$0] : nil }
        }
        let first = picks.isEmpty ? [] : ordered(picks, from: pickSource ?? entries)
        guard self != .picked else { return first }
        let available = entries.filter { !isPrivate($0) }
        if self == .pinned { return first + ordered(pins, from: available) }
        return first + available.filter { seen.insert($0[keyPath: id]).inserted }
    }
}

extension WidgetShelf {
    func noodlets(in space: String, category: String, order: WidgetChoice, picks: [String]) -> [WidgetNoodlet] {
        let source = games ?? []
        let candidates = source.filter {
            $0.spaces.contains(space) && (category == "All" || $0.category?.capitalized == category)
        }
        return order.items(candidates, id: \.id, pins: pins?[space] ?? [], picks: picks,
                           pickSource: source, isPrivate: { $0.isPrivate })
    }

    func selectedNoodlet(_ id: String?) -> WidgetNoodlet? {
        guard let id else { return nil }
        return games?.first { $0.id == id }
    }

    func selectedBots(in space: String, snapshots: [String: WidgetSnapshot], now: Date,
                      order: WidgetChoice, picks: [String]) -> [WidgetActivity]? {
        let rows = activity(in: space, snapshots: snapshots, now: now, latest: order == .latest)
        guard !picks.isEmpty || rows != nil else { return nil }
        let all = picks.isEmpty ? nil : activity(in: WidgetSpace.allID, snapshots: snapshots, now: now, latest: false)
        return order.items(rows ?? [], id: \.bot.id, pins: pins?[space] ?? [], picks: picks, pickSource: all)
    }
}

struct WidgetNoodlet: Identifiable, Codable, Equatable, Sendable {
    var hub: String
    var uuid: UUID
    var title: String
    var detail: String?
    var category: String?
    var isPrivate: Bool
    var spaces: [String]
    var artwork: String
    var tint: [Double]?

    var id: String { WidgetBot.id(hub: hub, conversationID: uuid) }
    var url: URL {
        var parts = URLComponents()
        parts.scheme = "noodle"
        parts.host = "noodlet"
        parts.path = "/\(uuid.uuidString)"
        parts.queryItems = [URLQueryItem(name: "hub", value: hub)]
        return parts.url!
    }

    static func target(_ url: URL) -> (hub: String, id: UUID)? {
        guard url.scheme == "noodle", url.host == "noodlet", url.pathComponents.count == 2,
              let id = UUID(uuidString: url.lastPathComponent),
              let hub = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "hub" })?.value
        else { return nil }
        return (hub, id)
    }
}

extension BotWidgetShelf {
    var art: URL { fileURL.deletingLastPathComponent().appendingPathComponent("Artwork", isDirectory: true) }
}
