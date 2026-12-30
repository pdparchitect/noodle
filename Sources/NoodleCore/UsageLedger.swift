// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// Input excludes cached tokens; reasoning is part of output and not added to the total.
public struct UsageTokens: Hashable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, reasoning: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
    }

    public var total: Int { input + output + cacheRead + cacheWrite }
    public var promptTotal: Int { input + cacheRead + cacheWrite }

    public static func + (lhs: Self, rhs: Self) -> Self {
        Self(input: lhs.input + rhs.input, output: lhs.output + rhs.output, cacheRead: lhs.cacheRead + rhs.cacheRead,
             cacheWrite: lhs.cacheWrite + rhs.cacheWrite, reasoning: lhs.reasoning + rhs.reasoning)
    }
}

/// Everything recorded for one model in one harness session.
public struct UsageTotal: Hashable, Sendable {
    public var tokens: UsageTokens
    public var costUSD: Double

    public init(tokens: UsageTokens = UsageTokens(), costUSD: Double = 0) {
        self.tokens = tokens
        self.costUSD = costUSD
    }
}

/// One model's spend for one agent. Cost is nil when the harness does not report it.
public struct UsageSample: Hashable, Sendable {
    public var date: Date
    public var agentID: UUID
    public var agentName: String
    public var harness: String
    public var model: String
    public var tokens: UsageTokens
    public var costUSD: Double?
    /// Set for harnesses whose totals carry over when a session is resumed.
    public var session: String?
    /// The person on a Hub whose bot this is, whose plan the tokens count against.
    public var owner: UUID?
    /// The login the bot ran on: one of its harness's profiles, or the default one's ID.
    public var profile: UUID?
    /// Set when this stands for a task the bot completed rather than a model call; its tokens are then none.
    public var taskID: UUID?

    public init(date: Date, agentID: UUID, agentName: String, harness: String, model: String,
                tokens: UsageTokens, costUSD: Double?, session: String? = nil, owner: UUID? = nil, profile: UUID? = nil,
                taskID: UUID? = nil) {
        self.date = date
        self.agentID = agentID
        self.agentName = agentName
        self.harness = harness
        self.model = model
        self.tokens = tokens
        self.costUSD = costUSD
        self.session = session
        self.owner = owner
        self.profile = profile
        self.taskID = taskID
    }
}

/// When a person's bot used tokens, and how many of them a plan's limit counts.
public struct UsageSpend: Hashable, Sendable {
    public var date: Date
    public var tokens: Int

    public init(date: Date, tokens: Int) {
        self.date = date
        self.tokens = tokens
    }
}

/// Samples summed per local day, agent, harness, model, owner and profile.
public struct UsageDay: Hashable, Sendable {
    public var day: Date
    public var agentID: UUID
    public var agentName: String
    public var harness: String
    public var model: String
    public var tokens: UsageTokens
    public var costUSD: Double?
    /// Whose bot it was on a Hub; nil in records from before owners were kept.
    public var owner: UUID?
    /// The login it ran on; nil in records from before profiles were kept.
    public var profile: UUID?
    /// Tasks completed; nil on days from before tasks were kept.
    public var tasks: Int?
}

