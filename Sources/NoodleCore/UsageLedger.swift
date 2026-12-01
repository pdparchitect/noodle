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

    public init(date: Date, agentID: UUID, agentName: String, harness: String, model: String,
                tokens: UsageTokens, costUSD: Double?, session: String? = nil, owner: UUID? = nil) {
        self.date = date
        self.agentID = agentID
        self.agentName = agentName
        self.harness = harness
        self.model = model
        self.tokens = tokens
        self.costUSD = costUSD
        self.session = session
        self.owner = owner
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

/// Samples summed per local day, agent, harness, model and owner.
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
            for column in ["session", "owner"] {
                if try !withStatement("SELECT 1 FROM pragma_table_info('usage') WHERE name = '\(column)'", { sqlite3_step($0) == SQLITE_ROW }) {
                    try execute("ALTER TABLE usage ADD COLUMN \(column) TEXT")
                }
            }
            try execute("CREATE INDEX IF NOT EXISTS usage_session ON usage(session)")
            try execute("CREATE INDEX IF NOT EXISTS usage_owner ON usage(owner, time)")
            try execute("CREATE INDEX IF NOT EXISTS usage_agent ON usage(agent_id, time)")
        } catch {
            sqlite3_close(db)
            throw error
        }
    }

    deinit { sqlite3_close(db) }

    public func record(_ sample: UsageSample) throws {
        try withStatement("""
            INSERT INTO usage (time, agent_id, agent_name, harness, model, input, output, cache_read, cache_write, reasoning, cost_usd, session, owner)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
            guard sqlite3_step(statement) == SQLITE_DONE else { throw UsageLedgerError("Could not save usage: \(reason).") }
        }
    }

    /// Days are local calendar days. `to` is exclusive.
    public func days(from start: Date, to end: Date, agentID: UUID? = nil) throws -> [UsageDay] {
        // The newest name per agent labels its whole history, so a rename does not split it. The period is totalled
        // first, then each agent's newest name is found through its index, so the cost follows the period, not the
        // whole history.
        try withStatement("""
            SELECT g.day, g.agent_id,
                   (SELECT x.agent_name FROM usage x WHERE x.agent_id = g.agent_id ORDER BY x.time DESC LIMIT 1),
                   g.harness, g.model, g.input, g.output, g.cache_read, g.cache_write, g.reasoning, g.cost, g.owner
            FROM (SELECT date(time, 'unixepoch', 'localtime') AS day, agent_id, harness, model,
                         SUM(input) AS input, SUM(output) AS output, SUM(cache_read) AS cache_read,
                         SUM(cache_write) AS cache_write, SUM(reasoning) AS reasoning, SUM(cost_usd) AS cost, owner
                  FROM usage
                  WHERE time >= ? AND time < ? AND (? IS NULL OR agent_id = ?)
                  GROUP BY day, agent_id, harness, model, owner) g
            ORDER BY g.day
            """) { statement in
            sqlite3_bind_double(statement, 1, start.timeIntervalSince1970)
            sqlite3_bind_double(statement, 2, end.timeIntervalSince1970)
            if let agentID {
                bind(agentID.uuidString, to: statement, at: 3)
                bind(agentID.uuidString, to: statement, at: 4)
            } else {
                sqlite3_bind_null(statement, 3)
                sqlite3_bind_null(statement, 4)
            }
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy-MM-dd"
            var days: [UsageDay] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let day = formatter.date(from: text(statement, 0)),
                      let agentID = UUID(uuidString: text(statement, 1)) else { continue }
                let tokens = UsageTokens(input: Int(sqlite3_column_int64(statement, 5)), output: Int(sqlite3_column_int64(statement, 6)),
                    cacheRead: Int(sqlite3_column_int64(statement, 7)), cacheWrite: Int(sqlite3_column_int64(statement, 8)),
                    reasoning: Int(sqlite3_column_int64(statement, 9)))
                let cost = sqlite3_column_type(statement, 10) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 10)
                days.append(UsageDay(day: Calendar.current.startOfDay(for: day), agentID: agentID, agentName: text(statement, 2),
                    harness: text(statement, 3), model: text(statement, 4), tokens: tokens, costUSD: cost,
                    owner: UUID(uuidString: text(statement, 11))))
            }
            return days
        }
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
            SELECT time, input + cache_write + output FROM usage WHERE \(column) = ? AND time > ? ORDER BY time
            """) { statement in
            bind(id.uuidString, to: statement, at: 1)
            sqlite3_bind_double(statement, 2, start.timeIntervalSince1970)
            var spending: [UsageSpend] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                spending.append(UsageSpend(date: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
                                           tokens: Int(sqlite3_column_int64(statement, 1))))
            }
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
