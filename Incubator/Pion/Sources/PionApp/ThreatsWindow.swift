// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AppKit
import NoodleSettingsUI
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
/// The counts across the top, the threats on the left with the open and worst first, and on the right their flow, with
/// the selected threat's links one by one beneath. Nothing here changes a case; agents mark entry points and targets in
/// Investigations.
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
    @State private var asking: [CaseQuestion] = []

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
                    ask(key.affected.first { $0.id == affectedSelection }, threatModel)
                }
        } else {
            let shown = threatModel.shown(status: status, minimumImpact: Investigation.Severity(rawValue: minimumImpact), search: search)
            content(threatModel, shown: shown, selection: $selection, focus: nil)
                .onAppear { focusedID = nil }
                .navigationSubtitle(model.subtitle(shown.count == 1 ? "1 threat" : "\(shown.count) threats", in: .threats))
                .searchable(text: $search, placement: .toolbar, prompt: "Search")
                .foldsToolbarSearch()
                .toolbar {
                    ask(shown.first { $0.id == selection }, threatModel)
                    filters
                }
        }
    }

    /// Before the filters, as in Assets.
    private func ask(_ threat: ThreatModel.Threat?, _ threatModel: ThreatModel) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            let questions = threat.map(threatModel.questions(about:)) ?? []
            Button("Ask…", systemImage: "questionmark.bubble") { asking = questions }
                .disabled(questions.isEmpty)
                .help("Ask the agent who recorded something on this threat")
        }
    }

    private func content(_ threatModel: ThreatModel, shown: [ThreatModel.Threat], selection: Binding<String?>,
                         focus: ThreatModel.Connection?) -> some View {
        VStack(spacing: 0) {
            summary(threatModel)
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
                ThreatBrowser(model: model, threatModel: threatModel, threats: shown, selection: selection, focus: focus,
                              openConversation: openConversation)
            }
        }
        .frame(minWidth: 1000, minHeight: 640)
        .sheet(item: $review) { first in
            MessageSheet(model: model, reviewing: first)
        }
        .sheet(isPresented: Binding(get: { !asking.isEmpty }, set: { if !$0 { asking = [] } })) {
            MessageSheet(model: model, asking: asking)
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
        return SummaryBar(counts: [
            ("Open Threats", open.count),
            ("High or Critical Risk", open.filter { $0.risk >= .high }.count),
            ("Mitigated", threatModel.threats.count - open.count),
            ("Needs Verification", open.filter { !$0.isVerified }.count)
        ]) {
            Divider().frame(height: 36)
            if let key {
                let link = "\(name(key.connection.from, threatModel)) → \(name(key.connection.to, threatModel))"
                let focused = key.connection.id == focusedID
                Button {
                    affectedSelection = key.affected.first { $0.id == selection }?.id ?? key.affected.first?.id
                    focusedID = focused ? nil : key.connection.id
                } label: {
                    HStack {
                        summaryStat("Block First · \(key.threats) closed · \(key.remaining) rerouted · −\(key.reduction) pts", link, wide: true)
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
                summaryStat("Block First", open.isEmpty ? "Nothing open" : "No single link reduces risk", wide: true)
            }
        }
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

/// An Investigation's own threats over its conversation, as Rook shows a Mission's graph: those it marked an end of or
/// recorded a link or control on, as the Threats window shows them.
struct InvestigationThreats: View {
    let model: PionModel
    let investigation: Investigation
    let close: () -> Void
    @State private var selection: String?

    static func sheetSize(in parent: CGSize) -> CGSize {
        CGSize(width: max(1, parent.width - 96), height: max(1, parent.height - 96))
    }

    var body: some View {
        let threatModel = model.threatModel(for: investigation)
        let threats = threatModel.threats(of: investigation.id)
        VStack(spacing: 0) {
            HStack {
                Text("Threats").font(.headline)
                Text("\(investigation.reference) \(investigation.title)").foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill").imageScale(.large) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            if threats.isEmpty {
                ContentUnavailableView("No Threats", systemImage: "point.3.connected.trianglepath.dotted")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ThreatBrowser(model: model, threatModel: threatModel, threats: threats, selection: $selection) { id in
                    close()
                    if id != investigation.id { (NSApp.delegate as? PionDelegate)?.showConversation(id) }
                }
            }
        }
    }
}

/// The threats in a list, their flow beside it and the selected one's links beneath it: the Threats window's, and an
/// Investigation's own over its conversation. Clicking an asset in the flow keeps the list and flow to the threats
/// through it until it is clicked again.
struct ThreatBrowser: View {
    let model: PionModel
    let threatModel: ThreatModel
    let threats: [ThreatModel.Threat]
    @Binding var selection: String?
    var focus: ThreatModel.Connection?
    let openConversation: (UUID) -> Void
    @State private var through: String?

    var body: some View {
        let listed = through.map { id in threats.filter { $0.passes(through: id) } } ?? threats
        let selected = listed.first { $0.id == selection }
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if let through, let node = threatModel.nodes[through] {
                    HStack {
                        Label("Through \(node.displayName)", systemImage: "line.3.horizontal.decrease")
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Button("Show All") { self.through = nil }.buttonStyle(.accentLink)
                    }
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    Divider()
                }
                List(selection: $selection) {
                    ForEach(listed) { threat in ThreatRow(threat: threat).tag(threat.id) }
                }
            }
            .frame(width: 340)
            Divider()
            VStack(spacing: 0) {
                ThreatFlow(flow: ThreatModel.Flow(listed, in: threatModel), selected: selected, focus: focus, through: $through)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                if let selected {
                    ThreatChain(threatModel: threatModel, threat: selected, focusedID: focus?.id, openConversation: openConversation)
                        .frame(height: 300)
                        .id(selected.id)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxHeight: .infinity)
        .onChange(of: listed.map(\.id), initial: true) {
            if selected == nil { selection = listed.first?.id }
        }
    }
}

extension ThreatModel.Threat {
    func passes(through id: String) -> Bool { path.contains { $0.from == id || $0.to == id } }
}

/// The threats as a flow from their entry points on the left to their targets on the right: each link a band as wide
/// as the threats through it, red when one is critical, orange when high, grey with a lock when blocked. Pointing at an
/// asset lights the threats through it; otherwise the selected threat's way is lit, its links numbered.
private struct ThreatFlow: View {
    let flow: ThreatModel.Flow
    let selected: ThreatModel.Threat?
    let focus: ThreatModel.Connection?
    @Binding var through: String?
    @State private var hovered: String?

    var body: some View {
        GeometryReader { geometry in
            let layout = ThreatFlowLayout(flow, viewport: geometry.size)
            let lit = lit
            ScrollView([.horizontal, .vertical]) {
                ZStack {
                    Canvas { context, _ in
                        for band in flow.bands { draw(band, layout: layout, lit: lit, in: &context) }
                    }
                    ForEach(Array(flow.columns.enumerated()), id: \.offset) { column, nodes in
                        ForEach(nodes) { node in
                            if let frame = layout.frames[node.id] {
                                asset(node, frame: frame, layout: layout, card: ThreatFlowLayout.isCard(column: column, of: flow.columns.count),
                                      dimmed: lit.map { lit in !flow.bands.contains { lit.contains($0.id) && [$0.connection.from, $0.connection.to].contains(node.id) } } ?? false)
                            }
                        }
                    }
                    if hovered == nil, through == nil, let selected {
                        ForEach(Array(selected.path.enumerated()), id: \.offset) { index, link in
                            if let middle = layout.middles[link.id] {
                                Text(link.how.isEmpty ? "\(index + 1)" : "\(index + 1) · \(link.how)")
                                    .font(.caption2.weight(.medium)).lineLimit(1)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.background, in: .capsule)
                                    .overlay { Capsule().strokeBorder(Color.primary.opacity(0.15)) }
                                    .frame(maxWidth: 130)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .help("\(link.how)\n\(link.confidence.title)")
                                    .position(middle)
                            }
                        }
                    }
                }
                .frame(width: layout.size.width, height: layout.size.height)
            }
            .scrollDisabled(layout.size == geometry.size)
        }
        .background(Color.primary.opacity(0.02))
    }

    /// The bands lit: those of the threats through the asset pointed at or picked, else the selected threat's.
    private var lit: Set<String>? {
        if let node = hovered ?? through {
            let threats = Set(flow.bands.flatMap(\.threats).filter { $0.passes(through: node) }.map(\.id))
            return Set(flow.bands.filter { $0.threats.contains { threats.contains($0.id) } }.map(\.id))
        }
        return selected.map { Set($0.path.map(\.id)) }
    }

    private func draw(_ band: ThreatModel.Flow.Band, layout: ThreatFlowLayout, lit: Set<String>?, in context: inout GraphicsContext) {
        guard let ribbon = layout.ribbons[band.id] else { return }
        let focused = band.id == focus?.id
        let risk: Color = switch band.risk {
        case .critical: .red
        case .high: .orange
        case nil: .secondary
        default: .primary
        }
        let color = focused ? Color.accentColor : risk
        let shown = lit.map { $0.contains(band.id) } ?? true
        let opacity: Double = !shown ? 0.07 : lit == nil ? (band.risk == nil ? 0.18 : 0.32) : 0.6
        context.fill(ribbon, with: .color(color.opacity(focused ? 0.7 : opacity)))
        if band.connection.isBlocked, let middle = layout.middles[band.id] {
            let mark = Path(ellipseIn: CGRect(x: middle.x - 9, y: middle.y - 9, width: 18, height: 18))
            context.fill(mark, with: .color(Color(nsColor: .windowBackgroundColor)))
            context.stroke(mark, with: .color(.green.opacity(shown ? 1 : 0.3)), lineWidth: 1.2)
            context.draw(Text(Image(systemName: "lock.fill")).font(.system(size: 9, weight: .bold))
                .foregroundStyle(.green.opacity(shown ? 1 : 0.3)), at: middle)
        }
    }

    /// An entry point or target as a card; an asset between as a bar with its name above it.
    @ViewBuilder
    private func asset(_ node: ThreatModel.Node, frame: CGRect, layout: ThreatFlowLayout, card: Bool, dimmed: Bool) -> some View {
        let threats = Set((flow.incoming(node.id) + flow.outgoing(node.id)).flatMap(\.threats))
        let open = threats.filter(\.isOpen)
        let count = threats.count == 1 ? "1 threat" : "\(threats.count) threats"
        let picked = through == node.id || [focus?.from, focus?.to].contains(node.id)
        let label = ThreatFlowLayout.label + 2
        // Sized to the asset alone and only then placed, so it answers to the pointer only over itself.
        Group {
            if card {
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name).font(.caption.weight(.semibold)).lineLimit(1)
                    Text("\(caption(node)) · \(count)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .background(.background, in: RoundedRectangle(cornerRadius: ThreatFlowLayout.cardCorner))
                .overlay {
                    RoundedRectangle(cornerRadius: ThreatFlowLayout.cardCorner)
                        .strokeBorder(picked ? Color.accentColor : node.impact?.color ?? Color.primary.opacity(0.2),
                                      lineWidth: picked ? 2.5 : node.impact == .critical ? 1.5 : 1)
                }
                .frame(width: frame.width, height: frame.height)
            } else {
                VStack(spacing: 2) {
                    VStack(spacing: 0) {
                        Text(node.name).font(.caption.weight(.semibold))
                        Text(node.access.map { "\($0.rawValue.capitalized) · \(count)" } ?? count)
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).truncationMode(.middle)
                    .frame(width: layout.labelWidth, height: ThreatFlowLayout.label, alignment: .bottom)
                    RoundedRectangle(cornerRadius: ThreatFlowLayout.barCorner).fill(picked ? Color.accentColor : Color.primary.opacity(0.55))
                        .frame(width: frame.width, height: frame.height)
                }
            }
        }
        .opacity(dimmed ? 0.35 : 1)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = node.id } else if hovered == node.id { hovered = nil }
        }
        .onTapGesture { through = through == node.id ? nil : node.id }
        .help("\(node.displayName)\n\(open.count) open of \(count) · \(open.filter { $0.risk >= .high }.count) high or critical")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .position(x: frame.midX, y: card ? frame.midY : frame.midY - label / 2)
    }

    /// That it is an entry point, or as a target its impact, with its access, short enough to leave room for the count.
    private func caption(_ node: ThreatModel.Node) -> String {
        let role = node.impact?.title ?? (node.isEntryPoint ? "Entry" : node.kind.title)
        return node.access.map { "\($0.rawValue.capitalized) · \(role)" } ?? role
    }
}

/// The selected threat's path, link by link: how each step works, whether evidence shows it and what blocks it, with the
/// Investigations each comes from.
private struct ThreatChain: View {
    let threatModel: ThreatModel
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
        ScrollView {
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
