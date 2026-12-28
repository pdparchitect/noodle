// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore

/// The links every Investigation recorded, joined by the assets at their ends, and the threats they make: for each entry
/// point and target the Investigations marked, whether any way from one to the other is still open. Nothing here is stored; it is worked out again
/// from the cases, so it changes as soon as they do.
public struct ThreatModel: Sendable {
    /// A position on the graph is an asset with one specific kind of access.
    /// Links from older records meet only other unscoped records, never a known capability.
    public struct Node: Identifiable, Hashable, Sendable {
        public let id: String
        public let assetID: String
        public let access: CaseRecord.Access?
        public var displayName: String { access.map { "\(name) (\($0.rawValue))" } ?? name }
        public let kind: CaseRecord.Entity.Kind
        public let name: String
        /// The newest mark making it an entry point, while no newer one says it is not.
        public let entry: MarkRecord?
        /// The newest mark making it a target, while no newer one says it is not.
        public let target: MarkRecord?
        public var isEntryPoint: Bool { entry != nil }
        /// How bad losing it would be, when it is a target.
        public var impact: Investigation.Severity? { target?.mark.target?.impact }
    }

    /// A mark one Investigation recorded on an asset.
    public struct MarkRecord: Hashable, Sendable {
        public let investigation: Investigation
        public let mark: CaseRecord.Mark

        public init(investigation: Investigation, mark: CaseRecord.Mark) {
            self.investigation = investigation
            self.mark = mark
        }
    }

    /// Entry and target decisions replace their unscoped predecessors independently.
    /// A proposal never supersedes a decision. Input is in recording order.
    public static func currentMarks(_ records: [MarkRecord], access: CaseRecord.Access?)
        -> (entry: MarkRecord?, target: MarkRecord?, proposal: MarkRecord?) {
        let matching = records.filter { $0.mark.access == access }
        var entry = matching.last { $0.mark.entryPoint != nil }
        var target = matching.last { $0.mark.target != nil && $0.mark.proposed != true }
        let latest = matching.last { $0.mark.target != nil }
        if access == nil {
            if records.contains(where: { $0.mark.access != nil && $0.mark.entryPoint != nil }) { entry = nil }
            if records.contains(where: { $0.mark.access != nil && $0.mark.target != nil && $0.mark.proposed != true }) { target = nil }
        }
        return (entry?.mark.entryPoint == true ? entry : nil, target?.mark.target?.impact == nil ? nil : target,
                latest?.mark.proposed == true ? latest : nil)
    }

    /// One Investigation's record of a link, with the evidence it cites.
    public struct Appearance: Hashable, Sendable {
        public let investigation: Investigation
        public let link: CaseRecord.Link
        public let evidence: [CaseRecord.Evidence]
    }

    /// A control one Investigation recorded on a link, with the evidence it cites.
    public struct ControlRecord: Hashable, Sendable {
        public let investigation: Investigation
        public let control: CaseRecord.Control
        public let evidence: [CaseRecord.Evidence]
    }

    /// Every Investigation's record of a link between the same two assets, taken together.
    public struct Connection: Identifiable, Hashable, Sendable {
        public let from: String
        public let to: String
        /// Oldest first.
        public let appearances: [Appearance]
        /// Oldest first.
        public let controls: [ControlRecord]
        public var id: String { from + "→" + to }
        /// Read the claim and its assessment together. An older citation cannot verify a newer claim.
        public var latest: CaseRecord.Link { appearances.last!.link }
        public var how: String { appearances.last { !$0.link.how.isEmpty }?.link.how ?? "" }
        public var confidence: CaseRecord.Link.Confidence { latest.assessment }
        public var likelihood: CaseRecord.Link.Likelihood { latest.likelihood ?? .possible }
        public var isVerified: Bool { confidence == .verified }
        public var verifiedAt: Date? {
            appearances.compactMap { $0.link.confidence == nil ? nil : $0.link.verifiedAt }.max()
        }
        /// The control that blocks it: the newest, when nothing since shows the link working.
        public var blockingControl: ControlRecord? {
            guard let newest = controls.max(by: { $0.control.recordedAt < $1.control.recordedAt }) else { return nil }
            return verifiedAt.map { newest.control.recordedAt >= $0 } ?? true ? newest : nil
        }
        public var isBlocked: Bool { blockingControl != nil }
    }

