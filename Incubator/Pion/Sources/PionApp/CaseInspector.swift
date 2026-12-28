// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AppKit
import NoodleCore
import PionCore
import SwiftUI

/// The case record beside an Investigation: its findings, evidence and entities; or the
/// append-only audit log.
struct CaseInspector: View {
    let model: PionModel
    @Bindable var window: WindowState
    let investigation: Investigation

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $window.inspectorTab) {
                ForEach(WindowState.InspectorTab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            Divider()
            switch window.inspectorTab {
            case .caseRecord: CaseRecordView(model: model, investigation: investigation)
            case .audit: AuditLogView(model: model, investigation: investigation)
            }
        }
    }
}

struct Heading: View {
    let title: String
    var count: Int?
    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            if let count { Text("\(count)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
            Spacer()
        }
    }
}

struct CaseRecordView: View {
    let model: PionModel
    let investigation: Investigation

    var body: some View {
        let record = model.caseRecord(investigation.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let note = investigation.closingNote {
                    VStack(alignment: .leading, spacing: 6) {
                        Heading(title: "Closing Note")
                        Text(note).font(.callout)
                    }
                }
                if !record.findings.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Heading(title: "Findings", count: record.findings.count)
                        ForEach(record.findings) { finding in FindingRow(model: model, finding: finding) }
                    }
                }
                if !record.evidence.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Heading(title: "Evidence", count: record.evidence.count)
                        ForEach(record.evidence) { item in EvidenceRow(model: model, evidence: item) }
                    }
                }
                if !record.activeLinks.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Heading(title: "Links", count: record.activeLinks.count)
                        ForEach(record.activeLinks) { link in LinkRow(link: link, record: record) }
                    }
                }
                if !record.activeEntities.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Heading(title: "Entities", count: record.activeEntities.count)
                        ForEach(record.activeEntities) { entity in
                            EntityRow(entity: entity, marks: record.marks.filter { $0.entity == entity.id }.map {
                                ThreatModel.MarkRecord(investigation: investigation, mark: $0)
                            })
                        }
                    }
                }
                if record.activeEntities.isEmpty && record.evidence.isEmpty && record.findings.isEmpty && record.activeLinks.isEmpty {
                    Text("No records yet.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
    }
}

struct FindingRow: View {
    let model: PionModel
    let finding: CaseRecord.Finding

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(finding.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                Tag(text: finding.confidence.title + " confidence", color: .secondary)
                Spacer()
                Text(model.name(of: finding.recordedBy)).font(.caption).foregroundStyle(.tertiary)
            }
            // Spaced and a little softer than the headings, so a column of long claims reads as text, not a wall.
            Text(finding.claim).font(.callout).lineSpacing(2.5).foregroundStyle(.primary.opacity(0.88)).textSelection(.enabled)
            Text("Evidence  " + finding.evidence.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: .rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect(cornerRadius: 10))
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                copyText("\(finding.id) (\(finding.confidence.rawValue) confidence): \(finding.claim)\nEvidence: \(finding.evidence.joined(separator: ", "))")
            }
            if let agent = model.agent(of: finding.recordedBy) {
                Divider()
                Button("Show Activity", systemImage: "list.bullet.rectangle") { model.showActivity(for: agent) }
            }
        }
    }
}

struct EvidenceRow: View {
    let model: PionModel
    let evidence: CaseRecord.Evidence
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Its own chevron, not a DisclosureGroup's: that one centres on the whole label, so it slid down as the
            // row opened. The title and summary open it, not only the chevron.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 12)
                VStack(alignment: .leading, spacing: 2) {
                    // One text, not the ID and the source side by side: in that row, inside the chevron's, a source
                    // within a few points of wrapping was measured a line taller or shorter than it was drawn, cut short
                    // and leaving a gap.
                    Text("\(Text(evidence.id).font(.caption.monospaced()).foregroundStyle(.secondary))  \(evidence.source)")
                        .font(.callout.weight(.medium))
                    Text(evidence.result).font(.callout).foregroundStyle(.secondary).lineLimit(expanded ? nil : 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    Text(evidence.method).font(.caption.monospaced()).textSelection(.enabled)
                        .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 4))
                    Text("Collected \(evidence.collectedAt.pionShort) by \(model.name(of: evidence.recordedBy))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.leading, 18)
            }
        }
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                copyText("\(evidence.id) from \(evidence.source): \(evidence.result)\nMethod: \(evidence.method)")
            }
            Button("Copy Method", systemImage: "terminal") { copyText(evidence.method) }
            Divider()
            Button(expanded ? "Collapse" : "Expand", systemImage: expanded ? "chevron.up" : "chevron.down") {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            }
            if let agent = model.agent(of: evidence.recordedBy) {
                Divider()
                Button("Show Activity", systemImage: "list.bullet.rectangle") { model.showActivity(for: agent) }
            }
        }
    }
}

/// A link of this case: its two entities, how one reaches the other, its evidence or that it is assumed, and its controls.
private struct LinkRow: View {
    let link: CaseRecord.Link
    let record: CaseRecord

