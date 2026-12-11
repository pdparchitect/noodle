import AppKit
import PionCore
import SwiftUI

/// Window › Assets.
struct AssetsMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Assets") { openWindow(id: AssetsView.windowID) }
    }
}

struct AssetsWindowScene: Scene {
    let model: PionModel
    let openConversation: (UUID) -> Void

    var body: some Scene {
        Window("Assets", id: AssetsView.windowID) {
            AssetsView(model: model, openConversation: openConversation)
        }
        .defaultSize(width: 1100, height: 720)
        .windowResizability(.contentMinSize)
        .commandsRemoved()
    }
}

/// Every host, identity and service the Investigations' agents recorded, across Investigations: the counts across the
/// top, then the assets the toolbar's choices leave, ranked by the severity of the Investigations they are in, beside
/// the one selected with its Investigations, findings and evidence. Nothing here changes a case.
struct AssetsView: View {
    static let windowID = "assets"

    let model: PionModel
    let openConversation: (UUID) -> Void
    @AppStorage("assetsKinds") private var kinds = AssetBoard.Kinds.assets
    @AppStorage("assetsScope") private var scope = AssetBoard.Scope.open
    @AppStorage("assetsOrder") private var order = AssetBoard.Order.severity
    /// A severity's raw value, or empty for any.
    @AppStorage("assetsMinimumSeverity") private var minimumSeverity = ""
    /// Days, or 0 for any time.
    @AppStorage("assetsSeenWithin") private var seenWithin = 0
    @State private var search = ""
    @State private var selection: String?

    private var board: AssetBoard {
        AssetBoard(kinds: kinds, scope: scope, minimumSeverity: Investigation.Severity(rawValue: minimumSeverity),
                   seenWithin: seenWithin == 0 ? nil : seenWithin, search: search, order: order)
    }