    /// Each pair counts once. The most likely open path determines risk. Keep a better-supported
    /// alternative visible even when it is less likely. With all paths blocked show the shortest.
    public struct Threat: Identifiable, Hashable, Sendable {
        public let entry: Node
        public let target: Node
        public let path: [Connection]
        public let isOpen: Bool
        public var strongestPath: [Connection]?
        public var id: String { entry.id + "→" + target.id }
        public var impact: Investigation.Severity { target.impact ?? .low }
        public var exposure: CaseRecord.Mark.Exposure { entry.entry?.mark.exposure ?? .inside }
        public var likelihood: CaseRecord.Link.Likelihood {
            let rank = min(exposure.rank, path.map { $0.likelihood.rank }.min() ?? 0)
            return CaseRecord.Link.Likelihood.allCases[rank]
        }
        public var risk: Investigation.Severity { likelihood.risk(impact: impact) }
        public var confidence: CaseRecord.Link.Confidence {
            path.map(\.confidence).min { $0.rank < $1.rank } ?? .assumed
        }
        public var isVerified: Bool { !needsReview && confidence == .verified }
        public var needsReview: Bool { path.contains { $0.latest.needsReview } }
    }

    public enum Status: String, Sendable { case all, open, mitigated }

    public let nodes: [String: Node]
    public let connections: [Connection]
    /// Include incomplete records even when reviewing one step has temporarily split a route.
    public struct AccessReview: Identifiable, Sendable {
        public let investigation: Investigation
        public let recordIDs: [String]
        public var id: UUID { investigation.id }
        public var message: String {
            "Please review the missing access details for \(investigation.reference) \(recordIDs.joined(separator: ", ")). Use the existing evidence, record only the access it supports and flag anything still uncertain. Tell me which routes change and why."
        }
    }
    public let reviewRequests: [AccessReview]
    public var accessReview: [String] {
        reviewRequests.flatMap { review in review.recordIDs.map { "\(review.investigation.reference) \($0)" } }
    }
    /// Open before mitigated, then by risk, the worst impact, the verified, and the shortest.
    public let threats: [Threat]
    /// The assets on some way from an entry point to a target, in columns by the most links between them and an entry
    /// point, so that links point right, targets last; each column by name.
    public let columns: [[Node]]

