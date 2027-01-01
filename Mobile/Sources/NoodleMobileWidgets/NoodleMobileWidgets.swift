// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import HubLink
import UIKit
import WidgetKit

@main
struct NoodleMobileWidgets: WidgetBundle {
    var body: some Widget {
        BotWidget()
        BotsWidget()
        NoodletsWidget()
        AgentControl()
    }
}

/// For the widget gallery before the app has any bots.
private enum Samples {
    static let bots = ["Scout", "Quill", "Atlas", "Nova", "Cleo", "Max", "Juno", "Otto"].map {
        WidgetBot(hub: "sample", conversationID: UUID(), name: $0, hubName: "Noodle Hub")
    }
}

// MARK: - One bot

struct BotEntry: TimelineEntry {
    let date: Date
    /// Nil when none is chosen, or the one chosen is gone.
    let bot: WidgetBot?
    let hasBots: Bool
    /// The widget's Show Call Button.
    var showsCallButton = true
    var row: LinkWidgetBot?
}

/// Refresh just the selected Hub and schedule the moment its working ring expires.
struct BotProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> BotEntry { BotEntry(date: Date(), bot: Samples.bots[0], hasBots: true) }

    func snapshot(for configuration: BotWidgetIntent, in context: Context) async -> BotEntry {
        entry(for: configuration, preview: context.isPreview)
    }

    func timeline(for configuration: BotWidgetIntent, in context: Context) async -> Timeline<BotEntry> {
        let shelf = Shelf.load()
        guard let id = configuration.bot?.id, let bot = shelf.bot(id) else {
            return Timeline(entries: [entry(for: configuration, preview: false)], policy: .never)
        }
        let snapshots = await BotWidgetShelf.configured()?.snapshots(for: shelf, space: bot.hub, refresh: true) ?? [:]
        let now = Date()
        var dates = [now]
        if let heard = snapshots[bot.hub]?.heardAt, heard.addingTimeInterval(LinkWidgetBot.workingLifetime) > now {
            dates.append(heard.addingTimeInterval(LinkWidgetBot.workingLifetime))
        }
        let entries = dates.map { date in
            let activity = shelf.activity(in: bot.hub, snapshots: snapshots, now: date, latest: false)?.first { $0.bot.id == id }
            return BotEntry(date: date, bot: activity?.bot, hasBots: true, showsCallButton: configuration.showCallButton, row: activity?.row)
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(LinkWidgetBot.workingLifetime)))
    }

    private func entry(for configuration: BotWidgetIntent, preview: Bool) -> BotEntry {
        let shelf = Shelf.load()
        if shelf.bots.isEmpty, preview { return BotEntry(date: Date(), bot: Samples.bots[0], hasBots: true) }
        return BotEntry(date: Date(), bot: configuration.bot.flatMap { shelf.bot($0.id) }, hasBots: !shelf.bots.isEmpty,
                        showsCallButton: configuration.showCallButton)
    }
}

struct BotWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Bot", intent: BotWidgetIntent.self, provider: BotProvider()) { entry in
            BotWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Bot")
        .description("Open your chat with a bot you choose, or call it.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
        .pushHandler(BotsPushHandler.self)
    }
}

struct BotWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BotEntry

    var body: some View {
        if let bot = entry.bot {
            let activity = WidgetActivity(bot: bot, row: entry.row)
            Group {
                if family == .accessoryCircular {
                    ZStack {
                        AccessoryWidgetBackground()
                        StatusPicture(activity: activity, showStatus: true).aspectRatio(1, contentMode: .fit).padding(4)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(activity.summary)
                } else {
                    // The picture takes what room is left; a call button sits in the corner beside the name.
                    VStack(spacing: 6) {
                        StatusPicture(activity: activity, showStatus: true).aspectRatio(1, contentMode: .fit).padding(4).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true)
                        if bot.showsCallButton(setting: entry.showsCallButton) {
                            HStack(spacing: 6) {
                                BotName(name: bot.name).frame(maxWidth: .infinity, alignment: .leading)
                                CallLink(bot: bot)
                            }
                        } else {
                            BotName(name: bot.name).multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .widgetURL(activity.link.url)
        } else if family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "bubble.left.and.bubble.right").font(.title3)
            }
        } else {
            Hint(text: entry.hasBots ? "Touch and hold to choose a bot." : "Open Noodle to see your bots here.")
        }
    }
}

