import AppKit
import PionCore
import SwiftUI

/// Window › Threats.
struct ThreatsMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Threats") { openWindow(id: ThreatsView.windowID) }
    }
}

struct ThreatsWindowScene: Scene {
    let model: PionModel
    let openConversation: (UUID) -> Void

    var body: some Scene {
        Window("Threats", id: ThreatsView.windowID) {
            ThreatsView(model: model, openConversation: openConversation)
        }
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        .commandsRemoved()
    }
}

/// The threat model: every way from an entry point to a target, worked out from the links the Investigations recorded.
/// The counts across the top, the threats on the left with the open and worst first, and on the right the graph of
/// every asset on a way in, with the selected threat's path drawn over it and its links one by one beneath. Nothing
/// here changes a case; agents mark entry points and targets in Investigations.
struct ThreatsView: View {
    static let windowID = "threats"

    let model: PionModel
    let openConversation: (UUID) -> Void
    @AppStorage("threatsStatus") private var status = ThreatModel.Status.all
    @AppStorage("threatsMinimumImpact") private var minimumImpact = ""
    @State private var search = ""
    @State private var selection: String?
    @State private var focusedID: String?
    @State private var affectedSelection: String?
    @State private var review: ThreatModel.AccessReview?

    var body: some View {
        let threatModel = model.threatModel
        if let key = threatModel.keyConnections.first, key.connection.id == focusedID {
            content(threatModel, shown: key.affected, selection: $affectedSelection, focus: key.connection)
                .navigationSubtitle(key.affected.count == 1 ? "1 affected threat" : "\(key.affected.count) affected threats")
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Button("Back", systemImage: "chevron.backward") { focusedID = nil }
                            .help("Back to Threats")
                    }
                }
        } else {
            let shown = threatModel.shown(status: status, minimumImpact: Investigation.Severity(rawValue: minimumImpact), search: search)
            content(threatModel, shown: shown, selection: $selection, focus: nil)
                .onAppear { focusedID = nil }
                .navigationSubtitle(shown.count == 1 ? "1 threat" : "\(shown.count) threats")
                .searchable(text: $search, placement: .toolbar, prompt: "Search")
                .toolbar { filters }
        }
    }

    private func content(_ threatModel: ThreatModel, shown: [ThreatModel.Threat], selection: Binding<String?>,
                         focus: ThreatModel.Connection?) -> some View {
        let selected = shown.first { $0.id == selection.wrappedValue }
        return VStack(spacing: 0) {
            summary(threatModel)
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 12)
            if let first = threatModel.reviewRequests.first {
                let records = threatModel.accessReview
                let count = records.count == 1 ? "1 record" : "\(records.count) records"
                Button { review = first } label: {
                    HStack(spacing: 5) {
                        Label("Access needs review · \(count) · Routes may be incomplete", systemImage: "clock")
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.callout).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.bottom, 10)
                .help("Message the investigation…\n" + records.joined(separator: ", "))
            }
            Divider()
            if shown.isEmpty {
                empty(threatModel)
            } else {
                HStack(spacing: 0) {
                    List(selection: selection) {
                        ForEach(shown) { threat in ThreatRow(threat: threat).tag(threat.id) }
                    }
                    .frame(width: 340)
                    Divider()
                    VStack(spacing: 0) {
                        ThreatGraph(threatModel: threatModel, highlighted: selected, focus: focus)
                            .frame(maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
                        Divider()
                        if let selected {
                            ThreatChain(model: model, threat: selected, focusedID: focus?.id, openConversation: openConversation)
                                .frame(height: 300)
                                .id(selected.id)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(minWidth: 1000, minHeight: 640)
        .sheet(item: $review) { first in
            AccessReviewSheet(model: model, first: first)
        }
        .onChange(of: shown.map(\.id), initial: true) {
            if selected == nil { selection.wrappedValue = shown.first?.id }
        }
    }

    @ToolbarContentBuilder private var filters: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Picker("Status", selection: $status) {
                Text("All Threats").tag(ThreatModel.Status.all)
                Divider()
                Text("Open").tag(ThreatModel.Status.open)
                Text("Mitigated").tag(ThreatModel.Status.mitigated)
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("Status")
        }
        MinimumSeverityPicker(title: "Impact", selection: $minimumImpact)
    }

    private func summary(_ threatModel: ThreatModel) -> some View {
        let open = threatModel.threats.filter(\.isOpen)
        let key = threatModel.keyConnections.first
        return HStack(spacing: 0) {
            stat("Open Threats", "\(open.count)")
            Divider().frame(height: 36)
            stat("High or Critical Risk", "\(open.filter { $0.risk >= .high }.count)")
            Divider().frame(height: 36)
            stat("Mitigated", "\(threatModel.threats.count - open.count)")
            Divider().frame(height: 36)
            stat("Needs Verification", "\(open.filter { !$0.isVerified }.count)")
            Divider().frame(height: 36)
            if let key {
                let link = "\(name(key.connection.from, threatModel)) → \(name(key.connection.to, threatModel))"
                let focused = key.connection.id == focusedID
                Button {
                    affectedSelection = key.affected.first { $0.id == selection }?.id ?? key.affected.first?.id
                    focusedID = focused ? nil : key.connection.id
                } label: {
                    HStack {
                        stat("Block First · \(key.threats) closed · \(key.remaining) rerouted · −\(key.reduction) pts", link, wide: true)
                        Image(systemName: focused ? "xmark.circle.fill" : "chevron.right")
                            .padding(.trailing, 16)
                    }
                    .foregroundStyle(Color.accentColor)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(focused ? "Back to Threats" : "Show threats affected by \(link)")
                .help(focused ? "Back to Threats" : "\(link)\nOf the affected threats, \(key.threats) would close and \(key.remaining) would stay open by another route. Estimated reduction of \(key.reduction) risk points on a scale of 1 to 4 per open threat.")
            } else {
                stat("Block First", open.isEmpty ? "Nothing open" : "No single link reduces risk", wide: true)
            }
        }
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func stat(_ title: String, _ value: String, wide: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
                .lineLimit(1).truncationMode(.middle)
        }
        .frame(minWidth: wide ? 240 : 110, maxWidth: wide ? .infinity : 170, alignment: .leading)
        .padding(.horizontal, 16)
    }

    private func name(_ id: String, _ threatModel: ThreatModel) -> String { threatModel.nodes[id]?.displayName ?? id }

    @ViewBuilder
    private func empty(_ threatModel: ThreatModel) -> some View {
        Group {
            if !threatModel.threats.isEmpty {
                if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("No Matching Threats", systemImage: "line.3.horizontal.decrease.circle")
                } else {
                    ContentUnavailableView.search(text: search)
                }
            } else if !threatModel.nodes.values.contains(where: \.isEntryPoint) || !threatModel.nodes.values.contains(where: { $0.impact != nil }) {
                ContentUnavailableView("No Entry Points or Targets", systemImage: "point.3.connected.trianglepath.dotted")
            } else if threatModel.connections.isEmpty {
                ContentUnavailableView("No Links", systemImage: "arrow.right")
            } else {
                ContentUnavailableView("No Matching Routes", systemImage: "point.3.connected.trianglepath.dotted")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A threat in the list: its risk, where it starts and what it reaches, and how far it is from being closed.
private struct ThreatRow: View {
    let threat: ThreatModel.Threat

    var body: some View {
        HStack(spacing: 8) {
            SeverityGlyph(severity: threat.risk, closed: !threat.isOpen, measure: "risk")
            VStack(alignment: .leading, spacing: 1) {
                Text("\(threat.entry.displayName) → \(threat.target.displayName)").lineLimit(2)
                    .foregroundStyle(threat.isOpen ? .primary : .secondary)
                Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if threat.isOpen {
                Tag(text: "Open", color: threat.risk == .critical ? .red : .secondary)
            } else {
                Tag(text: "Mitigated", color: .green, symbol: "lock.shield")
            }
        }
        .padding(.vertical, 2)
    }

    private var line: String {
        let steps = threat.path.count == 1 ? "1 link" : "\(threat.path.count) links"
        if !threat.isOpen, let control = threat.path.compactMap(\.blockingControl).first {
            return "\(steps) · blocked by \(control.control.id) in \(control.investigation.reference)"
        }
        let confidence = threat.needsReview ? "Needs review" : threat.confidence.title
        return "\(confidence) · \(threat.exposure.phrase) · \(steps)"
    }
}

/// Every asset on a way from an entry point to a target, in columns from the entry points on the left to the targets on
/// the right, with the links between them: solid when verified, dashed when inferred, dotted when assumed, grey when blocked. The
/// selected threat's path is drawn over the rest. It only shows; nothing here is chosen or moved.
private struct ThreatGraph: View {
    let threatModel: ThreatModel
    let highlighted: ThreatModel.Threat?
    let focus: ThreatModel.Connection?

    /// The least room between two assets of a column; a column needing more than the window has scrolls.
    private let rowGap: CGFloat = 14
    @State private var scroll = ScrollPosition(edge: .top)

    var body: some View {
        GeometryReader { geometry in
            let nodeSize = nodeSize(in: geometry.size)
            let tallest = CGFloat(threatModel.columns.map(\.count).max() ?? 0)
            let size = CGSize(width: geometry.size.width,
                              height: max(geometry.size.height, tallest * (nodeSize.height + rowGap) + rowGap))
            let places = positions(in: size, nodeSize: nodeSize)
            let onPath = Set(highlighted?.path.map(\.id) ?? [])
            let pathNodes = Set((highlighted?.path ?? []).flatMap { [$0.from, $0.to] })
            ScrollView(.vertical) {
                ZStack {
                    Canvas { context, _ in
                        for connection in threatModel.connections where connection.id != focus?.id {
                            guard let from = places[connection.from], let to = places[connection.to] else { continue }
                            draw(connection, from: from, to: to, nodeSize: nodeSize, emphasised: onPath.contains(connection.id), dimmed: highlighted != nil && !onPath.contains(connection.id),
                                 in: &context)
                        }
                        if let focus, let from = places[focus.from], let to = places[focus.to] {
                            draw(focus, from: from, to: to, nodeSize: nodeSize, emphasised: true, dimmed: false, in: &context)
                        }
                    }
                    ForEach(threatModel.columns.flatMap { $0 }) { node in
                        if let place = places[node.id] {
                            NodeCard(node: node, dimmed: highlighted != nil && !pathNodes.contains(node.id))
                                .frame(width: nodeSize.width, height: nodeSize.height)
                                .overlay {
                                    if node.id == focus?.from || node.id == focus?.to {
                                        RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 3)
                                    }
                                }
                                .position(place)
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .scrollDisabled(size.height <= geometry.size.height)
            .scrollPosition($scroll)
            // Keep the recommended link in view even when the rest of the path spans several screens.
            .onChange(of: highlighted?.id, initial: true) {
                let links = focus.map { [$0] } ?? highlighted?.path ?? []
                let path = links.flatMap { [$0.from, $0.to] }.compactMap { places[$0]?.y }
                guard let top = path.min(), let bottom = path.max(), size.height > geometry.size.height else { return }
                scroll.scrollTo(y: min(max(0, (top + bottom) / 2 - geometry.size.height / 2), size.height - geometry.size.height))
            }
        }
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.02))
    }

    /// As wide as the columns leave room for, with a gap for the links between them.
    private func nodeSize(in size: CGSize) -> CGSize {
        let columns = CGFloat(max(threatModel.columns.count, 1))
        return CGSize(width: min(168, max(104, (size.width - 48) / columns - 36)), height: 58)
    }

    /// Columns spread across the width, each column's assets spread down its height.
    private func positions(in size: CGSize, nodeSize: CGSize) -> [String: CGPoint] {
        let columns = threatModel.columns
        guard !columns.isEmpty else { return [:] }
        let margin = nodeSize.width / 2 + 24
        let step = columns.count > 1 ? (size.width - margin * 2) / CGFloat(columns.count - 1) : 0
        var places: [String: CGPoint] = [:]
        for (index, column) in columns.enumerated() {
            let x = columns.count > 1 ? margin + step * CGFloat(index) : size.width / 2
            let gap = size.height / CGFloat(column.count)
            for (row, node) in column.enumerated() {
                places[node.id] = CGPoint(x: x, y: gap * (CGFloat(row) + 0.5))
            }
        }
        return places
    }

    private func draw(_ connection: ThreatModel.Connection, from: CGPoint, to: CGPoint, nodeSize: CGSize, emphasised: Bool, dimmed: Bool,
                      in context: inout GraphicsContext) {
        let forward = to.x > from.x
        let start = CGPoint(x: from.x + (forward ? nodeSize.width / 2 : 0), y: from.y + (forward ? 0 : nodeSize.height / 2))
        let end = CGPoint(x: to.x - (forward ? nodeSize.width / 2 : 0), y: to.y + (forward ? 0 : -nodeSize.height / 2))
        var path = Path()
        path.move(to: start)
        let bend = forward ? max(40, (end.x - start.x) / 2) : 0
        path.addCurve(to: end, control1: CGPoint(x: start.x + bend, y: start.y), control2: CGPoint(x: end.x - bend, y: end.y))

        let focused = connection.id == focus?.id
        let color: Color = focused ? .accentColor : connection.isBlocked ? .secondary : (highlightedIsOpen ? .red : .orange)
        let shading = Color(color).opacity(dimmed ? 0.18 : (emphasised ? 1 : 0.55))
        let dash: [CGFloat] = switch connection.confidence {
        case .verified: []
        case .inferred: [7, 5]
        case .assumed: [1, 5]
        }
        let style = StrokeStyle(lineWidth: focused ? 5 : emphasised ? 3 : 1.5, lineCap: .round, dash: connection.isBlocked ? [6, 5] : dash)
        context.stroke(path, with: .color(connection.isBlocked ? Color.secondary.opacity(dimmed ? 0.18 : 0.6) : shading), style: style)

        // The arrowhead, pointing along the last stretch.
        let angle = forward ? 0.0 : (end.y > start.y ? Double.pi / 2 : -Double.pi / 2)
        var head = Path()
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - 9 * cos(angle - 0.45), y: end.y - 9 * sin(angle - 0.45)))
        head.addLine(to: CGPoint(x: end.x - 9 * cos(angle + 0.45), y: end.y - 9 * sin(angle + 0.45)))
        head.closeSubpath()
        context.fill(head, with: .color(connection.isBlocked ? Color.secondary.opacity(dimmed ? 0.18 : 0.6) : shading))

        if connection.isBlocked {
            let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            let mark = Path(ellipseIn: CGRect(x: middle.x - 9, y: middle.y - 9, width: 18, height: 18))
            context.fill(mark, with: .color(Color(nsColor: .windowBackgroundColor)))
            context.stroke(mark, with: .color(.green.opacity(dimmed ? 0.3 : 1)), lineWidth: emphasised ? 2 : 1.2)
            context.draw(Text(Image(systemName: "lock.fill")).font(.system(size: 9, weight: .bold)).foregroundStyle(.green.opacity(dimmed ? 0.3 : 1)),
                         at: middle)
        }
    }

    private var highlightedIsOpen: Bool { highlighted?.isOpen ?? true }
}

/// An asset on the graph: its name and kind, or that it is an entry point, or as a target its impact.
private struct NodeCard: View {
    let node: ThreatModel.Node
    let dimmed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(node.name).font(.caption.weight(.semibold)).lineLimit(2)
            Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(node.impact?.color ?? (node.isEntryPoint ? .orange : Color.primary.opacity(0.15)),
                              lineWidth: node.impact != nil || node.isEntryPoint ? 1.5 : 1)
        }
        .opacity(dimmed ? 0.4 : 1)
        .help(node.displayName)
    }

    private var caption: String {
        if let access = node.access {
            if let impact = node.impact { return "\(access.rawValue.capitalized) · \(impact.title)" }
            return access.rawValue.capitalized + (node.isEntryPoint ? " · Entry" : "")
        }
        if node.isEntryPoint { return "Entry point" }
        if let impact = node.impact { return "\(impact.title) impact" }
        return node.kind.title
    }
}

/// The selected threat's path, link by link: how each step works, whether evidence shows it and what blocks it, with the
/// Investigations each comes from.
private struct ThreatChain: View {
    let model: PionModel
    let threat: ThreatModel.Threat
    let focusedID: String?
    let openConversation: (UUID) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            details.onAppear {
                if let focusedID { proxy.scrollTo(focusedID, anchor: .top) }
            }
        }
    }

    private var details: some View {
        let threatModel = model.threatModel
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(threat.entry.displayName) → \(threat.target.displayName)").font(.headline)
                    Spacer()
                    Text(threat.isOpen ? "Open" : "Mitigated · All routes blocked")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("\(threat.risk.title) risk · \(threat.impact.title) impact · \(threat.likelihood.title) likelihood · \(threat.needsReview ? "Needs review" : threat.confidence.title)")
                    .font(.callout.weight(.medium))
                if threat.needsReview {
                    Label("Provisional risk · Access or step ratings need review", systemImage: "clock")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let other = threat.strongestPath {
                    DisclosureGroup("Better supported route · \(other.count) links") {
                        ForEach(Array(other.enumerated()), id: \.element.id) { index, connection in
                            step(index + 1, connection, threatModel)
                        }
                    }
                }
                if let entry = threat.entry.entry { marked("Entry point, \(threat.exposure.phrase.lowercased())", entry) }
                if let target = threat.target.target { marked("\(threat.impact.title) target", target) }
                ForEach(Array(threat.path.enumerated()), id: \.element.id) { index, connection in
                    step(index + 1, connection, threatModel)
                        .background {
                            if connection.id == focusedID {
                                RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)).padding(-6)
                            }
                        }
                        .id(connection.id)
                }
            }
            .padding(16)
        }
    }

    private func step(_ number: Int, _ connection: ThreatModel.Connection, _ threatModel: ThreatModel) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)").font(.caption.weight(.semibold).monospacedDigit())
                .frame(width: 20, height: 20)
                .background(Color.primary.opacity(0.07), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("\(threatModel.nodes[connection.from]?.name ?? connection.from) → \(threatModel.nodes[connection.to]?.name ?? connection.to)")
                        .font(.callout.weight(.semibold))
                    Tag(text: connection.latest.assessmentTitle, color: connection.isVerified ? .blue : .orange)
                    if connection.isBlocked { Tag(text: "Blocked", color: .green, symbol: "lock.shield") }
                }
                Text(connection.latest.accessSummary).font(.caption.weight(.medium))
                if !connection.how.isEmpty { Text(connection.how).font(.callout).foregroundStyle(.secondary) }
                if let assumptions = connection.latest.assumptions {
                    Text("Assumptions: \(assumptions)").font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                }
                ForEach(connection.appearances, id: \.self) { appearance in
                    source(appearance.investigation, appearance.link.id,
                           appearance.evidence.isEmpty ? "recorded, without evidence" : appearance.evidence.map { "\($0.id) \($0.source): \($0.result)" }.joined(separator: "; "))
                }
                ForEach(connection.controls, id: \.self) { record in
                    let blocking = connection.blockingControl?.control.id == record.control.id
                        && connection.blockingControl?.investigation.id == record.investigation.id
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: blocking ? "lock.fill" : "lock.open").foregroundStyle(blocking ? .green : .secondary)
                        Text("\(record.control.id) \(record.control.description)\(blocking ? "" : ", since shown not to hold")")
                            .font(.caption)
                        investigationButton(record.investigation)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// Why an Investigation marked an end of the threat as it is.
    private func marked(_ role: String, _ record: ThreatModel.MarkRecord) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            investigationButton(record.investigation)
            Text("\(role): \(record.mark.why)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private func source(_ investigation: Investigation, _ link: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            investigationButton(investigation)
            Text("\(link): \(text)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private func investigationButton(_ investigation: Investigation) -> some View {
        Button(investigation.reference) { openConversation(investigation.id) }
            .buttonStyle(.link)
            .font(.caption.monospaced())
            .help("Open \(investigation.reference) \(investigation.title)")
    }
}

extension CaseRecord.Mark.Exposure {
    /// What an attacker needs to start, as a threat's line says it.
    var phrase: String {
        switch self {
        case .anyone: "Open to anyone"
        case .credentials: "Needs credentials"
        case .credentialsAndMFA: "Needs credentials and MFA"
        case .inside: "Needs a foothold inside"
        }
    }
}
