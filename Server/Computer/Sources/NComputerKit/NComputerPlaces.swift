// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import TrustedFiles
#if canImport(Glibc)
import Glibc
#endif

/// Where ncomputerd serves and keeps its computers. As its own account's system service: `/run/ncomputerd` and
/// `/var/lib/ncomputerd`. As someone's user service: their runtime folder, and `ncomputerd` in their data folder.
/// The account decides, so ncomputerctl finds the same places the same way from any shell: the `ncomputerd`
/// account and root mean the system service, anyone else their own. ncomputerd.yaml, in /etc/ncomputerd or the
/// person's configuration folder, may move the socket and data elsewhere (`NComputerConfiguration`).
public struct NComputerPlaces: Equatable, Sendable {
    public var socket: URL
    public var data: URL
    /// ncomputerd.yaml, which may put the others elsewhere.
    public var configuration: URL

    public init(account: String, user: uid_t, home: String, environment: [String: String]) {
        let places = ServicePlaces(service: "ncomputerd", account: account, user: user, home: home, environment: environment)
        socket = places.socket
        data = places.data
        configuration = places.configuration
    }

    /// For the account this runs as.
    public static var current: NComputerPlaces {
        let entry = getpwuid(getuid())
        let account = entry.flatMap { $0.pointee.pw_name.map { String(cString: $0) } } ?? ""
        let home = entry.flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return NComputerPlaces(account: account, user: getuid(), home: home, environment: ProcessInfo.processInfo.environment)
    }
}
