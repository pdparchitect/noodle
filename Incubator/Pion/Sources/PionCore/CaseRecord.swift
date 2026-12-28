// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Who wrote something into a case: an agent or the champion.
public enum CaseActor: Codable, Hashable, Sendable {
    case agent(UUID)
    case champion(String)

    private enum CodingKeys: String, CodingKey { case agent, champion }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try container.decodeIfPresent(UUID.self, forKey: .agent) { self = .agent(id) }
        else { self = .champion(try container.decode(String.self, forKey: .champion)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .agent(let id): try container.encode(id, forKey: .agent)
        case .champion(let name): try container.encode(name, forKey: .champion)
        }
    }
}

/// A record an agent wrote into a case, to ask that agent about from Threats or Assets. The question goes to the agent's
/// direct conversation with the record as an annotation, which names the Investigation's conversation for the agent to
/// read the case there again.
public struct CaseQuestion: Identifiable, Hashable, Sendable {
    public let investigation: Investigation
    /// Such as L-3, in that Investigation.
    public let recordID: String
    public let agentID: UUID
    /// What the record says.
    public let summary: String
    public var id: String { investigation.id.uuidString + "|" + recordID }

    /// What the message to the agent starts as.
    public static let question = "What else do you know about it, and what is it based on?"

    /// The file the annotation quotes: where the record is, so the agent can read the case again.
    public var record: String {
        "\(recordID), which you recorded in \(investigation.reference) \(investigation.title) (conversation \(investigation.id.uuidString)):\n\(summary)\n"
    }

    /// Nil for what the champion recorded: there is no agent to ask.
    init?(_ investigation: Investigation, _ recordID: String, by actor: CaseActor, _ summary: String) {
        guard case .agent(let agentID) = actor else { return nil }
        (self.investigation, self.recordID, self.agentID, self.summary) = (investigation, recordID, agentID, summary)
    }

    /// Each record once, in the order first given.
    static func unique(_ questions: [CaseQuestion?]) -> [CaseQuestion] {
        var seen = Set<String>()
        return questions.compactMap { $0 }.filter { seen.insert($0.id).inserted }
    }
}