    public init(cases: [(Investigation, CaseRecord)]) {
        let identity = AssetIdentity(cases)
        var names: [String: (CaseRecord.Entity, Date)] = [:], marks: [String: [MarkRecord]] = [:]
        var positions: [String: (asset: String, access: CaseRecord.Access?)] = [:]
        func position(_ asset: String, _ access: CaseRecord.Access?) -> String {
            let id = access.map { $0.rawValue + "|" + asset } ?? asset
            positions[id] = (asset, access)
            return id
        }
        var appearances: [String: [Appearance]] = [:], controls: [String: [ControlRecord]] = [:], ends: [String: (String, String)] = [:]
        for (investigation, record) in cases {
            let entities = Dictionary(record.activeEntities.map { ($0.id, $0) }) { first, _ in first }
            func key(_ entity: CaseRecord.Entity) -> String {
                identity.key(investigation.id, entity.id) ?? AssetIdentity.key(entity.kind, entity.name)
            }
            for entity in entities.values {
                let key = key(entity)
                if names[key].map({ entity.lastSeen > $0.1 }) ?? true { names[key] = (entity, entity.lastSeen) }
            }
            for mark in record.marks {
                guard let entity = entities[mark.entity] else { continue }
                let asset = key(entity)
                _ = position(asset, mark.access)
                marks[asset, default: []].append(MarkRecord(investigation: investigation, mark: mark))
            }
            func cited(_ ids: [String]) -> [CaseRecord.Evidence] { record.evidence.filter { ids.contains($0.id) } }
            for link in record.activeLinks {
                guard let from = entities[link.from], let to = entities[link.to] else { continue }
                let (source, target) = (key(from), key(to))
                guard source != target else { continue }
                let id = source + "→" + target
                ends[id] = (source, target)
                appearances[id, default: []].append(Appearance(investigation: investigation, link: link, evidence: cited(link.citations)))
                controls[id, default: []] += link.controls.map { ControlRecord(investigation: investigation, control: $0, evidence: cited($0.evidence)) }
            }
        }
        // Keep approvals and assessments together by asset pair. Only the latest assessment
        // supplies the capabilities, so revising a step never leaves a second route behind.
        let connections = ends.map { id, ends in
            let ordered = appearances[id]!.sorted {
                ($0.link.assessedAt ?? $0.link.recordedAt) < ($1.link.assessedAt ?? $1.link.recordedAt)
            }
            let latest = ordered.last!.link
            return Connection(from: position(ends.0, latest.requires), to: position(ends.1, latest.grants), appearances: ordered,
                              controls: controls[id]!.sorted { $0.control.recordedAt < $1.control.recordedAt })
        }.sorted { $0.id < $1.id }
        let placed = Set(positions.values.map(\.asset))
        for id in names.keys where !placed.contains(id) { _ = position(id, nil) }
        var review: [Investigation: Set<String>] = [:]
        for connection in connections where connection.latest.requires == nil || connection.latest.grants == nil {
            let last = connection.appearances.last!
            review[last.investigation, default: []].insert(last.link.id)
        }
        let orderedMarks = marks.mapValues { $0.sorted { $0.mark.recordedAt < $1.mark.recordedAt } }
        var nodes: [String: Node] = [:]
        for (id, point) in positions {
            guard let entity = names[point.asset]?.0 else { continue }
            let current = Self.currentMarks(orderedMarks[point.asset] ?? [], access: point.access)
            if point.access == nil {
                for record in [current.entry, current.target].compactMap({ $0 }) {
                    review[record.investigation, default: []].insert(record.mark.id)
                }
            }
            nodes[id] = Node(id: id, assetID: point.asset, access: point.access, kind: entity.kind, name: entity.name,
                             entry: current.entry, target: current.target)
        }
        self.reviewRequests = review.map { AccessReview(investigation: $0.key, recordIDs: $0.value.sorted()) }
            .sorted { $0.investigation.number < $1.investigation.number }
        self.nodes = nodes
        self.connections = connections

        let entries = nodes.values.filter(\.isEntryPoint).sorted { $0.name < $1.name }
        let targets = nodes.values.filter { $0.impact != nil }.sorted { $0.name < $1.name }
        let open = connections.filter { !$0.isBlocked }
        var threats: [Threat] = []
        for entry in entries {
            let routes = Self.routes(from: entry, over: open)
            let supported = Self.routes(from: entry, over: open, confidenceFirst: true)
            let all = Self.paths(from: entry.id, over: connections)
            for target in targets where target.id != entry.id {
                if let path = routes[target.id] {
                    var threat = Threat(entry: entry, target: target, path: path, isOpen: true)
                    if let other = supported[target.id], other.allSatisfy({ $0.confidence.rank > threat.confidence.rank }) {
                        threat.strongestPath = other
                    }
                    threats.append(threat)
                } else if let path = all[target.id] {
                    threats.append(Threat(entry: entry, target: target, path: path, isOpen: false))
                }
            }
        }
        self.threats = threats.sorted {
            if $0.isOpen != $1.isOpen { return $0.isOpen }
            if $0.risk != $1.risk { return $0.risk > $1.risk }
            if $0.impact != $1.impact { return $0.impact > $1.impact }
            if $0.confidence != $1.confidence { return $0.confidence.rank > $1.confidence.rank }
            if $0.path.count != $1.path.count { return $0.path.count < $1.path.count }
            return $0.id < $1.id
        }
        keyConnections = Self.mitigations(for: self.threats, over: open)
        columns = Self.columns(nodes: nodes, connections: connections, entries: Set(entries.map(\.id)), targets: Set(targets.map(\.id)))
    }

