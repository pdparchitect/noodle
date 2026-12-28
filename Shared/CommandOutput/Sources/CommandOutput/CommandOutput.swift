// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What a Noodle command line prints for a script, the same in every tool. With `--json`, each command prints one
/// JSON document on standard output: an object with `"version": 1` and stable field names, dates in ISO 8601,
/// numbers as numbers. Fields are only ever added within a version. A failure is an object with `error` and a
/// short `code` on standard error, and a status other than 0.
public enum CommandOutput {
    /// The shape's version, in every document.
    public static let version = 1

    /// What went wrong, for a script to branch on.
    public enum Code: String, Codable, Sendable {
        case notFound = "not-found"
        case notRunning = "not-running"
        case refused
        case notAllowed = "not-allowed"
        case invalid

        /// The exit status that goes with it: 64 for a command used wrongly, 69 when the daemon is not running, so a
        /// panel can show it offline, and 1 for anything refused or failed.
        public var status: Int32 {
            switch self {
            case .invalid: 64
            case .notRunning: 69
            default: 1
            }
        }

        /// The code for a refusal said in words, from how Noodle words them: a command used wrongly, something that
        /// is not there, something only someone else may do, or anything else refused.
        public init(refusal message: String) {
            let found = ["There is no", "There is nobody", "no longer on this Hub", "no longer paired", "is no longer", "No computer",
                         "Unknown computer", "no computer named", "no profile called"]
            if message.hasPrefix("Use ") || message.hasPrefix("Unknown command") || message.contains(" has no command ")
                || message.contains(" has no option ") || message.contains(" does not take ") { self = .invalid }
            else if found.contains(where: { message.localizedCaseInsensitiveContains($0) }) { self = .notFound }
            else if message.hasPrefix("Only ") || message.localizedCaseInsensitiveContains("not allowed") { self = .notAllowed }
            else { self = .refused }
        }
    }

    /// Whether `--json` was given anywhere among `arguments`, taking it out.
    public static func json(_ arguments: inout [String]) -> Bool {
        let given = arguments.contains("--json")
        arguments.removeAll { $0 == "--json" }
        return given
    }

    /// `value`'s fields, as an object, with the version.
    public static func document(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CommandOutputError("Only an object makes a document.")
        }
        object["version"] = version
        return try text(object)
    }

    /// An object of plain values, such as JSONSerialization makes, with the version. Dates become ISO 8601.
    public static func document(_ object: [String: Any]) throws -> String {
        var object = object.mapValues(plain)
        object["version"] = version
        return try text(object)
    }

    /// The failure object for standard error.
    public static func error(_ message: String, code: Code) -> String {
        (try? text(["error": message, "code": code.rawValue, "version": version])) ?? #"{"error":"\#(message)","code":"\#(code.rawValue)"}"#
    }

    private static func text(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
               as: UTF8.self)
    }

    private static func plain(_ value: Any) -> Any {
        switch value {
        case let date as Date: ISO8601DateFormatter().string(from: date)
        case let uuid as UUID: uuid.uuidString
        case let list as [Any]: list.map(plain)
        case let object as [String: Any]: object.mapValues(plain)
        default: value
        }
    }
}

public struct CommandOutputError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
