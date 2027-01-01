// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import WidgetKit

/// All, a Hub's own space, or one the person made, as the app's space menu lists them.
struct SpaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Space"
    static let defaultQuery = SpaceQuery()
    static let all = SpaceEntity(id: WidgetSpace.allID, name: "All")

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

/// All comes first and is chosen until the person picks a space.
struct SpaceQuery: EntityQuery {
    func entities(for identifiers: [SpaceEntity.ID]) async throws -> [SpaceEntity] {
        let spaces = try await suggestedEntities()
        return identifiers.compactMap { id in spaces.first { $0.id == id } }
    }

    func suggestedEntities() async throws -> [SpaceEntity] {
        [.all] + Shelf.load().spaces.map { SpaceEntity(id: $0.id, name: $0.name) }
    }

    func defaultResult() async -> SpaceEntity? { .all }
}

struct BotWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Bot"
    static let description = IntentDescription("Choose the bot to open.")

    @Parameter(title: "Bot")
    var bot: BotEntity?

    /// Only bots that take calls have the button. A summary's condition can test only whether a bot is chosen, not
    /// what the bot can do, so the switch shows for every chosen bot.
    @Parameter(title: "Show Call Button", default: true)
    var showCallButton: Bool

    @Parameter(title: "Show Waiting for You", default: false)
    var showWaitingForYou: Bool

    static var parameterSummary: some ParameterSummary {
        When(\.$bot, .hasAnyValue) {
            Summary {
                \.$bot
                \.$showCallButton
                \.$showWaitingForYou
            }
        } otherwise: {
            Summary {
                \.$bot
            }
        }
    }

    init() {}
}

extension WidgetChoice: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Order"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .space: "Space Order", .latest: "Latest First", .pinned: "Pinned", .picked: "Picked",
    ]
}

/// Keep the original raw value and display name for existing widget configurations.
struct WidgetOrders: DynamicOptionsProvider {
    func results() async throws -> [WidgetChoice] { [.space, .latest, .pinned] }
}

struct BotsWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Bots"
    static let description = IntentDescription("Picked bots come first. Space and Order fill the remaining places.")

    @Parameter(title: "Space")
    var space: SpaceEntity?

    @Parameter(title: "Order", default: .space, optionsProvider: WidgetOrders())
    var order: WidgetChoice

    @Parameter(title: "Picked Bots")
    var picks: [BotEntity]?

    @Parameter(title: "Show Status", default: true)
    var showStatus: Bool

    @Parameter(title: "Show Waiting for You", default: false)
    var showWaitingForYou: Bool

    init() {}
}

struct NoodletWidgetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Noodlet"
    static let defaultQuery = NoodletWidgetQuery()
    let id: String
    let name: String
    let hub: String?
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: hub.map { "\($0)" })
    }
}

struct NoodletWidgetQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [NoodletWidgetEntity] {
        let shelf = Shelf.load()
        return (shelf.games ?? []).map { item in
            NoodletWidgetEntity(id: item.id, name: item.title, hub: shelf.spaces.first { $0.id == item.hub }?.name)
        }
    }
    func entities(matching string: String) async throws -> [NoodletWidgetEntity] {
        try await suggestedEntities().filter { $0.name.localizedStandardContains(string) }
    }
    func entities(for identifiers: [String]) async throws -> [NoodletWidgetEntity] {
        let items = try await suggestedEntities()
        return identifiers.compactMap { id in items.first { $0.id == id } }
    }
}

enum NoodletLook: String, AppEnum {
    case icons, preview
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Look"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.icons: "Icons", .preview: "Preview"]
}

struct Categories: DynamicOptionsProvider {
    func results() async throws -> [String] {
        ["All"] + Set((Shelf.load().games ?? []).compactMap { $0.category?.capitalized }).sorted()
    }
}

struct NoodletsIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Noodlets"
    static let description = IntentDescription("Picked noodlets come first and can be private. Your filters fill the remaining places.")
    @Parameter(title: "Space") var space: SpaceEntity?
    @Parameter(title: "Show", default: .latest, optionsProvider: WidgetOrders()) var order: WidgetChoice
    @Parameter(title: "Picked Noodlets") var picks: [NoodletWidgetEntity]?
    @Parameter(title: "Category", default: "All", optionsProvider: Categories()) var category: String
    @Parameter(title: "Look", default: .icons) var look: NoodletLook
    @Parameter(title: "Show Name", default: true) var names: Bool
    @Parameter(title: "Show Description", default: true) var details: Bool
    init() {}
}

struct NoodletWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Noodlet"
    static let description = IntentDescription("Choose one noodlet to open.")
    @Parameter(title: "Noodlet") var noodlet: NoodletWidgetEntity?
    @Parameter(title: "Show Name", default: true) var showName: Bool
    init() {}
}