/// The structured part of an Investigation, written by its agents through the case tool and
/// shown beside the transcript. Every item cites who recorded it and when.
public struct CaseRecord: Codable, Equatable, Sendable {
    public struct Entity: Codable, Identifiable, Hashable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable {
            case host, identity, service, indicator, other
            public var title: String { rawValue.capitalized }
            public var symbol: String {
                switch self {
                case .host: "desktopcomputer"
                case .identity: "person.crop.square"
                case .service: "server.rack"
                case .indicator: "scope"
                case .other: "circle.dashed"
                }
            }
        }
        public let id: String
        public var kind: Kind
        public var name: String
        public var detail: String?
        /// Identifiers and observed addresses. AssetIdentity decides which values join records across Investigations.
        public var identifiers: [String]
        public var firstSeen: Date
        public var lastSeen: Date
        public let recordedBy: CaseActor
        /// When the champion approved removing it. It stays in the record for the audit log, and is shown nowhere else.
        public var removedAt: Date?
    }

    public struct Evidence: Codable, Identifiable, Hashable, Sendable {
        public let id: String
        public var source: String
        /// The query or method used, so someone else can collect it again.
        public var method: String
        public var result: String
        public let collectedAt: Date
        public let recordedBy: CaseActor
    }

    public struct Finding: Codable, Identifiable, Hashable, Sendable {
        public enum Confidence: String, Codable, CaseIterable, Sendable {
            case low, medium, high
            public var title: String { rawValue.capitalized }
        }
        public let id: String
        public var claim: String
        public var evidence: [String]
        public var confidence: Confidence
        public var entities: [String]
        public let recordedAt: Date
        public let recordedBy: CaseActor
    }

    /// Capabilities on the named asset. None implies another, including admin.
    public enum Access: String, Codable, CaseIterable, Sendable {
        case connect, use, read, write, execute, admin
    }

    /// That one entity of this case can reach or act on another: the threat model's paths are made of these.
    public struct Link: Codable, Identifiable, Hashable, Sendable {
        public enum Confidence: String, Codable, CaseIterable, Sendable {
            case assumed, inferred, verified
            public var title: String { rawValue.capitalized }
            var rank: Int { Self.allCases.firstIndex(of: self)! }
        }

        /// Feasibility given access to the start of this link. Independent of the quality of the evidence.
        public enum Likelihood: String, Codable, CaseIterable, Sendable {
            case unlikely, possible, likely, veryLikely = "very-likely"
            public var title: String { self == .veryLikely ? "Very likely" : rawValue.capitalized }
            var rank: Int { Self.allCases.firstIndex(of: self)! }

            public func risk(impact: Investigation.Severity) -> Investigation.Severity {
                // Columns are low, medium, high, critical.
                let row: [Investigation.Severity] = switch self {
                case .unlikely: [.low, .low, .medium, .medium]
                case .possible: [.low, .medium, .high, .high]
                case .likely: [.medium, .medium, .high, .critical]
                case .veryLikely: [.medium, .high, .critical, .critical]
                }
                return row[Investigation.Severity.allCases.firstIndex(of: impact)!]
            }
        }

        public var requires: Access?
        public var grants: Access?
        /// Older cases promoted any citation to verified. Keep the original record and flag it for review.
        public var confidence: Confidence?
        public var likelihood: Likelihood?
        public var assumptions: String?
        public var assessedAt: Date?
        /// Older citations stay on the record, but only these support the current claim.
        public var assessmentEvidence: [String]?
        public var citations: [String] { assessmentEvidence ?? evidence }
        public var needsReview: Bool { confidence == nil || likelihood == nil || requires == nil || grants == nil }
        public var accessSummary: String {
            guard let requires, let grants else { return "Access needs review" }
            return "Requires \(requires.rawValue) · Grants \(grants.rawValue)"
        }
        public var assessment: Confidence { confidence ?? (evidence.isEmpty ? .assumed : .inferred) }
        public var summary: String {
            var parts = [assessmentTitle, accessSummary]
            if let assumptions { parts.append("Assumptions: \(assumptions)") }
            if !citations.isEmpty { parts.append("Evidence: \(citations.joined(separator: ", "))") }
            return parts.joined(separator: " · ")
        }
        public var assessmentTitle: String {
            let detail = likelihood.map { $0.title.lowercased() } ?? "needs review"
            return "\(assessment.title) · \(detail)"
        }

        public let id: String
        /// The entities' IDs, such as E-3 → E-7.
        public let from: String
        public let to: String
        public var how: String
        /// All citations, including partial evidence and earlier assessments.
        public var evidence: [String]
        /// What stops it, each recorded only once the champion approved it.
        public var controls: [Control]
        public let recordedAt: Date
        /// When evidence last showed it works; a control recorded after this blocks it.
        public var verifiedAt: Date?
        public let recordedBy: CaseActor
        /// When the champion approved removing it, as for an entity: it was never there.
        public var removedAt: Date?
    }

    /// What stops a link being used, on the evidence that it is in place.
    public struct Control: Codable, Identifiable, Hashable, Sendable {
        public let id: String
        public var description: String
        public var evidence: [String]
        public let recordedAt: Date
        public let recordedBy: CaseActor
    }

    /// That an entity of this case is, or is no longer, where an attacker could start, or what they would be after and
    /// how bad losing it would be. The latest entry and the latest lead decision on impact apply independently.
    public struct Mark: Codable, Identifiable, Hashable, Sendable {
        /// A target's impact, or none when the asset is not one.
        public enum Target: String, Codable, CaseIterable, Sendable {
            case none, low, medium, high, critical
            public var impact: Investigation.Severity? { Investigation.Severity(rawValue: rawValue) }
        }
        /// What an attacker needs to start at an entry point, the most exposed first.
        public enum Exposure: String, Codable, CaseIterable, Sendable {
            case anyone, credentials, credentialsAndMFA = "credentials-and-mfa", inside
            public var title: String {
                switch self {
                case .anyone: "Anyone"
                case .credentials: "With Credentials"
                case .credentialsAndMFA: "With Credentials and MFA"
                case .inside: "From Inside"
                }
            }
            /// Anyone 3 to inside 0.
            public var rank: Int { Self.allCases.count - 1 - Self.allCases.firstIndex(of: self)! }
        }
        public let id: String
        /// The entity's ID, such as E-3.
        public let entity: String
        /// Nil when the mark says nothing about it.
        public let entryPoint: Bool?
        /// How exposed it is, when it is an entry point.
        public let exposure: Exposure?
        public let access: Access?
        public let target: Target?
        /// Before proposals existed all recorded impacts counted as decisions.
        public var proposed: Bool?
        public let why: String
        public let recordedAt: Date
        public let recordedBy: CaseActor
    }

    public var entities: [Entity] = []
    public var evidence: [Evidence] = []
    public var findings: [Finding] = []
    public var links: [Link] = []
    /// Oldest first; never changed, only added to.
    public var marks: [Mark] = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case entities, evidence, findings, links, marks }

    // Cases written before links and marks were recorded have none.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        entities = try values.decode([Entity].self, forKey: .entities)
        evidence = try values.decode([Evidence].self, forKey: .evidence)
        findings = try values.decode([Finding].self, forKey: .findings)
        links = try values.decodeIfPresent([Link].self, forKey: .links) ?? []
        marks = try values.decodeIfPresent([Mark].self, forKey: .marks) ?? []
    }

    /// The entities not removed: what the inspector, Assets and agents see.
    public var activeEntities: [Entity] { entities.filter { $0.removedAt == nil } }

    /// The links not removed, between entities not removed.
    public var activeLinks: [Link] {
        let active = Set(activeEntities.map(\.id))
        return links.filter { $0.removedAt == nil && active.contains($0.from) && active.contains($0.to) }
    }

    /// The next identifier with `prefix`, such as V-4 after V-3. Identifiers are never reused.
    static func nextID(_ prefix: String, after existing: [String]) -> String {
        let numbers = existing.compactMap { $0.hasPrefix(prefix + "-") ? Int($0.dropFirst(prefix.count + 1)) : nil }
        return "\(prefix)-\((numbers.max() ?? 0) + 1)"
    }

    /// Records an entity, or refreshes when it was last seen if one of that kind and name is already there.
    @discardableResult
    public mutating func record(entity kind: Entity.Kind, name: String, detail: String?, identifiers: [String] = [], by actor: CaseActor,
                                at now: Date) -> Entity {
        let identifiers = identifiers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if let index = entities.firstIndex(where: { $0.kind == kind && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            entities[index].lastSeen = now
            entities[index].removedAt = nil
            if let detail, !detail.isEmpty { entities[index].detail = detail }
            for identifier in identifiers where !entities[index].identifiers.contains(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) {
                entities[index].identifiers.append(identifier)
            }
            return entities[index]
        }
        var unique: [String] = []
        for identifier in identifiers where !unique.contains(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) { unique.append(identifier) }
        let entity = Entity(id: Self.nextID("E", after: entities.map(\.id)), kind: kind, name: name,
                            detail: detail?.isEmpty == true ? nil : detail, identifiers: unique, firstSeen: now, lastSeen: now, recordedBy: actor)
        entities.append(entity)
        return entity
    }

    /// Marks an entity removed, by its ID such as E-8; recording it again brings it back.
    public mutating func remove(entity id: String, at now: Date) throws -> Entity {
        guard let index = entities.firstIndex(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame && $0.removedAt == nil }) else {
            throw CaseError("There is no entity \(id) to remove.")
        }
        entities[index].removedAt = now
        return entities[index]
    }

    @discardableResult
    public mutating func record(evidenceFrom source: String, method: String, result: String, by actor: CaseActor, at now: Date) -> Evidence {
        let item = Evidence(id: Self.nextID("V", after: evidence.map(\.id)), source: source, method: method, result: result,
                            collectedAt: now, recordedBy: actor)
        evidence.append(item)
        return item
    }

    /// Records that one entity reaches another, or adds to that link when these two are already linked: its evidence,
    /// and a new description when given. Both are entity IDs of this case, such as E-3; only an explicit assessment verifies it. How
    /// may be left out when another Investigation already said it.
    @discardableResult
    public mutating func record(link from: String, to: String, how: String, evidence cited: [String],
                                confidence: Link.Confidence? = nil, likelihood: Link.Likelihood? = nil, assumptions: String = "",
                                requires: Access? = nil, grants: Access? = nil,
                                by actor: CaseActor, at now: Date) throws -> Link {
        guard (requires == nil) == (grants == nil) else { throw CaseError("Give both the required and granted access.") }
        let active = activeEntities
        func entity(_ typed: String) throws -> Entity {
            guard let entity = active.first(where: { $0.id.caseInsensitiveCompare(typed.trimmingCharacters(in: .whitespaces)) == .orderedSame }) else {
                throw CaseError("There is no entity \(typed) in this case. Record it with the entity tool first.")
            }
            return entity
        }
        let (source, target) = (try entity(from), try entity(to))
        guard source.id != target.id else { throw CaseError("A link joins two different entities.") }
        let cited = try known(cited)
        let how = how.trimmingCharacters(in: .whitespacesAndNewlines)
        let assumptions = assumptions.trimmingCharacters(in: .whitespacesAndNewlines)
        if let confidence {
            guard likelihood != nil else { throw CaseError("Give the likelihood of this step.") }
            guard confidence == .assumed || !cited.isEmpty else { throw CaseError("Inferred and verified links need supporting evidence.") }
            guard confidence != .verified || assumptions.isEmpty else { throw CaseError("A link with outstanding assumptions cannot be verified.") }
            guard confidence != .assumed || !assumptions.isEmpty else { throw CaseError("Say what you are assuming about this step.") }
        }
        // Repeating an old citation after a control cannot undo it. Use the observation date.
        let observed = confidence == .verified ? evidence.filter { cited.contains($0.id) }.map(\.collectedAt).max() : nil
        let index = links.firstIndex { $0.from == source.id && $0.to == target.id && $0.removedAt == nil }
        var link = index.map { links[$0] } ?? Link(id: Self.nextID("L", after: links.map(\.id)), from: source.id, to: target.id,
                                                   how: how, evidence: [], controls: [], recordedAt: now, recordedBy: actor)
        link.evidence += cited.filter { !link.evidence.contains($0) }
        if !how.isEmpty { link.how = how }
        link.assessedAt = now
        link.assessmentEvidence = cited
        // An older automatic verification has no authority. Once directly disproven,
        // a control stays superseded even if a subsequent assessment is uncertain.
        if link.confidence == nil { link.verifiedAt = nil }
        if let observed { link.verifiedAt = max(link.verifiedAt ?? observed, observed) }
        link.requires = requires
        link.grants = grants
        link.confidence = confidence
        link.likelihood = likelihood
        link.assumptions = assumptions.isEmpty ? nil : assumptions
        if let index { links[index] = link } else { links.append(link) }
        return link
    }

    /// Records a control on a link, by its ID such as L-2, on the evidence that it is in place. The case tool holds it
    /// for the champion's approval first.
    @discardableResult
    public mutating func record(control description: String, on link: String, evidence cited: [String], by actor: CaseActor,
                                at now: Date) throws -> Control {
        guard let index = links.firstIndex(where: { $0.id.caseInsensitiveCompare(link) == .orderedSame && $0.removedAt == nil }) else {
            throw CaseError("There is no link \(link) in this case. Record it with the link tool first.")
        }
        let cited = try known(cited)
        guard !cited.isEmpty else { throw CaseError("A control cites the evidence that it is in place.") }
        let control = Control(id: Self.nextID("C", after: links.flatMap(\.controls).map(\.id)), description: description,
                              evidence: cited, recordedAt: now, recordedBy: actor)
        links[index].controls.append(control)
        return control
    }

    /// Marks an entity of this case, by its ID such as E-3, as an entry point or not, a target with an impact or none, or
    /// both, saying why.
    @discardableResult
    public mutating func record(mark entityID: String, entryPoint: Bool?, exposure: Mark.Exposure?, target: Mark.Target?, why: String, proposed: Bool = false,
                                access: Access? = nil, by actor: CaseActor, at now: Date) throws -> Mark {
        guard let entity = activeEntities.first(where: { $0.id.caseInsensitiveCompare(entityID.trimmingCharacters(in: .whitespaces)) == .orderedSame }) else {
            throw CaseError("There is no entity \(entityID) in this case. Record it with the entity tool first.")
        }
        guard entryPoint != nil || target != nil else { throw CaseError("Say whether it is an entry point, a target, or both.") }
        guard entryPoint != true || exposure != nil else {
            throw CaseError("Say how exposed the entry point is: anyone, credentials, credentials-and-mfa or inside.")
        }
        let why = why.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !why.isEmpty else { throw CaseError("Say why, in a sentence.") }
        let mark = Mark(id: Self.nextID("M", after: marks.map(\.id)), entity: entity.id, entryPoint: entryPoint,
                        exposure: entryPoint == true ? exposure : nil, access: access, target: target, proposed: proposed ? true : nil, why: why,
                        recordedAt: now, recordedBy: actor)
        marks.append(mark)
        return mark
    }

    /// Marks a link removed, by its ID such as L-2, when it turned out not to exist.
    public mutating func remove(link id: String, at now: Date) throws -> Link {
        guard let index = links.firstIndex(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame && $0.removedAt == nil }) else {
            throw CaseError("There is no link \(id) to remove.")
        }
        links[index].removedAt = now
        return links[index]
    }

    /// Evidence IDs as recorded, refusing any this case does not have.
    private func known(_ cited: [String]) throws -> [String] {
        let known = Set(evidence.map { $0.id.uppercased() })
        let cited = cited.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty }
        if let missing = cited.first(where: { !known.contains($0) }) {
            throw CaseError("There is no evidence \(missing) in this case. Record it with the evidence tool first.")
        }
        return cited
    }

    /// Unknown evidence is refused: a finding stands on what was collected, never on a reference to nothing.
    @discardableResult
    public mutating func record(finding claim: String, evidence cited: [String], confidence: Finding.Confidence,
                                entities named: [String], by actor: CaseActor, at now: Date) throws -> Finding {
        let known = Set(evidence.map { $0.id.uppercased() })
        let cited = cited.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty }
        if let missing = cited.first(where: { !known.contains($0) }) {
            throw CaseError("There is no evidence \(missing) in this case. Record it with the evidence tool first.")
        }
        let finding = Finding(id: Self.nextID("F", after: findings.map(\.id)), claim: claim, evidence: cited,
                              confidence: confidence, entities: named, recordedAt: now, recordedBy: actor)
        findings.append(finding)
        return finding
    }
}

public struct CaseError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension CaseRecord.Entity {
    // Entities recorded before identifiers were have none.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        kind = try values.decode(Kind.self, forKey: .kind)
        name = try values.decode(String.self, forKey: .name)
        detail = try values.decodeIfPresent(String.self, forKey: .detail)
        identifiers = try values.decodeIfPresent([String].self, forKey: .identifiers) ?? []
        firstSeen = try values.decode(Date.self, forKey: .firstSeen)
        lastSeen = try values.decode(Date.self, forKey: .lastSeen)
        recordedBy = try values.decode(CaseActor.self, forKey: .recordedBy)
        removedAt = try values.decodeIfPresent(Date.self, forKey: .removedAt)
    }
}