// MARK: - Bots of a space

struct BotsEntry: TimelineEntry {
    let date: Date
    let spaceName: String
    let bots: [WidgetActivity]?
    let hasBots: Bool
    var showStatus: Bool
    var staleSince: Date?
}

struct BotsProvider: AppIntentTimelineProvider {
    private static var sample: BotsEntry {
        var bots = Samples.bots.map { WidgetActivity(bot: $0) }
        let now = Date()
        for index in bots.indices {
            let bot = bots[index].bot
            let task = LinkTask(id: UUID(), title: "Check the draft", state: .waiting, waitingOn: .you,
                                conversationID: bot.conversationID, updatedAt: now)
            let agent = LinkBot(id: UUID(), conversationID: bot.conversationID, draft: LinkBotDraft(name: bot.name, provider: "sample"),
                                createdAt: now, phase: index == 1 ? .working : nil, status: index == 1 ? "Preparing a summary" : nil,
                                tasks: index == 0 ? [task] : [])
            bots[index].row = LinkWidgetBot(bot: agent, latest: now, unread: index == 2)
        }
        return BotsEntry(date: now, spaceName: SpaceEntity.all.name, bots: bots, hasBots: true, showStatus: true)
    }

    func placeholder(in context: Context) -> BotsEntry { Self.sample }

    func snapshot(for configuration: BotsWidgetIntent, in context: Context) async -> BotsEntry {
        if context.isPreview { return Self.sample }
        return await entries(for: configuration, refresh: false)[0]
    }

    func timeline(for configuration: BotsWidgetIntent, in context: Context) async -> Timeline<BotsEntry> {
        let entries = await entries(for: configuration, refresh: true)
        // The precomputed entries expire working rings even if WidgetKit defers the next network refresh.
        return Timeline(entries: entries, policy: .after(Date().addingTimeInterval(LinkWidgetBot.workingLifetime)))
    }

    private func entries(for configuration: BotsWidgetIntent, refresh: Bool) async -> [BotsEntry] {
        let shelf = Shelf.load()
        let space = configuration.space ?? .all
        let name = shelf.spaces.first { $0.id == space.id }?.name ?? space.name
        let snapshots = await BotWidgetShelf.configured()?.snapshots(for: shelf, space: space.id, refresh: refresh) ?? [:]
        let now = Date()
        let dates = Set(snapshots.values.map { $0.heardAt.addingTimeInterval(LinkWidgetBot.workingLifetime) }.filter { $0 > now })
        return ([now] + dates.sorted()).map { date in
            let bots = shelf.activity(in: space.id, snapshots: snapshots, now: date, latest: configuration.order == .latest).map {
                configuration.order.items($0, id: \.bot.id, pins: shelf.pins?[space.id] ?? [], picks: configuration.picks?.map(\.id) ?? [])
            }
            let last = bots?.compactMap(\.heardAt).min()
            let stale = last.flatMap { date.timeIntervalSince($0) >= LinkWidgetBot.workingLifetime ? $0 : nil }
            return BotsEntry(date: date, spaceName: name, bots: bots, hasBots: !shelf.bots.isEmpty,
                             showStatus: configuration.showStatus, staleSince: stale)
        }
    }
}

/// Only the app registers the current token, using the phone's pairing. A change here can refresh
/// the widget independently, including before the app next comes to the foreground.
struct BotsPushHandler: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        for kind in Set(widgets.map(\.kind)) { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
    }
}

struct BotsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Bots", intent: BotsWidgetIntent.self, provider: BotsProvider()) { entry in
            BotsWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Bots")
        .description("See who’s working, who’s waiting for you and what’s unread.")
        .supportedFamilies([.systemMedium, .systemLarge, .accessoryRectangular])
        .pushHandler(BotsPushHandler.self)
    }
}