    /// Filters the ranked list by the assets and Investigations shown for each threat, keeping the full graph intact.
    public func shown(status: Status = .all, minimumImpact: Investigation.Severity? = nil, search: String = "") -> [Threat] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return threats.filter { threat in
            if status == .open && !threat.isOpen { return false }
            if status == .mitigated && threat.isOpen { return false }
            if let minimumImpact, threat.impact < minimumImpact { return false }
            guard !query.isEmpty else { return true }

            var fields = [threat.entry.displayName, threat.target.displayName]
            func include(_ investigation: Investigation) {
                fields.append(investigation.reference)
                fields.append(investigation.title)
            }
            if let entry = threat.entry.entry { include(entry.investigation) }
            if let target = threat.target.target { include(target.investigation) }
            for link in threat.path {
                if let node = nodes[link.to] { fields.append(node.displayName) }
                for appearance in link.appearances { include(appearance.investigation) }
                for control in link.controls { include(control.investigation) }
            }
            return SearchQuery.matches(query, fields)
        }
    }

    /// What agents recorded on a threat, to ask them about: its entry point, each step and control along the ways shown, then its target.
    public func questions(about threat: Threat) -> [CaseQuestion] {
        func name(_ id: String) -> String { nodes[id]?.name ?? id }
        func mark(_ record: MarkRecord?, _ role: String) -> CaseQuestion? {
            record.flatMap { CaseQuestion($0.investigation, $0.mark.id, by: $0.mark.recordedBy, "\(role): \($0.mark.why)") }
        }
        let steps = (threat.path + (threat.strongestPath ?? [])).flatMap { connection -> [CaseQuestion?] in
            let step = "\(name(connection.from)) → \(name(connection.to))"
            return connection.appearances.reversed().map { appearance in
                CaseQuestion(appearance.investigation, appearance.link.id, by: appearance.link.recordedBy,
                             appearance.link.how.isEmpty ? step : "\(step): \(appearance.link.how)")
            } + connection.controls.map { CaseQuestion($0.investigation, $0.control.id, by: $0.control.recordedBy, "Control on \(step): \($0.control.description)") }
        }
        return CaseQuestion.unique([mark(threat.entry.entry, "Entry point \(threat.entry.displayName)")] + steps
                                   + [mark(threat.target.target, "\(threat.impact.title) target \(threat.target.displayName)")])
    }

    /// The threats an Investigation recorded a part of: an end it marked, or a link or control on the way shown.
    public func threats(of investigation: UUID) -> [Threat] {
        threats.filter { threat in
            [threat.entry.entry, threat.target.target].contains { $0?.investigation.id == investigation }
                || threat.path.contains { link in
                    link.appearances.contains { $0.investigation.id == investigation } || link.controls.contains { $0.investigation.id == investigation }
                }
        }
    }

    /// The threats shown, as a flow from their entry points on the left to their targets on the right: a band for each
    /// link on one of their ways, as wide as the threats through it. Nothing else is drawn, so a link no threat uses
    /// is left out, and filtering the list reshapes the flow.
    public struct Flow: Sendable {
        public struct Band: Identifiable, Sendable {
            public let connection: Connection
            /// The threats whose way uses it, in list order.
            public let threats: [Threat]
            public var id: String { connection.id }
            /// The worst risk among the open threats through it; nil when every one of them is mitigated.
            public var risk: Investigation.Severity? { threats.filter(\.isOpen).map(\.risk).max() }
        }

        /// Entry points first and targets last, each column top to bottom in the order that crosses the fewest bands.
        public let columns: [[Node]]
        public let bands: [Band]
        private let place: [String: (column: Int, row: Int)]

        public init(_ threats: [Threat], in model: ThreatModel) {
            var through: [String: [Threat]] = [:], links: [String: Connection] = [:], order: [String] = []
            for threat in threats {
                for link in threat.path {
                    if links[link.id] == nil { order.append(link.id) }
                    links[link.id] = link
                    through[link.id, default: []].append(threat)
                }
            }
            let bands = order.map { Band(connection: links[$0]!, threats: through[$0]!) }
            var columns = ThreatModel.columns(nodes: model.nodes, connections: bands.map(\.connection),
                                              entries: Set(threats.map(\.entry.id)), targets: Set(threats.map(\.target.id)))
            // Sweep right then left a few times, each column sorted by where its bands lead from or to, weighted by
            // their width: the usual way to untangle a layered drawing.
            func positions() -> [String: Double] {
                var result: [String: Double] = [:]
                for column in columns {
                    for (row, node) in column.enumerated() { result[node.id] = (Double(row) + 0.5) / Double(column.count) }
                }
                return result
            }
            for sweep in 0..<4 where columns.count > 1 {
                let rightward = sweep.isMultiple(of: 2)
                for index in rightward ? Array(1..<columns.count) : Array((0..<columns.count - 1).reversed()) {
                    let position = positions()
                    let keys = columns[index].map { node -> Double in
                        let neighbours = bands.filter { rightward ? $0.connection.to == node.id : $0.connection.from == node.id }
                        let weight = neighbours.reduce(0) { $0 + $1.threats.count }
                        guard weight > 0 else { return position[node.id]! }
                        return neighbours.reduce(0.0) {
                            $0 + position[rightward ? $1.connection.from : $1.connection.to]! * Double($1.threats.count)
                        } / Double(weight)
                    }
                    columns[index] = columns[index].indices.sorted { (keys[$0], $0) < (keys[$1], $1) }.map { columns[index][$0] }
                }
            }
            var place: [String: (column: Int, row: Int)] = [:]
            for (column, nodes) in columns.enumerated() {
                for (row, node) in nodes.enumerated() { place[node.id] = (column, row) }
            }
            self.columns = columns
            self.bands = bands
            self.place = place
        }

        /// As many threats as the most that arrive at it or leave it.
        public func load(_ id: String) -> Int {
            max(incoming(id).reduce(0) { $0 + $1.threats.count }, outgoing(id).reduce(0) { $0 + $1.threats.count })
        }

        /// The bands leaving it, top to bottom by where they go.
        public func outgoing(_ id: String) -> [Band] {
            bands.filter { $0.connection.from == id }.sorted { rank($0.connection.to) < rank($1.connection.to) }
        }

        /// The bands arriving at it, top to bottom by where they come from.
        public func incoming(_ id: String) -> [Band] {
            bands.filter { $0.connection.to == id }.sorted { rank($0.connection.from) < rank($1.connection.from) }
        }

        private func rank(_ id: String) -> Int { place[id].map { $0.column * 100_000 + $0.row } ?? .max }
    }

    public struct Mitigation: Sendable {
        public let connection: Connection
        /// Open threats using this connection, in list order, including those with another route.
        public let affected: [Threat]
        public let threats: Int
        public var remaining: Int { affected.count - threats }
        /// Sum of ordinal risk levels removed (low 1 through critical 4, closed 0).
        public let reduction: Int
    }
    public let keyConnections: [Mitigation]

    /// Removing a link outside the selected paths cannot lower any pair's maximum risk.
    /// For each candidate, reassess only the affected pairs, including any alternative routes.
    private static func mitigations(for threats: [Threat], over open: [Connection]) -> [Mitigation] {
        var affected: [String: [Threat]] = [:]
        for threat in threats where threat.isOpen {
            for link in threat.path { affected[link.id, default: []].append(threat) }
        }
        func points(_ risk: Investigation.Severity) -> Int { Investigation.Severity.allCases.firstIndex(of: risk)! + 1 }
        var result: [Mitigation] = []
        for link in open {
            guard let pairs = affected[link.id] else { continue }
            let others = open.filter { $0.id != link.id }
            var closed = 0, reduction = 0
            for group in Dictionary(grouping: pairs, by: { $0.entry.id }).values {
                let routes = routes(from: group[0].entry, over: others)
                for pair in group {
                    reduction += points(pair.risk)
                    if let path = routes[pair.target.id] {
                        let alternative = Threat(entry: pair.entry, target: pair.target, path: path, isOpen: true)
                        reduction -= points(alternative.risk)
                    } else { closed += 1 }
                }
            }
            if reduction > 0 {
                result.append(Mitigation(connection: link, affected: pairs, threats: closed, reduction: reduction))
            }
        }
        return result.sorted { (-$0.reduction, -$0.threats, $0.connection.id) < (-$1.reduction, -$1.threats, $1.connection.id) }
    }

    /// Try the highest attainable thresholds first. At equal likelihood and confidence the
    /// shortest path wins. Each traversal finds all destinations and handles cycles.
    private static func routes(from entry: Node, over open: [Connection], confidenceFirst: Bool = false) -> [String: [Connection]] {
        let exposure = entry.entry?.mark.exposure?.rank ?? 0
        var thresholds: [(likelihood: Int, confidence: Int)] = []
        // Only levels present in the graph can change reachability.
        let likelihoods = Set(open.map { min(exposure, $0.likelihood.rank) }).sorted(by: >)
        let confidences = Set(open.map { $0.confidence.rank }).sorted(by: >)
        for likelihood in likelihoods {
            for confidence in confidences { thresholds.append((likelihood, confidence)) }
        }
        if confidenceFirst { thresholds.sort { $0.confidence > $1.confidence } }
        var result: [String: [Connection]] = [:]
        for limit in thresholds {
            let eligible = open.filter { $0.likelihood.rank >= limit.likelihood && $0.confidence.rank >= limit.confidence }
            result.merge(paths(from: entry.id, over: eligible)) { first, _ in first }
        }
        return result
    }

    private static func paths(from start: String, over connections: [Connection]) -> [String: [Connection]] {
        let outgoing = Dictionary(grouping: connections, by: \.from)
        var paths: [String: [Connection]] = [start: []], queue = [start], index = 0
        while index < queue.count {
            let node = queue[index]
            index += 1
            for next in outgoing[node] ?? [] where paths[next.to] == nil {
                paths[next.to] = paths[node]! + [next]
                queue.append(next.to)
            }
        }
        return paths
    }

    fileprivate static func columns(nodes: [String: Node], connections: [Connection], entries: Set<String>, targets: Set<String>) -> [[Node]] {
        func reached(from starts: Set<String>, along next: [String: [String]]) -> Set<String> {
            var seen = starts, queue = Array(starts)
            while let node = queue.popLast() {
                for following in next[node] ?? [] where seen.insert(following).inserted { queue.append(following) }
            }
            return seen
        }
        let ways = reached(from: entries, along: Dictionary(grouping: connections, by: \.from).mapValues { $0.map(\.to) })
            .intersection(reached(from: targets, along: Dictionary(grouping: connections, by: \.to).mapValues { $0.map(\.from) }))
        // Only what a drawn link touches: an asset marked both entry point and target is on no way by itself.
        let shown = Set(connections.filter { ways.contains($0.from) && ways.contains($0.to) }.flatMap { [$0.from, $0.to] })
        guard !shown.isEmpty else { return [] }
        // The longest way from an entry point, so that links point right; a loop stops growing at the number of assets.
        let inner = connections.filter { shown.contains($0.from) && shown.contains($0.to) }
        var column = Dictionary(entries.intersection(shown).map { ($0, 0) }) { first, _ in first }
        for _ in 0..<shown.count {
            var changed = false
            for connection in inner {
                guard let from = column[connection.from], from + 1 > column[connection.to] ?? -1, from + 1 < shown.count else { continue }
                column[connection.to] = from + 1
                changed = true
            }
            if !changed { break }
        }
        let last = shown.subtracting(targets).compactMap { column[$0] }.max().map { $0 + 1 } ?? 0
        var columns = Array(repeating: [Node](), count: last + 1)
        for id in shown {
            guard let node = nodes[id], let index = column[id] else { continue }
            columns[targets.contains(id) && !entries.contains(id) ? last : index].append(node)
        }
        return columns.filter { !$0.isEmpty }.map { $0.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending } }
    }

    /// The asset already in Assets that `name` most likely means, when it is not that asset itself: the same name as
    /// another kind, or the same name once case, spacing and anything in brackets are set aside, or the name in
    /// another's brackets, as GKE is in Google Kubernetes Engine (GKE). Nil when nothing is close.
    public static func similarAsset(kind: CaseRecord.Entity.Kind, name: String, in assets: [Asset]) -> Asset? {
        func plain(_ text: String) -> String {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        func forms(_ text: String) -> Set<String> {
            var forms: Set<String> = [plain(text)]
            if let open = text.firstIndex(of: "("), let close = text[open...].firstIndex(of: ")") {
                forms.insert(plain(String(text[..<open])))
                forms.insert(plain(String(text[text.index(after: open)..<close])))
            }
            return forms.subtracting([""])
        }
        let key = AssetIdentity.key(kind, name), wanted = forms(name)
        guard !assets.contains(where: { $0.id == key }) else { return nil }
        return assets.first { !forms($0.name).isDisjoint(with: wanted) }
    }
}