/// Append-only history that outlives the agents it describes.
public final class UsageLedger: @unchecked Sendable {
    private let db: OpaquePointer
    private let lock = NSLock()

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        // The system's own form of the path: on Windows, `path` is not one SQLite can open.
        let opened = url.withUnsafeFileSystemRepresentation { path in
            path.map { sqlite3_open_v2($0, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) } ?? SQLITE_CANTOPEN
        }
        guard opened == SQLITE_OK,
              let handle else {
            let reason = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(opened)"
            if let handle { sqlite3_close(handle) }
            throw UsageLedgerError("Could not open the usage history at \(url.path): \(reason).")
        }
        db = handle
        sqlite3_busy_timeout(db, 2000)
        do {
            try execute("""
                PRAGMA journal_mode = WAL;
                CREATE TABLE IF NOT EXISTS usage (
                    time REAL NOT NULL, agent_id TEXT NOT NULL, agent_name TEXT NOT NULL,
                    harness TEXT NOT NULL, model TEXT NOT NULL,
                    input INTEGER NOT NULL, output INTEGER NOT NULL, cache_read INTEGER NOT NULL,
                    cache_write INTEGER NOT NULL, reasoning INTEGER NOT NULL, cost_usd REAL);
                CREATE INDEX IF NOT EXISTS usage_time ON usage(time);
                """)
            for column in ["session", "owner", "profile", "task"] {
                if try !withStatement("SELECT 1 FROM pragma_table_info('usage') WHERE name = '\(column)'", { sqlite3_step($0) == SQLITE_ROW }) {
                    try execute("ALTER TABLE usage ADD COLUMN \(column) TEXT")
                }
            }
            try execute("CREATE INDEX IF NOT EXISTS usage_session ON usage(session)")
            try execute("CREATE INDEX IF NOT EXISTS usage_owner ON usage(owner, time)")
            try execute("CREATE INDEX IF NOT EXISTS usage_agent ON usage(agent_id, time)")
            try execute("CREATE UNIQUE INDEX IF NOT EXISTS usage_task ON usage(task) WHERE task IS NOT NULL")
        } catch {
            sqlite3_close(db)
            throw error
        }
    }

    deinit { sqlite3_close(db) }

    /// Returns whether it was new: a task counts once, when first completed. A task counts under the model its bot last
    /// used on the same login, as harnesses name models their own way.
    @discardableResult
    public func record(_ sample: UsageSample) throws -> Bool {
        var sample = sample
        if sample.taskID != nil, let model = try lastModel(like: sample) { sample.model = model }
        return try withStatement("""
            INSERT OR IGNORE INTO usage (time, agent_id, agent_name, harness, model, input, output, cache_read, cache_write, reasoning, cost_usd, session, owner, profile, task)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """) { statement in
            sqlite3_bind_double(statement, 1, sample.date.timeIntervalSince1970)
            bind(sample.agentID.uuidString, to: statement, at: 2)
            bind(sample.agentName, to: statement, at: 3)
            bind(sample.harness, to: statement, at: 4)
            bind(sample.model, to: statement, at: 5)
            for (index, value) in [sample.tokens.input, sample.tokens.output, sample.tokens.cacheRead,
                                   sample.tokens.cacheWrite, sample.tokens.reasoning].enumerated() {
                sqlite3_bind_int64(statement, Int32(6 + index), sqlite3_int64(value))
            }
            if let cost = sample.costUSD { sqlite3_bind_double(statement, 11, cost) } else { sqlite3_bind_null(statement, 11) }
            if let session = sample.session { bind(session, to: statement, at: 12) } else { sqlite3_bind_null(statement, 12) }
            if let owner = sample.owner { bind(owner.uuidString, to: statement, at: 13) } else { sqlite3_bind_null(statement, 13) }
            if let profile = sample.profile { bind(profile.uuidString, to: statement, at: 14) } else { sqlite3_bind_null(statement, 14) }
            if let task = sample.taskID { bind(task.uuidString, to: statement, at: 15) } else { sqlite3_bind_null(statement, 15) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw UsageLedgerError("Could not save usage: \(reason).") }
            return sqlite3_changes(db) > 0
        }
    }

    private func lastModel(like sample: UsageSample) throws -> String? {
        try withStatement("""
            SELECT model FROM usage WHERE agent_id = ? AND harness = ? AND profile IS ? AND task IS NULL ORDER BY time DESC LIMIT 1
            """) { statement in
            bind(sample.agentID.uuidString, to: statement, at: 1)
            bind(sample.harness, to: statement, at: 2)
            if let profile = sample.profile { bind(profile.uuidString, to: statement, at: 3) } else { sqlite3_bind_null(statement, 3) }
            return sqlite3_step(statement) == SQLITE_ROW ? text(statement, 0) : nil
        }
    }

    /// Days are local calendar days. `to` is exclusive.
    public func days(from start: Date, to end: Date, agentID: UUID? = nil) throws -> [UsageDay] {
        // SQLite totals each quarter of an hour, which no time zone's midnight falls inside, and the day each quarter is
        // in here is worked out below: never with SQLite's 'localtime', which Windows' own SQLite does not answer.
        // The newest name per agent labels its whole history, so a rename does not split it; it is found through the
        // agent's index, once per agent.
        struct Key: Hashable { var day: Date; var agent: UUID; var harness, model: String; var owner, profile: UUID? }
        // An equality predicate lets SQLite use the agent-and-time index for a single bot.
        let agentFilter = agentID == nil ? "" : "AND agent_id = ?"
        let quarters: [(Key, UsageTokens, Double?, Int)] = try withStatement("""
            SELECT CAST(time / 900 AS INTEGER) AS quarter, agent_id, harness, model,
                   SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(reasoning), SUM(cost_usd), owner, profile, COUNT(task)
            FROM usage
            WHERE time >= ? AND time < ? \(agentFilter)
            GROUP BY quarter, agent_id, harness, model, owner, profile
            """) { statement in
            sqlite3_bind_double(statement, 1, start.timeIntervalSince1970)
            sqlite3_bind_double(statement, 2, end.timeIntervalSince1970)
            if let agentID {
                bind(agentID.uuidString, to: statement, at: 3)
            }
            var rows: [(Key, UsageTokens, Double?, Int)] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let agentID = UUID(uuidString: text(statement, 1)) else { continue }
                let quarter = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)) * 900)
                let tokens = UsageTokens(input: Int(sqlite3_column_int64(statement, 4)), output: Int(sqlite3_column_int64(statement, 5)),
                    cacheRead: Int(sqlite3_column_int64(statement, 6)), cacheWrite: Int(sqlite3_column_int64(statement, 7)),
                    reasoning: Int(sqlite3_column_int64(statement, 8)))
                let cost = sqlite3_column_type(statement, 9) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 9)
                rows.append((Key(day: Calendar.current.startOfDay(for: quarter), agent: agentID, harness: text(statement, 2),
                                 model: text(statement, 3), owner: UUID(uuidString: text(statement, 10)),
                                 profile: UUID(uuidString: text(statement, 11))), tokens, cost, Int(sqlite3_column_int64(statement, 12))))
            }
            return rows
        }
        var totals: [Key: (tokens: UsageTokens, cost: Double?, tasks: Int)] = [:]
        for (key, tokens, cost, tasks) in quarters {
            let sum = totals[key]
            totals[key] = ((sum?.tokens ?? UsageTokens()) + tokens, sum?.cost.map { $0 + (cost ?? 0) } ?? cost, (sum?.tasks ?? 0) + tasks)
        }
        let firstTask: Date? = try withStatement("SELECT MIN(time) FROM usage WHERE task IS NOT NULL") { statement in
            guard sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
            return Calendar.current.startOfDay(for: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)))
        }
        var names: [UUID: String] = [:]
        for agent in Set(totals.keys.map(\.agent)) {
            names[agent] = try withStatement("SELECT agent_name FROM usage WHERE agent_id = ? ORDER BY time DESC LIMIT 1") { statement in
                bind(agent.uuidString, to: statement, at: 1)
                return sqlite3_step(statement) == SQLITE_ROW ? text(statement, 0) : ""
            }
        }
        return totals.map { key, total in
            UsageDay(day: key.day, agentID: key.agent, agentName: names[key.agent] ?? "", harness: key.harness, model: key.model,
                     tokens: total.tokens, costUSD: total.cost, owner: key.owner, profile: key.profile,
                     tasks: firstTask.map { key.day >= $0 } == true ? total.tasks : nil)
        }.sorted { ($0.day, $0.agentID.uuidString, $0.harness, $0.model) < ($1.day, $1.agentID.uuidString, $1.harness, $1.model) }
    }

    /// Totals per model recorded for one session.
    public func recorded(session: String) throws -> [String: UsageTotal] {
        try withStatement("""
            SELECT model, SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(reasoning), TOTAL(cost_usd)
            FROM usage WHERE session = ? GROUP BY model
            """) { statement in
            bind(session, to: statement, at: 1)
            var totals: [String: UsageTotal] = [:]
            while sqlite3_step(statement) == SQLITE_ROW {
                let column = { Int(sqlite3_column_int64(statement, $0)) }
                totals[text(statement, 0)] = UsageTotal(tokens: UsageTokens(input: column(1), output: column(2),
                    cacheRead: column(3), cacheWrite: column(4), reasoning: column(5)), costUSD: sqlite3_column_double(statement, 6))
            }
            return totals
        }
    }

    /// Each sample of one person's bots after `start`, oldest first, with the tokens a plan's limit
    /// counts: input and output, as the Usage window shows them, cache writes included. Cache reads
    /// repeat input already counted when it was written. Samples from before owners were kept belong to nobody.
    public func spending(owner: UUID, after start: Date) throws -> [UsageSpend] {
        try spending(where: "owner", is: owner, after: start)
    }

    /// Each sample of one bot after `start`, oldest first, counted as `spending(owner:after:)` counts them.
    public func spending(agent: UUID, after start: Date) throws -> [UsageSpend] {
        try spending(where: "agent_id", is: agent, after: start)
    }

    private func spending(where column: String, is id: UUID, after start: Date) throws -> [UsageSpend] {
        try withStatement("""
            SELECT time, input + cache_write + output FROM usage WHERE \(column) = ? AND time > ? AND task IS NULL ORDER BY time
            """) { statement in
            bind(id.uuidString, to: statement, at: 1)
            sqlite3_bind_double(statement, 2, start.timeIntervalSince1970)
            var spending: [UsageSpend] = []
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                spending.append(UsageSpend(date: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
                                           tokens: Int(sqlite3_column_int64(statement, 1))))
                result = sqlite3_step(statement)
            }
            guard result == SQLITE_DONE else { throw UsageLedgerError("Could not read spending: \(reason).") }
            return spending
        }
    }

    /// What SQLite says went wrong last, which says why on a system where it differs.
    private var reason: String { String(cString: sqlite3_errmsg(db)) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw UsageLedgerError("Could not prepare the usage history: \(reason).")
        }
    }

    private func withStatement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw UsageLedgerError("Could not read the usage history: \(reason).")
        }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    private func bind(_ value: String, to statement: OpaquePointer, at index: Int32) {
        sqlite3_bind_text(statement, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
}

public struct UsageLedgerError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
