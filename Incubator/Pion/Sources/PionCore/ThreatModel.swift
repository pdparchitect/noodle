import Foundation
import NoodleCore

/// The links every Investigation recorded, joined by the assets at their ends, and the threats they make: for each entry
/// point and target the Investigations marked, whether any way from one to the other is still open. Nothing here is stored; it is worked out again
/// from the cases, so it changes as soon as they do.
public struct ThreatModel: Sendable {
    /// An asset on the graph.
    public struct Node: Identifiable, Hashable, Sendable {
        public let id: String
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
        /// The newest description given.
        public var how: String { appearances.last { !$0.link.how.isEmpty }?.link.how ?? "" }
        /// When evidence last showed it works; nil while it is only assumed.
        public var verifiedAt: Date? { appearances.compactMap(\.link.verifiedAt).max() }
        public var isVerified: Bool { verifiedAt != nil }
        /// The control that blocks it: the newest, when nothing since shows the link working.
        public var blockingControl: ControlRecord? {
            guard let newest = controls.max(by: { $0.control.recordedAt < $1.control.recordedAt }) else { return nil }
            return verifiedAt.map { newest.control.recordedAt > $0 } ?? true ? newest : nil
        }
        public var isBlocked: Bool { blockingControl != nil }
    }

    /// An entry point that reaches a target. It is open while any way there is; its path is the shortest way still
    /// open, or when none is, the shortest way, with where it is blocked.
    public struct Threat: Identifiable, Hashable, Sendable {
        public let entry: Node
        public let target: Node
        public let path: [Connection]
        public let isOpen: Bool
        public var id: String { entry.id + "→" + target.id }
        public var impact: Investigation.Severity { target.impact ?? .low }
        /// How exposed its entry point is.
        public var exposure: CaseRecord.Mark.Exposure { entry.entry?.mark.exposure ?? .inside }
        /// Its impact and its exposure taken together, 0 to 6: what threats rank by.
        public var risk: Int { Investigation.Severity.allCases.firstIndex(of: impact)! + exposure.rank }
        /// Whether every link on its path has evidence.
        public var isVerified: Bool { path.allSatisfy(\.isVerified) }
    }

    public enum Status: String, Sendable { case all, open, mitigated }

    public let nodes: [String: Node]
    public let connections: [Connection]
    /// Open before mitigated, then by risk, the worst impact, the verified, and the shortest.
    public let threats: [Threat]
    /// The assets on some way from an entry point to a target, in columns by the most links between them and an entry
    /// point, so that links point right, targets last; each column by name.
    public let columns: [[Node]]