    var body: some View {
        let names = Dictionary(record.entities.map { ($0.id, $0.name) }) { first, _ in first }
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(link.id).font(.caption.monospaced()).foregroundStyle(.secondary).fixedSize()
                Text("\(names[link.from] ?? link.from)  →  \(names[link.to] ?? link.to)").font(.callout.monospaced())
                    .lineLimit(2).textSelection(.enabled)
            }
            if !link.how.isEmpty { Text(link.how).font(.caption).foregroundStyle(.secondary) }
            Text(link.summary)
                .font(.caption.monospaced()).foregroundStyle(.tertiary)
            ForEach(link.controls) { control in
                Label("\(control.id)  \(control.description)", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                copyText("\(link.id) \(names[link.from] ?? link.from) → \(names[link.to] ?? link.to): \(link.how)")
            }
        }
    }
}

/// An entity of this case, with what this case last marked it as for the threat model.
private struct EntityRow: View {
    let entity: CaseRecord.Entity
    let marks: [ThreatModel.MarkRecord]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: entity.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(entity.name).font(.callout.monospaced()).textSelection(.enabled)
                if let detail = entity.detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                if !entity.identifiers.isEmpty {
                    Text(entity.identifiers.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        .lineLimit(2).textSelection(.enabled)
                }
                ForEach([nil] + CaseRecord.Access.allCases.map(Optional.some), id: \.self) { access in
                    let current = ThreatModel.currentMarks(marks, access: access)
                    let suffix = access.map { " · " + $0.rawValue } ?? " · Needs review"
                    if current.entry != nil || current.target != nil {
                        HStack(spacing: 4) {
                            if let entry = current.entry?.mark { Tag(text: "Entry Point" + suffix, color: .secondary).help(entry.why) }
                            if let decision = current.target?.mark, let impact = decision.target?.impact {
                                Tag(text: "\(impact.title) Target" + suffix, color: .secondary).help(decision.why)
                            }
                        }
                    }
                    if let proposal = current.proposal?.mark {
                        Text("Awaiting lead · \(CaseToolProvider.describe(proposal))").font(.caption).foregroundStyle(.orange)
                            .help(proposal.why)
                    }
                }
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { copyText(entity.name) }
        }
    }
}

/// The append-only log as a timeline, newest first and grouped by day: the time, a marker for the kind
/// of event, what happened, who did it, and the detail beneath.
struct AuditLogView: View {
    let model: PionModel
    let investigation: Investigation
    @AppStorage(AuditLog.hiddenKey) private var hiddenKinds = ""

    var body: some View {
        // Newest first; entries made at the same moment keep the order they were logged in.
        let logged = model.audit(investigation.id)
        // The kinds hidden in View › Audit Log stay out of every log.
        let hidden = AuditLog.hidden(hiddenKinds)
        let entries = logged.filter { !hidden.contains($0.event) }.enumerated().sorted { ($0.element.at, $0.offset) > ($1.element.at, $1.offset) }.map(\.element)
        let days = Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.at) }.sorted { $0.key > $1.key }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                ForEach(days, id: \.key) { day, items in
                    Section {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, entry in
                            AuditRow(model: model, investigationID: investigation.id, entry: entry, last: index == items.count - 1)
                        }
                    } header: {
                        Text(Calendar.current.isDateInToday(day) ? "Today" : day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            // Frosted and fading out at its foot, so entries pass under it without a hard band.
                            .background {
                                Rectangle().fill(.ultraThinMaterial)
                                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                                                         startPoint: .top, endPoint: .bottom))
                            }
                    }
                }
            }
            .padding(.bottom, 14)
        }
        .overlay {
            if logged.isEmpty {
                Text("Nothing logged yet.").font(.callout).foregroundStyle(.secondary)
            } else if entries.isEmpty {
                Text("Every entry here is of a kind hidden in View › Audit Log.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            }
        }
        .help("Append-only: every change to this Investigation, with who made it.")
    }
}

private struct AuditRow: View {
    let model: PionModel
    let investigationID: UUID
    let entry: AuditEntry
    let last: Bool

    var body: some View {
        let actor = model.name(of: entry.actor)
        HStack(alignment: .top, spacing: 10) {
            Text(entry.at.pionTime)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 36, alignment: .trailing)
                .padding(.top, 3)
            // The rail: a marker per entry, joined to the one below.
            ZStack(alignment: .top) {
                if !last {
                    Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1).padding(.top, 20)
                }
                Image(systemName: AuditLog.symbol(entry.event))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.75))
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.07), in: Circle())
            }
            .frame(width: 20)
            .frame(maxHeight: .infinity, alignment: .top)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(AuditLog.title(entry.event)).font(.callout.weight(.semibold))
                    Spacer(minLength: 6)
                    Text(actor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                AuditDetail(text: entry.detail)
            }
            .padding(.top, 1)
            .padding(.bottom, 14)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                copyText("\(entry.at.formatted(date: .abbreviated, time: .shortened)) \(AuditLog.title(entry.event)) by \(actor): \(entry.detail)")
            }
            if let agent = model.agent(of: entry.actor) {
                Divider()
                Button("Show Activity", systemImage: "list.bullet.rectangle") { model.showActivity(for: agent) }
            }
            Divider()
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([model.store.auditURL(investigationID)])
            }
        }
    }
}

/// Lays chips out in lines, wrapping as needed.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += line + spacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

extension PionModel {
    /// The agent behind a case entry, while it is still on the roster.
    func agent(of actor: CaseActor) -> AgentRecord? {
        if case .agent(let id) = actor { agent(id) } else { nil }
    }
}
