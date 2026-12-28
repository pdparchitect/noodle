// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import Foundation
import TrustedFiles
import Yams

/// What nappletd.yaml says: where nappletd keeps its noodlets and their data, where noodled reaches it, which
/// accounts may, and whether it shows noodlets live. What it leaves out is where the account keeps it, as `ServicePlaces` says for every Server service:
/// `/run/nappletd` and `/var/lib/nappletd` as its own account's system service, or someone's runtime and data folders.
public struct NAppletConfiguration: Equatable, Sendable {
    public var data: URL
    public var socket: URL
    public var clients: [String]
    /// Whether live views may download and use Cisco's OpenH264, which Cisco's licence has whoever runs it able to turn
    /// off; without it there are no live views.
    public var openH264: Bool

    public init(yaml: String, defaults: ServicePlaces) throws {
        data = defaults.data
        socket = defaults.socket
        clients = ["noodled"]
        openH264 = true
        func fail(_ message: String) -> AppletError { AppletError("nappletd.yaml: \(message)") }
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
            case let other: throw fail("nappletd has no setting \(other).")
            }
        }
    }

    /// The file at `file`, or where `places` says when nil; no file there is the defaults, but a named file must be.
    /// `trusting` names the service when the file must be one nobody but its account and root can change.
    public static func load(_ file: URL?, places: ServicePlaces, trusting service: String? = nil) throws -> NAppletConfiguration {
        let url = file ?? places.configuration
        if let service { try TrustedFile.check(url, service: service) }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            if file == nil, !FileManager.default.fileExists(atPath: url.path) { return try NAppletConfiguration(yaml: "", defaults: places) }
            throw AppletError("Cannot read \(url.path).")
        }
        return try NAppletConfiguration(yaml: text, defaults: places)
    }
}
