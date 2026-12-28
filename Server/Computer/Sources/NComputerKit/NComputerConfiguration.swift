// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation
import TrustedFiles
import Yams

/// What ncomputerd.yaml says: where ncomputerd keeps its computers, where its clients reach it, which accounts
/// they may be, and whether it may download and use Cisco's OpenH264 for live views. ncomputerd and ncomputerctl read the same file, so ncomputerctl finds ncomputerd wherever it puts
/// itself. What the file leaves out is where the account keeps it (`NComputerPlaces`); command-line options win over
/// both.
public struct NComputerConfiguration: Equatable, Sendable {
    public var data: URL
    public var socket: URL
    public var clients: [String]
    /// Cisco's licence has whoever runs OpenH264 able to turn it off; without it there are no live views.
    public var openH264: Bool

    public init(yaml: String, defaults: NComputerPlaces) throws {
        data = defaults.data
        socket = defaults.socket
        clients = ["noodled"]
        openH264 = true
        func fail(_ message: String) -> ComputerError { ComputerError("ncomputerd.yaml: \(message)") }
        let node: Node?
        do { node = try Yams.compose(yaml: yaml) } catch { throw fail("it is not YAML: \(error.localizedDescription)") }
        guard let node else { return }
        if case .scalar(let scalar) = node, scalar.string.isEmpty { return }
        guard case .mapping(let mapping) = node else { throw fail("expected settings, one per line.") }
        func path(_ value: Node, _ name: String) throws -> URL {
            guard let text = value.string, text.hasPrefix("/") else { throw fail("\(name): expected a full path, starting with /.") }
            return URL(fileURLWithPath: text)
        }
        for (key, value) in mapping {
            switch key.string ?? "" {
            case "data": data = try path(value, "data")
            case "socket": socket = try path(value, "socket")
            case "clients":
                guard case .sequence(let accounts) = value, let names = Optional(accounts.compactMap(\.string)),
                      names.count == accounts.count, names.allSatisfy({ !$0.isEmpty }) else {
                    throw fail("clients: expected a list of accounts, as [noodled].")
                }
                clients = names
            case "openh264":
                guard let on = value.bool else { throw fail("openh264: expected true or false.") }
                openH264 = on
            case let other: throw fail("ncomputerd has no setting \(other).")
            }
        }
    }

    /// The file at `file`, or where `places` says when nil; no file there is the defaults, but a named file must be.
    /// `trusting` names the service, ncomputerd, when the file must be one nobody but its account and root can change.
    public static func load(_ file: URL?, places: NComputerPlaces, trusting service: String? = nil) throws -> NComputerConfiguration {
        let url = file ?? places.configuration
        if let service { try TrustedFile.check(url, service: service) }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            if file == nil, !FileManager.default.fileExists(atPath: url.path) { return try NComputerConfiguration(yaml: "", defaults: places) }
            throw ComputerError("Cannot read \(url.path).")
        }
        return try NComputerConfiguration(yaml: text, defaults: places)
    }
}
