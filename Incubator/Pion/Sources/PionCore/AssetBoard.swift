// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One thing in the environment as Investigations' agents recorded it, gathered across every Investigation it came up
/// in: the entities AssetIdentity finds are one.
public struct Asset: Identifiable, Hashable, Sendable {
    /// One Investigation it came up in, with the findings there that name it and the evidence they cite.
    public struct Appearance: Identifiable, Hashable, Sendable {
        public var id: UUID { investigation.id }
        public let investigation: Investigation
        public let entity: CaseRecord.Entity
        public let findings: [CaseRecord.Finding]
        public let evidence: [CaseRecord.Evidence]
        /// Whether the threat model uses it: a link starts or ends at it, or it is marked as an entry point or target.
        public let isInThreatModel: Bool
    }

    /// The kind and name it goes by, as AssetIdentity chose them.
    public let id: String
    public let kind: CaseRecord.Entity.Kind
    /// As most recently recorded.
    public let name: String
    public let detail: String?
    /// Every identifier recorded for it, oldest first.
    public let identifiers: [String]
    /// Most recently seen first.
    public let appearances: [Appearance]

    public var firstSeen: Date { appearances.map(\.entity.firstSeen).min()! }
    public var lastSeen: Date { appearances.map(\.entity.lastSeen).max()! }
    /// Whether it matters beyond one case: more than one Investigation recorded it, or the threat model uses it.
    public var isKey: Bool { Set(appearances.map(\.investigation.id)).count > 1 || appearances.contains(where: \.isInThreatModel) }
    public var openAppearances: [Appearance] { appearances.filter { !$0.investigation.isClosed } }
    /// What agents recorded about it, to ask them about: in each Investigation the entity, then the findings and evidence.
    public var questions: [CaseQuestion] {
        CaseQuestion.unique(appearances.flatMap { appearance -> [CaseQuestion?] in
            let investigation = appearance.investigation, entity = appearance.entity
            return [CaseQuestion(investigation, entity.id, by: entity.recordedBy, entity.name + (entity.detail.map { ", \($0)" } ?? ""))]
                + appearance.findings.map { CaseQuestion(investigation, $0.id, by: $0.recordedBy, $0.claim) }
                + appearance.evidence.map { CaseQuestion(investigation, $0.id, by: $0.recordedBy, "\($0.source): \($0.result)") }
        })
    }
    public var findingCount: Int { appearances.reduce(0) { $0 + $1.findings.count } }
    public var highConfidenceFindings: Int { appearances.reduce(0) { $0 + $1.findings.filter { $0.confidence == .high }.count } }
    /// The worst assessed severity among the open Investigations it is in.
    public var openSeverity: Investigation.Severity? { openAppearances.compactMap(\.investigation.severity).max() }
    public var worstSeverity: Investigation.Severity? { appearances.compactMap(\.investigation.severity).max() }
}

/// The Assets window's choices, and the assets they leave in the order they ask for.
public struct AssetBoard: Equatable, Sendable {
    public enum Kinds: String, CaseIterable, Sendable {
        /// Hosts, identities and services are assets: what can be at risk, rather than indicators pointing at it. The key
        /// ones are those more than one Investigation recorded, or the threat model uses.
        case key, all, hosts, identities, services, indicators, other, everything

        public var title: String {
            switch self {
            case .key: "Key Assets"
            case .all: "All Assets"
            case .everything: "Everything"
            default: rawValue.capitalized
            }
        }

        func contains(_ kind: CaseRecord.Entity.Kind) -> Bool {
            switch self {
            case .key, .all: [.host, .identity, .service].contains(kind)
            case .hosts: kind == .host
            case .identities: kind == .identity
            case .services: kind == .service
            case .indicators: kind == .indicator
            case .other: kind == .other
            case .everything: true
            }
        }
    }

    public enum Scope: String, CaseIterable, Sendable {
        case open, all
        public var title: String { self == .open ? "In Open Investigations" : "In Any Investigation" }
    }

    public enum Order: String, CaseIterable, Sendable {
        case severity, lastSeen, findings, name
        public var title: String {
            switch self {
            case .severity: "Severity"
            case .lastSeen: "Last Seen"
            case .findings: "Findings"
            case .name: "Name"
            }
        }
    }

    public var kinds: Kinds
    public var scope: Scope
    public var minimumSeverity: Investigation.Severity?
    /// Days; nil for any time.
    public var seenWithin: Int?
    public var search: String
    public var order: Order

    public init(kinds: Kinds = .key, scope: Scope = .open, minimumSeverity: Investigation.Severity? = nil,
                seenWithin: Int? = nil, search: String = "", order: Order = .severity) {
        self.kinds = kinds
        self.scope = scope
        self.minimumSeverity = minimumSeverity
        self.seenWithin = seenWithin
        self.search = search
        self.order = order
    }