    public init(cases: [(Investigation, CaseRecord)]) {
        let identity = AssetIdentity(cases)
        var names: [String: (CaseRecord.Entity, Date)] = [:], entryMarks: [String: MarkRecord] = [:], targetMarks: [String: MarkRecord] = [:]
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
                let key = key(entity), marked = MarkRecord(investigation: investigation, mark: mark)
                if mark.entryPoint != nil, entryMarks[key].map({ mark.recordedAt >= $0.mark.recordedAt }) ?? true { entryMarks[key] = marked }
                if mark.target != nil, targetMarks[key].map({ mark.recordedAt >= $0.mark.recordedAt }) ?? true { targetMarks[key] = marked }
            }
            func cited(_ ids: [String]) -> [CaseRecord.Evidence] { record.evidence.filter { ids.contains($0.id) } }
            for link in record.activeLinks {
                guard let from = entities[link.from], let to = entities[link.to] else { continue }
                let (source, target) = (key(from), key(to))
                guard source != target else { continue }
                let id = source + "→" + target
                ends[id] = (source, target)
                appearances[id, default: []].append(Appearance(investigation: investigation, link: link, evidence: cited(link.evidence)))
                controls[id, default: []] += link.controls.map { ControlRecord(investigation: investigation, control: $0, evidence: cited($0.evidence)) }
            }
        }
        let nodes = names.map { key, newest in
            let entity = newest.0
            return Node(id: key, kind: entity.kind, name: entity.name, entry: entryMarks[key].flatMap { $0.mark.entryPoint == true ? $0 : nil },
                        target: targetMarks[key].flatMap { $0.mark.target?.impact != nil ? $0 : nil })
        }.reduce(into: [String: Node]()) { $0[$1.id] = $1 }
        let connections = ends.map { id, ends in
            Connection(from: ends.0, to: ends.1, appearances: appearances[id]!.sorted { $0.link.recordedAt < $1.link.recordedAt },
                       controls: controls[id]!.sorted { $0.control.recordedAt < $1.control.recordedAt })
        }.sorted { $0.id < $1.id }
        self.nodes = nodes
        self.connections = connections

        let entries = nodes.values.filter(\.isEntryPoint).sorted { $0.name < $1.name }
        let targets = nodes.values.filter { $0.impact != nil }.sorted { $0.name < $1.name }
        var threats: [Threat] = []
        for entry in entries {
            for target in targets where target.id != entry.id {
                if let path = Self.shortestPath(from: entry.id, to: target.id, over: connections.filter { !$0.isBlocked }) {
                    threats.append(Threat(entry: entry, target: target, path: path, isOpen: true))
                } else if let path = Self.shortestPath(from: entry.id, to: target.id, over: connections) {
                    threats.append(Threat(entry: entry, target: target, path: path, isOpen: false))
                }
            }
        }
        let impact = { (threat: Threat) in -Investigation.Severity.allCases.firstIndex(of: threat.impact)! }
        self.threats = threats.sorted {
            ($0.isOpen ? 0 : 1, -$0.risk, impact($0), $0.isVerified ? 0 : 1, $0.path.count, $0.entry.name + "→" + $0.target.name)
                < ($1.isOpen ? 0 : 1, -$1.risk, impact($1), $1.isVerified ? 0 : 1, $1.path.count, $1.entry.name + "→" + $1.target.name)
        }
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

            var fields = [threat.entry.name, threat.target.name]
            func include(_ investigation: Investigation) {
                fields.append(investigation.reference)
                fields.append(investigation.title)
            }
            if let entry = threat.entry.entry { include(entry.investigation) }
            if let target = threat.target.target { include(target.investigation) }
            for link in threat.path {
                if let node = nodes[link.to] { fields.append(node.name) }
                for appearance in link.appearances { include(appearance.investigation) }
                for control in link.controls { include(control.investigation) }
            }
            return SearchQuery.matches(query, fields)
        }
    }

    /// The links on the most open threats' paths: blocking one of these cuts the most ways in. Most first.
    public var keyConnections: [(connection: Connection, threats: Int, affected: [Threat])] {
        var affected: [String: [Threat]] = [:], order: [String] = []
        for threat in threats where threat.isOpen {
            for connection in threat.path {
                if affected[connection.id] == nil { order.append(connection.id) }
                affected[connection.id, default: []].append(threat)
            }
        }
        return order.enumerated()
            .sorted { (-affected[$0.element]!.count, $0.offset) < (-affected[$1.element]!.count, $1.offset) }
            .compactMap { _, id in connections.first { $0.id == id }.map { ($0, affected[id]!.count, affected[id]!) } }
    }

    private static func shortestPath(from start: String, to end: String, over connections: [Connection]) -> [Connection]? {
        let outgoing = Dictionary(grouping: connections, by: \.from)
        var came: [String: Connection] = [:], queue = [start], seen: Set<String> = [start]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            if node == end {
                var path: [Connection] = [], at = end
                while let step = came[at] { path.insert(step, at: 0); at = step.from }
                return path
            }
            for next in outgoing[node] ?? [] where seen.insert(next.to).inserted {
                came[next.to] = next
                queue.append(next.to)
            }
        }
        return nil
    }

    private static func columns(nodes: [String: Node], connections: [Connection], entries: Set<String>, targets: Set<String>) -> [[Node]] {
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
        return columns.filter { !$0.isEmpty }.map { $0.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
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
