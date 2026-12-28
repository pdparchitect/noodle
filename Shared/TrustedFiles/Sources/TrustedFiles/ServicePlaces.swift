// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if !os(Windows)
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation

/// Where a Noodle service on Linux keeps its configuration, data and socket, by the account it runs as. A person's
/// own service, on their desktop, uses their session's folders. The service's own account, as a system service, and
/// root use the system's. ncomputerd and noodled both find theirs this way, and so do their tools, so neither needs
/// telling where the other is.
public struct ServicePlaces: Equatable, Sendable {
    /// `<service>.yaml`, which may put the data and the socket elsewhere.
    public var configuration: URL
    public var data: URL
    public var socket: URL

    public init(service: String, account: String, user: uid_t, home: String, environment: [String: String]) {
        func folder(_ variable: String, or fallback: String) -> String {
            environment[variable].flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        if account != service, user != 0 {
            // A session says where its runtime folder is; without one, as in a tool's shell, it is still systemd's.
            socket = URL(fileURLWithPath: folder("XDG_RUNTIME_DIR", or: "/run/user/\(user)")).appendingPathComponent("\(service).sock")
            data = URL(fileURLWithPath: folder("XDG_DATA_HOME", or: home + "/.local/share")).appendingPathComponent(service)
            configuration = URL(fileURLWithPath: folder("XDG_CONFIG_HOME", or: home + "/.config")).appendingPathComponent("\(service)/\(service).yaml")
        } else {
            socket = URL(fileURLWithPath: "/run/\(service)/\(service).sock")
            data = URL(fileURLWithPath: "/var/lib/\(service)")
            configuration = URL(fileURLWithPath: "/etc/\(service)/\(service).yaml")
        }
    }

    /// For the account this runs as.
    public static func current(_ service: String) -> ServicePlaces {
        let entry = getpwuid(getuid())
        let account = entry.flatMap { $0.pointee.pw_name.map { String(cString: $0) } } ?? ""
        let home = entry.flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return ServicePlaces(service: service, account: account, user: getuid(), home: home, environment: ProcessInfo.processInfo.environment)
    }
}
#endif