    /// Every entity of every case, one asset for each that AssetIdentity finds.
    public static func assets(from cases: [(Investigation, CaseRecord)]) -> [Asset] {
        let identity = AssetIdentity(cases)
        var grouped: [String: [Asset.Appearance]] = [:]
        for (investigation, record) in cases {
            let marked = Dictionary(grouping: record.marks.map { ThreatModel.MarkRecord(investigation: investigation, mark: $0) }, by: \.mark.entity)
                .filter { _, marks in
                    Set(marks.map(\.mark.access)).contains {
                        let current = ThreatModel.currentMarks(marks, access: $0)
                        return current.entry != nil || current.target != nil
                    }
                }
            let used = Set(record.activeLinks.flatMap { [$0.from, $0.to] } + marked.keys)
            for entity in record.activeEntities {
                let findings = record.findings.filter { finding in
                    finding.entities.contains { $0.caseInsensitiveCompare(entity.name) == .orderedSame
                                                || $0.caseInsensitiveCompare(entity.id) == .orderedSame }
                }
                let cited = Set(findings.flatMap(\.evidence))
                let appearance = Asset.Appearance(investigation: investigation, entity: entity, findings: findings,
                                                  evidence: record.evidence.filter { cited.contains($0.id) }, isInThreatModel: used.contains(entity.id))
                grouped[identity.key(investigation.id, entity.id) ?? AssetIdentity.key(entity.kind, entity.name), default: []].append(appearance)
            }
        }
        return grouped.map { key, appearances in
            let latest = appearances.sorted { $0.entity.lastSeen > $1.entity.lastSeen }
            var identifiers: [String] = []
            for identifier in appearances.sorted(by: { $0.entity.firstSeen < $1.entity.firstSeen }).flatMap(\.entity.identifiers)
            where !identifiers.contains(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) {
                identifiers.append(identifier)
            }
            return Asset(id: key, kind: latest[0].entity.kind, name: latest[0].entity.name,
                         detail: latest.lazy.compactMap(\.entity.detail).first, identifiers: identifiers, appearances: latest)
        }
    }

    /// The assets these choices leave, in their order.
    public func shown(_ assets: [Asset], now: Date) -> [Asset] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let since = seenWithin.map { now.addingTimeInterval(-Double($0) * 86_400) }
        let shown = assets.filter { asset in
            let inScope = appearances(of: asset)
            guard kinds.contains(asset.kind), !inScope.isEmpty else { return false }
            // A search is for something in particular, so it looks through them all.
            if kinds == .key, query.isEmpty, !asset.isKey { return false }
            if let minimumSeverity { guard let severity = severity(of: asset), severity >= minimumSeverity else { return false } }
            if let since, asset.lastSeen < since { return false }
            guard !query.isEmpty else { return true }
            return ([asset.name, asset.detail ?? ""] + inScope.flatMap { [$0.investigation.reference, $0.investigation.title] })
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return shown.sorted { a, b in
            switch order {
            case .severity:
                let (left, right) = (severity(of: a).map { Investigation.Severity.allCases.firstIndex(of: $0)! } ?? -1,
                                     severity(of: b).map { Investigation.Severity.allCases.firstIndex(of: $0)! } ?? -1)
                if left != right { return left > right }
            case .findings:
                if a.findingCount != b.findingCount { return a.findingCount > b.findingCount }
            case .name:
                let compared = a.name.localizedStandardCompare(b.name)
                if compared != .orderedSame { return compared == .orderedAscending }
            case .lastSeen:
                break
            }
            if a.lastSeen != b.lastSeen { return a.lastSeen > b.lastSeen }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The Investigations of an asset these choices look at.
    public func appearances(of asset: Asset) -> [Asset.Appearance] { scope == .open ? asset.openAppearances : asset.appearances }

    /// The severity an asset ranks by under these choices.
    public func severity(of asset: Asset) -> Investigation.Severity? { scope == .open ? asset.openSeverity : asset.worstSeverity }

    public struct Summary: Equatable, Sendable {
        public let assets: Int
        public let inOpenInvestigations: Int
        public let highOrCritical: Int
        public let seenThisWeek: Int
    }

    /// Counts across hosts, identities and services, whatever the choices.
    public static func summary(of assets: [Asset], now: Date) -> Summary {
        let assets = assets.filter { Kinds.all.contains($0.kind) }
        let week = now.addingTimeInterval(-7 * 86_400)
        return Summary(assets: assets.count,
                       inOpenInvestigations: assets.filter { !$0.openAppearances.isEmpty }.count,
                       highOrCritical: assets.filter { ($0.openSeverity ?? .low) >= .high }.count,
                       seenThisWeek: assets.filter { $0.lastSeen >= week }.count)
    }
}

/// Assets and Threats group entities by kind and name or by a shared identifying value across Investigations.
public struct AssetIdentity: Sendable {
    private let keys: [UUID: [String: String]]

    /// How an entity is known without identifiers, such as service:github.
    public static func key(_ kind: CaseRecord.Entity.Kind, _ name: String) -> String { kind.rawValue + ":" + name.lowercased() }

    /// A load balancer or CDN can put unrelated services on one address. Keep the observation on each asset.
    static func identifiesAsset(_ value: String) -> Bool {
        (try? ServiceInput.ip(value)) == nil
    }

    public init(_ cases: [(Investigation, CaseRecord)]) {
        // Names and identifiers joined into groups, each group an asset, keyed by the first of its names in order.
        var parent: [String: String] = [:]
        func root(_ node: String) -> String {
            var node = node
            while let up = parent[node], up != node { node = up }
            return node
        }
        func join(_ a: String, _ b: String) {
            let (x, y) = (root(a), root(b))
            if x != y { parent[max(x, y)] = min(x, y) }
        }
        for (_, record) in cases {
            for entity in record.activeEntities {
                let name = Self.key(entity.kind, entity.name)
                if parent[name] == nil { parent[name] = name }
                for identifier in entity.identifiers where Self.identifiesAsset(identifier) {
                    // A character no name key starts with keeps identifiers from meeting names, and sorts them after.
                    let node = "~" + identifier.lowercased()
                    if parent[node] == nil { parent[node] = node }
                    join(name, node)
                }
            }
        }
        var keys: [UUID: [String: String]] = [:]
        for (investigation, record) in cases {
            for entity in record.activeEntities { keys[investigation.id, default: [:]][entity.id] = root(Self.key(entity.kind, entity.name)) }
        }
        self.keys = keys
    }

    /// The asset an active entity of an Investigation's case is, as its kind and name key.
    public func key(_ investigation: UUID, _ entity: String) -> String? { keys[investigation]?[entity] }
}
