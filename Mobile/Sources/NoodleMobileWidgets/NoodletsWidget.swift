// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import WidgetKit

struct NoodletsEntry: TimelineEntry {
    var date = Date()
    var items: [WidgetNoodlet]
    var preview = false
    var names = true
    var details = true
}

struct NoodletsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NoodletsEntry {
        NoodletsEntry(items: ["Moonfold", "Skywake", "Garden", "Glow"].map {
            WidgetNoodlet(hub: "sample", uuid: UUID(), title: $0, isPrivate: false, spaces: [], artwork: "sample")
        })
    }

    func snapshot(for configuration: NoodletsIntent, in context: Context) async -> NoodletsEntry {
        let result = entry(configuration)
        return context.isPreview && result.items.isEmpty ? placeholder(in: context) : result
    }

    func timeline(for configuration: NoodletsIntent, in context: Context) async -> Timeline<NoodletsEntry> {
        Timeline(entries: [entry(configuration)], policy: .never)
    }

    private func entry(_ configuration: NoodletsIntent) -> NoodletsEntry {
        let shelf = Shelf.load()
        let space = configuration.space?.id ?? WidgetSpace.allID
        let items = shelf.noodlets(in: space, category: configuration.category, order: configuration.order,
                                   picks: configuration.picks?.map(\.id) ?? [])
        return NoodletsEntry(items: Array(items.prefix(16)), preview: configuration.look == .preview,
                             names: configuration.names, details: configuration.details)
    }
}

struct NoodletProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NoodletsEntry {
        NoodletsEntry(items: [], preview: true, details: false)
    }

    /// The gallery shows a noodlet as it would look, not the hint to choose one.
    func snapshot(for configuration: NoodletWidgetIntent, in context: Context) async -> NoodletsEntry {
        let result = entry(configuration)
        guard context.isPreview, result.items.isEmpty else { return result }
        let sample = WidgetNoodlet(hub: "sample", uuid: UUID(), title: "Moonfold", isPrivate: false, spaces: [], artwork: "sample")
        return NoodletsEntry(items: [sample], preview: true, details: false)
    }

    func timeline(for configuration: NoodletWidgetIntent, in context: Context) async -> Timeline<NoodletsEntry> {
        Timeline(entries: [entry(configuration)], policy: .never)
    }

    private func entry(_ configuration: NoodletWidgetIntent) -> NoodletsEntry {
        let item = Shelf.load().selectedNoodlet(configuration.noodlet?.id)
        return NoodletsEntry(items: item.map { [$0] } ?? [], preview: true, names: configuration.showName, details: false)
    }
}

struct NoodletWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Noodlet", intent: NoodletWidgetIntent.self, provider: NoodletProvider()) { entry in
            NoodletsView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Noodlet")
        .description("Open one noodlet with a tap.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

struct NoodletsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Noodlets", intent: NoodletsIntent.self, provider: NoodletsProvider()) { entry in
            NoodletsView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Noodlets")
        .description("Launch a favourite or make a shelf of games.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private extension WidgetNoodlet {
    var colour: Color {
        guard let tint, tint.count == 3 else { return .indigo }
        return Color(red: tint[0], green: tint[1], blue: tint[2])
    }

    func image(_ suffix: String) -> UIImage? {
        guard let path = BotWidgetShelf.configured()?.art.appendingPathComponent(artwork + suffix).path else { return nil }
        return UIImage(contentsOfFile: path)
    }
}

struct NoodletsView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NoodletsEntry

    var body: some View {
        if let item = entry.items.first {
            if family == .systemSmall {
                icon(item).padding(14).widgetURL(item.url)
            } else if entry.preview {
                card(item).widgetURL(item.url).accessibilityElement(children: .ignore).accessibilityLabel(item.title)
            } else {
                GeometryReader { proxy in
                    let rows = family == .systemLarge ? 4 : 2
                    let width = proxy.size.width / 4
                    let height = proxy.size.height / CGFloat(rows)
                    ForEach(Array(entry.items.prefix(rows * 4).enumerated()), id: \.element.id) { index, item in
                        icon(item)
                            .frame(width: width - 6, height: height - 6)
                            .accessibilityHidden(true)
                            .overlay {
                                Link(destination: item.url) { Rectangle().fill(.clear).contentShape(Rectangle()) }
                                    .buttonStyle(.plain).accessibilityLabel(item.title)
                            }
                            .position(x: width * (CGFloat(index % 4) + 0.5), y: height * (CGFloat(index / 4) + 0.5))
                    }
                }.padding(10)
            }
        } else {
            Text("Touch and hold to edit this widget and choose a noodlet.")
                .font(.caption).multilineTextAlignment(.center).padding()
        }
    }

    private func icon(_ item: WidgetNoodlet) -> some View {
        VStack(spacing: 2) {
            symbol(item).frame(maxWidth: .infinity, maxHeight: .infinity)
            if entry.names {
                Text(item.title).font(family == .systemSmall ? .headline : .caption2).lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(item.title)
    }

    @ViewBuilder private func symbol(_ item: WidgetNoodlet) -> some View {
        if let image = item.image(".png") {
            Image(uiImage: image).resizable().widgetAccentedRenderingMode(.accentedDesaturated).scaledToFit()
        } else {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(item.colour.gradient)
                .overlay { Text(item.title.prefix(1)).font(.title.bold()).foregroundStyle(.white) }
                .aspectRatio(1, contentMode: .fit)
        }
    }

    private func card(_ item: WidgetNoodlet) -> some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            ZStack(alignment: .bottomLeading) {
                if let image = item.image(".jpg") {
                    Image(uiImage: image).resizable().widgetAccentedRenderingMode(.accentedDesaturated).scaledToFill()
                        .frame(width: w, height: h).clipped()
                } else {
                    LinearGradient(colors: [item.colour, .indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    ZStack {
                        ForEach(1...6, id: \.self) { index in
                            Circle().stroke(.white.opacity(0.24), lineWidth: 0.7)
                                .frame(width: w * (0.25 + Double(index) * 0.14))
                        }
                        symbol(item).frame(width: min(h * 0.55, w * 0.4), height: min(h * 0.55, w * 0.4))
                            .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
                    }.position(x: w * 0.76, y: h * 0.43)
                }
                if entry.names || (entry.details && item.detail != nil) {
                    LinearGradient(colors: [.clear, .black.opacity(0.83)], startPoint: .top, endPoint: .bottom)
                        .frame(height: h * 0.65)
                    VStack(alignment: .leading, spacing: 2) {
                        if entry.names { Text(item.title).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7) }
                        if entry.details, let detail = item.detail {
                            Text(detail).font(.subheadline).lineLimit(family == .systemLarge ? 2 : 1)
                        }
                    }
                    .foregroundStyle(.white).shadow(radius: 3).padding(16)
                }
            }.frame(width: w, height: h).clipped()
        }
    }
}
