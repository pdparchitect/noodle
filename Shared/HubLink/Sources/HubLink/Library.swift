// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import SurfaceWire

/// A noodlet, computer or browser the person can find in the Library, wherever it is kept.
public struct LibraryListing: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case noodlet, computer, browser }

    public var id: UUID
    public var kind: Kind
    public var title: String
    public var detail: String?
    /// A noodlet's category, as its manifest names it.
    public var category: String?
    /// A noodlet played as a game: in that category, or with keys of its own.
    public var isGame: Bool
    /// Controller support from the listing or its saved manifest.
    public var hasControls: Bool?
    public var playCategory: String? {
        guard kind == .noodlet else { return nil }
        return Gamepad.playCategory(category: category, hasControls: hasControls == true)
    }
    public var gameWithoutController: Bool {
        kind == .noodlet && category == "games" && playCategory == nil
    }
    /// A noodlet names its maker. Never guess between multiple bots or use an assigned device's bots.
    public var controllerSupportAuthor: UUID? {
        gameWithoutController && bots.count == 1 ? bots.first : nil
    }

    public func addingControllerSupportRequest(to draft: String) -> String {
        let request = "Please add game controller support to “\(title)” so I can use it in Play."
        if draft == request || draft.hasSuffix("\n" + request) { return draft }
        return draft.isEmpty ? request : draft + "\n" + request
    }

    /// A noodlet marked private, which can't be published.
    public var isPrivate: Bool
    /// The key of the Hub that keeps it; nil for this device's own.
    public var hub: String?
    /// The bots that made it or that it is assigned to, as this device knows them.
    public var bots: Set<UUID>
    /// When the person last opened a noodlet; nil for one never opened.
    public var openedAt: Date?
    /// How the spaces it is pinned in name it.
    public var pin: CustomSpace.Member { CustomSpace.Member(hub: hub, id: id) }

    public init(id: UUID, kind: Kind, title: String, detail: String? = nil, category: String? = nil, isGame: Bool = false, hasControls: Bool? = nil, isPrivate: Bool = false, hub: String? = nil,
                bots: Set<UUID> = [], openedAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.category = category
        self.isGame = isGame
        self.hasControls = hasControls
        self.isPrivate = isPrivate
        self.hub = hub
        self.bots = bots
        self.openedAt = openedAt
    }
}

/// A row of the Library.
public enum LibrarySection: Hashable, Sendable {
    case recent, category(String), computers, browsers
    /// The noodlets marked private, which are in their own categories as well.
    case privates

    /// Noodlets that name no category, or none known here.
    public static let other = "other"

    public var title: String {
        switch self {
        case .recent: "Recent"
        case .category(let name): PlayCategories.title(for: name)
        case .computers: "Computers"
        case .browsers: "Browsers"
        case .privates: "Private"
        }
    }

    public static let recentLimit = 12

    /// The rows that hold something, in order, each with its items: `categories` first to last, then any other
    /// noodlets, the private ones, computers and browsers.
    public static func shelves(_ items: [LibraryListing], categories: [String]) -> [(section: LibrarySection, items: [LibraryListing])] {
        func titled(_ items: [LibraryListing]) -> [LibraryListing] {
            items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        let noodlets = items.filter { $0.kind == .noodlet }
        let opened = noodlets.filter { $0.openedAt != nil }.sorted { $0.openedAt! > $1.openedAt! }
        let grouped = Dictionary(grouping: noodlets) { item in item.category.flatMap { categories.contains($0) ? $0 : nil } ?? other }
        let shelves = [(LibrarySection.recent, Array(opened.prefix(recentLimit)))]
            + (categories + [other]).map { (.category($0), titled(grouped[$0] ?? [])) }
            + [(.privates, titled(noodlets.filter(\.isPrivate))), (.computers, titled(items.filter { $0.kind == .computer })), (.browsers, titled(items.filter { $0.kind == .browser }))]
        return shelves.filter { !$0.1.isEmpty }.map { (section: $0.0, items: $0.1) }
    }

    /// What is in a row, in a line: the names, those opened last first.
    public static func names(of items: [LibraryListing], limit: Int = 6) -> String {
        items.enumerated().sorted { one, other in
            let (first, second) = (one.element.openedAt ?? .distantPast, other.element.openedAt ?? .distantPast)
            return first == second ? one.offset < other.offset : first > second
        }.prefix(limit).map(\.element.title).joined(separator: ", ")
    }

    /// How many the row holds, as "59 noodlets".
    public func counted(_ count: Int) -> String {
        let noun = switch self {
        case .recent, .category, .privates: "noodlet"
        case .computers: "computer"
        case .browsers: "browser"
        }
        return "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    /// What a search finds by name, each kind that has any under its title; `noodlets` is what the app calls those.
    public static func found(_ search: ConversationSearch, in items: [LibraryListing], noodlets: String = "Noodlets") -> [(title: String, items: [LibraryListing])] {
        let named = items.filter { search.matches($0.title) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let kinds: [(String, LibraryListing.Kind)] = [(noodlets, .noodlet), ("Computers", .computer), ("Browsers", .browser)]
        return kinds.map { title, kind in (title: title, items: named.filter { $0.kind == kind }) }.filter { !$0.items.isEmpty }
    }
}

extension Spaces {
    /// What the shown space holds of the Library: in All everything, in a Hub's space what that Hub keeps, on this device
    /// what no Hub does, and in a space the person made what belongs to the `bots` in it.
    public func library(_ items: [LibraryListing], bots: Set<UUID>) -> [LibraryListing] {
        switch shown {
        case .all: items
        case .here: items.filter { $0.hub == nil }
        case .hub(let key): items.filter { $0.hub == key }
        case .custom: items.filter { !$0.bots.isDisjoint(with: bots) }
        }
    }
}