struct BotsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BotsEntry

    var body: some View {
        if let bots = entry.bots, !bots.isEmpty {
            if family == .accessoryRectangular {
                let waiting = bots.filter { $0.row?.waiting != nil }
                VStack(alignment: .leading, spacing: 2) {
                    Label("\(waiting.count) waiting", systemImage: "exclamationmark.circle.fill")
                        .font(.headline).widgetAccentable()
                    if let date = entry.staleSince { updated(date) } else {
                        Text(entry.spaceName).font(.caption).foregroundStyle(.secondary).privacySensitive()
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .widgetURL(waiting.first?.link.url)
            } else {
                let large = family == .systemLarge
                VStack(alignment: .leading, spacing: large ? 8 : 2) {
                    if large || (entry.showStatus && entry.staleSince != nil) {
                        HStack {
                            Text(entry.spaceName).font(large ? .headline : .caption2)
                            Spacer()
                            if entry.showStatus, let date = entry.staleSince { updated(date) }
                        }.lineLimit(1)
                    }
                    if large && entry.showStatus {
                        GeometryReader { proxy in
                            let count = max(1, min(6, Int(proxy.size.height / 46)))
                            let height = proxy.size.height / CGFloat(count)
                            VStack(spacing: 0) {
                                ForEach(Array(bots.prefix(count)), id: \.bot.id) { activity in
                                    BotLink(activity: activity, showStatus: true) {
                                        StatusLine(activity: activity, now: entry.date, size: min(height - 10, 42))
                                    }
                                    .frame(height: height)
                                }
                            }
                        }
                    } else {
                        BotGrid(bots: bots, rows: large ? 4 : 2, showStatus: entry.showStatus)
                    }
                }
            }
        } else if !entry.hasBots {
            Hint(text: "Open Noodle to see your bots here.")
        } else if entry.bots == nil {
            Hint(text: "Touch and hold to choose a space.")
        } else {
            Hint(text: "Touch and hold to choose bots in \(entry.spaceName).")
        }
    }

    private func updated(_ date: Date) -> some View {
        Text("Updated \(Text.widgetAge(since: date)) ago").font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
    }
}

private extension Text {
    static func widgetAge(since date: Date) -> Text {
        Text(.currentDate, format: .offset(to: date, allowedFields: [.year, .month, .day, .hour, .minute],
                                           maxFieldCount: 1, sign: .never))
    }
}

private struct StatusLine: View {
    let activity: WidgetActivity
    let now: Date
    let size: CGFloat

    var body: some View {
        HStack(spacing: 12) {
            StatusPicture(activity: activity, showStatus: true).frame(width: size, height: size)
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(activity.bot.name).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    if let date = activity.staleDate(now) ?? activity.row?.waiting?.since ?? activity.row?.statusSetAt {
                        Text.widgetAge(since: date).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let date = activity.staleDate(now) {
                    Text("Last updated \(date, style: .time)").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(activity.detail).font(.caption).foregroundStyle(activity.row?.waiting == nil ? Color.secondary : .purple)
                        .privacySensitive()
                }
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 3)
    }
}

private extension WidgetActivity {
    func staleDate(_ now: Date) -> Date? {
        guard let heardAt, now.timeIntervalSince(heardAt) >= LinkWidgetBot.workingLifetime else { return nil }
        return heardAt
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
}

private struct StatusPicture: View {
    let activity: WidgetActivity
    let showStatus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BotPicture(bot: activity.bot)
            .overlay {
                let working = activity.row?.working == true
                Circle().trim(from: 0, to: 0.28)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(working ? -120 : -200)).opacity(working ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: working)
                    .padding(-2).widgetAccentable()
            }
            .overlay(alignment: .bottomTrailing) {
                if showStatus && activity.row?.waiting != nil {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.purple).background(.background, in: Circle()).widgetAccentable()
                        .offset(x: 3, y: 2)
                }
            }
            .overlay(alignment: .topLeading) {
                if showStatus && activity.row?.unread == true {
                    Circle().fill(.blue).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(.background, lineWidth: 1.5)).widgetAccentable()
                }
            }
    }
}