    var body: some View {
        let assets = model.assets
        let board = board
        let shown = board.shown(assets, now: Date())
        VStack(spacing: 0) {
            summary(AssetBoard.summary(of: assets, now: Date()))
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 12)
            Divider()
            HStack(spacing: 0) {
                list(shown, board: board)
                    .frame(width: 380)
                Divider()
                detail(shown.first { $0.id == selection }, board: board)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(minWidth: 900, minHeight: 560)
        .navigationSubtitle(shown.count == 1 ? "1 asset" : "\(shown.count) assets")
        .searchable(text: $search, placement: .toolbar, prompt: "Search")
        .toolbar { toolbar() }
    }

    private func summary(_ summary: AssetBoard.Summary) -> some View {
        HStack(spacing: 0) {
            stat("Assets", summary.assets)
            Divider().frame(height: 36)
            stat("In Open Investigations", summary.inOpenInvestigations)
            Divider().frame(height: 36)
            stat("High or Critical", summary.highOrCritical)
            Divider().frame(height: 36)
            stat("Seen This Week", summary.seenThisWeek)
        }
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func stat(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value, format: .number).font(.title2.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func list(_ assets: [Asset], board: AssetBoard) -> some View {
        if assets.isEmpty {
            Group {
                if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView.search(text: search)
                } else if model.assets.isEmpty {
                    ContentUnavailableView("No Assets", systemImage: "desktopcomputer",
                                           description: Text("Hosts, identities and services appear here as agents record them in Investigations."))
                } else {
                    ContentUnavailableView("No Matching Assets", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("Change the filters in the toolbar to see more."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                ForEach(assets) { asset in
                    AssetRow(asset: asset, board: board).tag(asset.id)
                }
            }
            // The worst asset is the one to look at first.
            .onAppear { if selection == nil { selection = assets.first?.id } }
            // Return and a double click open the Investigation it was last seen in.
            .contextMenu(forSelectionType: String.self) { ids in
                if let asset = ids.first.flatMap({ id in assets.first { $0.id == id } }) {
                    Button("Open \(board.appearances(of: asset)[0].investigation.reference)") {
                        openConversation(board.appearances(of: asset)[0].investigation.id)
                    }
                    Button("Copy Name") { copyText(asset.name) }
                    Divider()
                    // What the threat model starts from and protects; Window › Threats shows the ways between them.
                    let scope = model.store.threatScope()
                    Toggle("Entry Point", isOn: Binding(get: { scope.entryPoints.contains(asset.id) },
                                                        set: { model.setEntryPoint(asset.id, $0) }))
                    Picker("Target", selection: Binding(get: { scope.targets[asset.id] }, set: { model.setTarget(asset.id, impact: $0) })) {
                        Text("Not a Target").tag(Investigation.Severity?.none)
                        Divider()
                        ForEach(Investigation.Severity.allCases.reversed()) { impact in
                            Text("\(impact.title) Impact").tag(Optional(impact))
                        }
                    }
                }
            } primaryAction: { ids in
                if let asset = ids.first.flatMap({ id in assets.first { $0.id == id } }) {
                    openConversation(board.appearances(of: asset)[0].investigation.id)
                }
            }
        }
    }

    @ViewBuilder
    private func detail(_ asset: Asset?, board: AssetBoard) -> some View {
        if let asset {
            AssetDetail(model: model, asset: asset, board: board, openConversation: openConversation)
                .id(asset.id)
        } else {
            ContentUnavailableView("No Asset Selected", systemImage: "desktopcomputer")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder
    private func toolbar() -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Picker("Kind", selection: $kinds) {
                Text(AssetBoard.Kinds.assets.title).tag(AssetBoard.Kinds.assets)
                Divider()
                ForEach([AssetBoard.Kinds.hosts, .identities, .services]) { Text($0.title).tag($0) }
                Divider()
                ForEach([AssetBoard.Kinds.indicators, .other]) { Text($0.title).tag($0) }
                Divider()
                Text(AssetBoard.Kinds.everything.title).tag(AssetBoard.Kinds.everything)
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("Kind")
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("Investigations", selection: $scope) {
                ForEach(AssetBoard.Scope.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("Investigations")
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("Severity", selection: $minimumSeverity) {
                Text("Any Severity").tag("")
                Divider()
                ForEach([Investigation.Severity.medium, .high]) { Text("\($0.title) or Above").tag($0.rawValue) }
                Text(Investigation.Severity.critical.title).tag(Investigation.Severity.critical.rawValue)
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("Severity")
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("Seen", selection: $seenWithin) {
                Text("Any Time").tag(0)
                Divider()
                ForEach([7, 30, 90], id: \.self) { Text("Seen in the Past \($0) Days").tag($0) }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("Last Seen")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .primaryAction) {
            Picker("Sort By", selection: $order) {
                ForEach(AssetBoard.Order.allCases) { Text("By \($0.title)").tag($0) }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("Sort By")
        }
    }
}

extension AssetBoard.Kinds: Identifiable { public var id: Self { self } }
extension AssetBoard.Scope: Identifiable { public var id: Self { self } }
extension AssetBoard.Order: Identifiable { public var id: Self { self } }
extension Investigation.Severity: Identifiable { public var id: Self { self } }

/// An asset in the list: its kind, its name, how many Investigations and findings name it, and the severity it ranks by.
private struct AssetRow: View {
    let asset: Asset
    let board: AssetBoard

    var body: some View {
        let appearances = board.appearances(of: asset)
        HStack(spacing: 8) {
            Image(systemName: asset.kind.symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(asset.name).font(.body.monospaced()).lineLimit(1).truncationMode(.middle)
                Text(line(appearances)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                SeverityGlyph(severity: board.severity(of: asset), closed: asset.openSeverity == nil)
                Text(asset.lastSeen.pionShort).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .help(asset.detail ?? asset.name)
    }

    private func line(_ appearances: [Asset.Appearance]) -> String {
        let cases = appearances.count == 1
            ? "\(appearances[0].investigation.reference) \(appearances[0].investigation.title)"
            : "\(appearances.count) investigations"
        let findings = appearances.reduce(0) { $0 + $1.findings.count }
        return findings == 0 ? cases : cases + " · " + (findings == 1 ? "1 finding" : "\(findings) findings")
    }
}

/// The selected asset: what it is and when it was seen, then each Investigation it came up in, worst first, with the
/// findings there that name it and the evidence they stand on.
private struct AssetDetail: View {
    let model: PionModel
    let asset: Asset
    let board: AssetBoard
    let openConversation: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text(asset.name).font(.title3.weight(.semibold).monospaced()).textSelection(.enabled)
                    } icon: {
                        Image(systemName: asset.kind.symbol).foregroundStyle(.secondary)
                    }
                    if let detail = asset.detail {
                        Text(detail).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                facts
                ForEach(ranked) { appearance in
                    AppearanceSection(model: model, appearance: appearance, openConversation: openConversation)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Open before closed, then the worst severity, then the latest seen.
    private var ranked: [Asset.Appearance] {
        asset.appearances.sorted {
            ($0.investigation.isClosed ? 1 : 0, -$0.investigation.severityRank, -$0.entity.lastSeen.timeIntervalSince1970)
                < ($1.investigation.isClosed ? 1 : 0, -$1.investigation.severityRank, -$1.entity.lastSeen.timeIntervalSince1970)
        }
    }

    private var facts: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                label("Kind")
                Text(asset.kind.title)
            }
            GridRow {
                label("Investigations")
                Text("\(asset.appearances.count), \(asset.openAppearances.count) open")
            }
            GridRow {
                label("Severity")
                HStack(spacing: 6) {
                    SeverityGlyph(severity: asset.openSeverity ?? asset.worstSeverity, closed: asset.openSeverity == nil)
                    Text(severityLine)
                }
            }
            GridRow {
                label("Findings")
                Text(asset.findingCount == 0 ? "None" : "\(asset.findingCount), \(asset.highConfidenceFindings) with high confidence")
            }
            GridRow {
                label("First Seen")
                Text(asset.firstSeen, format: .dateTime.day().month().year().hour().minute())
            }
            GridRow {
                label("Last Seen")
                Text(asset.lastSeen, format: .dateTime.day().month().year().hour().minute())
            }
        }
    }

    private var severityLine: String {
        if let open = asset.openSeverity { return "\(open.title) in an open investigation" }
        if let worst = asset.worstSeverity { return "\(worst.title), in closed investigations only" }
        return "Not assessed"
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }
}

/// One Investigation an asset came up in: its reference, title, status and severity, what it recorded about the asset
/// there, and the findings naming it with their evidence.
private struct AppearanceSection: View {
    let model: PionModel
    let appearance: Asset.Appearance
    let openConversation: (UUID) -> Void

    var body: some View {
        let investigation = appearance.investigation
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SeverityGlyph(severity: investigation.severity, closed: investigation.isClosed)
                Text(investigation.reference).font(.callout.monospaced()).foregroundStyle(.secondary)
                Text(investigation.title).font(.headline).lineLimit(1)
                Tag(text: investigation.status.title, color: .secondary, symbol: investigation.status.symbol)
                Spacer(minLength: 8)
                Button("Open") { openConversation(investigation.id) }
                    .buttonStyle(.accentLink)
            }
            Text("Recorded as \(appearance.entity.id) \(appearance.entity.name), seen \(appearance.entity.firstSeen.pionShort) to \(appearance.entity.lastSeen.pionShort)"
                 + (appearance.entity.detail.map { ": \($0)" } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !appearance.findings.isEmpty {
                Heading(title: "Findings", count: appearance.findings.count)
                ForEach(appearance.findings) { FindingRow(model: model, finding: $0) }
            }
            if !appearance.evidence.isEmpty {
                Heading(title: "Evidence", count: appearance.evidence.count)
                ForEach(appearance.evidence) { EvidenceRow(model: model, evidence: $0) }
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.05), in: .rect(cornerRadius: 10, style: .continuous))
        .opacity(investigation.isClosed ? 0.75 : 1)
    }
}
