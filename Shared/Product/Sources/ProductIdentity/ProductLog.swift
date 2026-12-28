// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(os)
import os
#endif

/// What an app writes to the system's log, for whoever looks after a Mac, a Hub or a server to find what
/// happened: the unified log on Apple platforms (Console, `log stream`), and standard error elsewhere, which
/// systemd keeps in the journal.
///
/// A line's subsystem is its part of the product, such as `com.pdparchitect.noodle.hub`, and its category one
/// of a few. Notices, warnings and errors are always written; detail, debug and info, only once turned on with
/// `NOODLE_LOG_DETAIL=1` in the environment or, on Apple platforms, the `NoodleLogDetail` default.
///
/// A value in a line is private unless marked `privacy: .public`, numbers and truths aside. Mark public only
/// people's and devices' names, key fingerprints and Noodle's own words, such as events, states, counts and the
/// IDs it gives bots and computers. Tokens, secrets, what anyone says and what files hold are never logged at
/// all. On Apple platforms a private value shows as `<private>`; standard error has nobody to keep it from.
public struct ProductLog: Sendable {
    /// The part of the product a line comes from, which is its subsystem.
    public enum Part: String, Sendable, CaseIterable {
        /// The product's own app, such as Noodle on a Mac: the product's identifier itself.
        case app = ""
        /// What serves paired devices, in Noodle Hub, Noodle Server and Noodle on a Mac.
        case hub
        /// Bots and their harnesses, in every app that runs them.
        case runtime
        case computer, browser, applet
        /// Noodle on iPhone and iPad.
        case mobile

        /// This process's part, for code more than one app shares: the one its Bundle ID names after the
        /// product's identifier, such as `computer` for Noodle Computer, and the product's own app otherwise.
        public static let current = identify(Bundle.main.bundleIdentifier)

        static func identify(_ bundleIdentifier: String?, in product: ProductIdentity = .current) -> Part {
            guard let bundleIdentifier, bundleIdentifier.hasPrefix(product.identifier + ".") else { return .app }
            let name = bundleIdentifier.dropFirst(product.identifier.count + 1).split(separator: ".").first.map(String.init)
            return name.flatMap(Part.init(rawValue:)) ?? .app
        }
    }

    public enum Category: String, Sendable, CaseIterable {
        /// Starting, stopping, updating and installing.
        case lifecycle
        /// Who did what, and what was refused and why: people, devices, apps and policies.
        case access
        /// Devices connecting and leaving.
        case link
        /// Bots running, signing in and taking messages.
        case bots
        /// What bots' processes run and reach.
        case audit
        case notifications, calls, noodlets, tools
        /// Windows, screens and what draws them.
        case display
    }

    public enum Level: String, Sendable, CaseIterable {
        case debug, info, notice, warning, error

        /// Debug and info, written only once detail is turned on.
        public var isDetail: Bool { self == .debug || self == .info }
    }

    /// A line as written.
    public struct Entry: Sendable {
        public let subsystem: String
        public let category: Category
        public let level: Level
        /// Every value in the line, as standard error has it.
        public let line: String
        /// The line as the unified log shows it, private values as `<private>`.
        public let shown: String
    }

    /// Where lines go instead of the system's log, for tests.
    nonisolated(unsafe) public static var sink: (@Sendable (Entry) -> Void)?

    /// Whether debug and info lines are written.
    nonisolated(unsafe) public static var detail = detailByDefault

    static var detailByDefault: Bool {
        if ProcessInfo.processInfo.environment["NOODLE_LOG_DETAIL"] == "1" { return true }
        #if canImport(os)
        return UserDefaults.standard.bool(forKey: "NoodleLogDetail")
        #else
        return false
        #endif
    }

    /// The subsystem `part` of this process's product logs under, such as `com.pdparchitect.noodle.hub`.
    public static func subsystem(_ part: Part) -> String {
        part == .app ? ProductIdentity.current.identifier : ProductIdentity.current.identifier(part.rawValue)
    }

    public let subsystem: String
    public let category: Category
    #if canImport(os)
    private let logger: Logger
    #endif

    public init(_ part: Part, _ category: Category) {
        subsystem = Self.subsystem(part)
        self.category = category
        #if canImport(os)
        logger = Logger(subsystem: subsystem, category: category.rawValue)
        #endif
    }

    // A line left out is never put together.
    public func debug(_ message: @autoclosure () -> Message) { write(.debug, message) }
    public func info(_ message: @autoclosure () -> Message) { write(.info, message) }
    public func notice(_ message: @autoclosure () -> Message) { write(.notice, message) }
    public func warning(_ message: @autoclosure () -> Message) { write(.warning, message) }
    public func error(_ message: @autoclosure () -> Message) { write(.error, message) }

    private func write(_ level: Level, _ message: () -> Message) {
        if level.isDetail && !Self.detail { return }
        let message = message()
        if let sink = Self.sink {
            return sink(Entry(subsystem: subsystem, category: category, level: level, line: message.line, shown: message.shown))
        }
        #if canImport(os)
        switch level {
        case .debug: logger.debug("\(message.shown, privacy: .public)")
        case .info: logger.info("\(message.shown, privacy: .public)")
        case .notice: logger.notice("\(message.shown, privacy: .public)")
        case .warning: logger.warning("\(message.shown, privacy: .public)")
        case .error: logger.error("\(message.shown, privacy: .public)")
        }
        #else
        try? FileHandle.standardError.write(contentsOf: Data("[\(subsystem) \(category.rawValue)] \(level.rawValue): \(message.line)\n".utf8))
        #endif
    }

    /// A line, with each value it names kept private unless marked public.
    public struct Message: ExpressibleByStringInterpolation, Sendable {
        public enum Privacy: Sendable { case `public`, `private` }

        public struct StringInterpolation: StringInterpolationProtocol, Sendable {
            fileprivate var line = "", shown = ""

            public init(literalCapacity: Int, interpolationCount: Int) {}

            public mutating func appendLiteral(_ literal: String) {
                line += literal
                shown += literal
            }

            public mutating func appendInterpolation<Value>(_ value: Value, privacy: Privacy = .private) {
                append(String(describing: value), privacy)
            }

            /// Numbers and truths say nothing of anyone, so they are public unless marked private.
            public mutating func appendInterpolation<Value: BinaryInteger>(_ value: Value, privacy: Privacy = .public) {
                append(String(describing: value), privacy)
            }

            public mutating func appendInterpolation<Value: BinaryFloatingPoint>(_ value: Value, privacy: Privacy = .public) {
                append(String(describing: value), privacy)
            }

            public mutating func appendInterpolation(_ value: Bool, privacy: Privacy = .public) {
                append(String(describing: value), privacy)
            }

            /// Emits only the structurally scrubbed JSON. Use this for bounded diagnostic payloads.
            public mutating func appendInterpolation(scrubbedJSON value: Data) {
                let clean = DiagnosticScrubber.json(value).map { String(decoding: $0, as: UTF8.self) }
                append(clean ?? "[redacted]", .public)
            }

            private mutating func append(_ text: String, _ privacy: Privacy) {
                line += text
                shown += privacy == .public ? text : "<private>"
            }
        }

        public let line: String
        public let shown: String

        public init(stringLiteral value: String) {
            line = value
            shown = value
        }

        public init(stringInterpolation: StringInterpolation) {
            line = stringInterpolation.line
            shown = stringInterpolation.shown
        }
    }
}