/// Every cell the same size, however many bots there are, so a widget looks the same as bots come and go.
struct BotGrid: View {
    static let columns = 4
    private static let spacing: CGFloat = 8
    /// A caption line under each picture.
    private static let nameHeight: CGFloat = 18

    let bots: [WidgetActivity]
    let rows: Int
    let showStatus: Bool

    var body: some View {
        GeometryReader { geometry in
            let height = (geometry.size.height - Self.spacing * CGFloat(rows - 1)) / CGFloat(rows)
            let width = (geometry.size.width - Self.spacing * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
            let picture = max(16, min(width - 8, height - Self.nameHeight))
            VStack(spacing: Self.spacing) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: Self.spacing) {
                        ForEach(0..<Self.columns, id: \.self) { column in
                            let index = row * Self.columns + column
                            if index < bots.count {
                                BotLink(activity: bots[index], showStatus: showStatus) {
                                    VStack(spacing: 2) {
                                        StatusPicture(activity: bots[index], showStatus: showStatus).frame(width: picture, height: picture)
                                        Text(bots[index].bot.name).font(.caption).lineLimit(1)
                                    }
                                }
                            } else {
                                Color.clear
                            }
                        }
                    }
                    .frame(height: height)
                }
            }
        }
    }
}

// MARK: - Pieces

/// Accented images lose a wrapping Link's URL in WidgetKit's archived view, so the picture stays outside the
/// link's label and a clear link covers the cell, as in the Mac's widgets. https://developer.apple.com/forums/thread/795408
private struct BotLink<Content: View>: View {
    let activity: WidgetActivity
    let showStatus: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
            .overlay {
                Link(destination: activity.link.url) {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showStatus ? activity.summary : activity.bot.name)
            }
    }
}

/// The small widget's name, on up to two lines rather than cut short.
private struct BotName: View {
    let name: String

    var body: some View {
        Text(name).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
    }
}

/// Calls the bot, opening its chat, while a tap anywhere else opens the chat alone. Like `BotLink`, a clear link
/// covers the button rather than wrapping it, a little larger than the circle so it is easy to hit.
private struct CallLink: View {
    private static let size: CGFloat = 34
    private static let target: CGFloat = 44
    @Environment(\.widgetRenderingMode) private var renderingMode
    let bot: WidgetBot

    var body: some View {
        // Tinted, the system draws every opaque colour the same, so the glyph is told from its circle by opacity.
        let fullColor = renderingMode == .fullColor
        Image(systemName: "phone.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(fullColor ? Color.white : Color.primary)
            .frame(width: Self.size, height: Self.size)
            .background(fullColor ? Color.green : Color.primary.opacity(0.2), in: Circle())
            .widgetAccentable()
            .accessibilityHidden(true)
            .overlay {
                Link(destination: WidgetLink(bot, call: true).url) {
                    Rectangle().fill(.clear).frame(width: Self.target, height: Self.target).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Call \(bot.name)")
            }
    }
}

/// The avatar as the app drew it, or, until it has, a disc with the bot's initial.
private struct BotPicture: View {
    private static let gradients: [[Color]] = [
        [.blue, .cyan], [.purple, .pink], [.orange, .yellow], [.mint, .teal], [.indigo, .blue], [.pink, .orange],
    ]
    let bot: WidgetBot

    var body: some View {
        if let data = bot.image, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().widgetAccentedRenderingMode(.accentedDesaturated).scaledToFit()
        } else {
            let colours = Self.gradients[bot.name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.gradients.count]
            Circle().fill(LinearGradient(colors: colours, startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Text(bot.name.prefix(1).uppercased())
                        .font(.system(size: 200, weight: .semibold, design: .rounded)).minimumScaleFactor(0.01)
                        .foregroundStyle(.white).padding(8)
                }
                .aspectRatio(1, contentMode: .fit)
        }
    }
}

private struct Hint: View {
    let text: String

    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
