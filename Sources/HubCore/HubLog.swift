import Foundation
#if canImport(OSLog)
import OSLog
#endif
import NoodleCore

/// What a Hub writes to the system's log, for whoever looks after it to find what happened and who did it:
/// the unified log on a Mac (Console, `log stream`), and standard error elsewhere, which systemd keeps in the
/// journal. People and devices are named, and a device nobody paired by its public key's fingerprint; tokens,
/// secrets and what anyone says are never written.
public struct HubLog: Sendable {
    public enum Level: String, Sendable { case notice, warning }

    public let category: String

    /// People, devices and what they did or were refused, as the activity log keeps it.
    public static let access = HubLog(category: "access")
    /// Devices connecting and leaving, and connections turned away.
    public static let link = HubLog(category: "link")
    /// Bots that cannot run, and why.
    public static let bots = HubLog(category: "bots")

    /// Where lines go instead of the system's log, for tests.
    nonisolated(unsafe) public static var sink: (@Sendable (_ category: String, _ level: Level, _ line: String) -> Void)?

    private var logger: Logger { Logger(subsystem: ProductLog.subsystem("hub"), category: category) }

    public func notice(_ line: String) {
        if let sink = Self.sink { return sink(category, .notice, line) }
        logger.notice("\(line, privacy: .public)")
    }

    public func warning(_ line: String) {
        if let sink = Self.sink { return sink(category, .warning, line) }
        logger.warning("\(line, privacy: .public)")
    }
}
