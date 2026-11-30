import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Where ncomputerd serves and keeps its computers. As its own account's system service: `/run/ncomputerd` and
/// `/var/lib/ncomputerd`. As someone's user service, in a session of their own: their runtime folder, and
/// `ncomputerd` in their data folder. ncomputerctl finds the same places the same way.
public struct NComputerPlaces: Equatable, Sendable {
    public var socket: URL
    public var data: URL

    public init(account: String, home: String, environment: [String: String]) {
        if account != "ncomputerd", let runtime = environment["XDG_RUNTIME_DIR"], !runtime.isEmpty {
            socket = URL(fileURLWithPath: runtime).appendingPathComponent("ncomputerd.sock")
            let shared = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.local/share"
            data = URL(fileURLWithPath: shared).appendingPathComponent("ncomputerd")
        } else {
            socket = URL(fileURLWithPath: "/run/ncomputerd/ncomputerd.sock")
            data = URL(fileURLWithPath: "/var/lib/ncomputerd")
        }
    }

    /// For the account this runs as.
    public static var current: NComputerPlaces {
        let entry = getpwuid(getuid())
        let account = entry.flatMap { $0.pointee.pw_name.map { String(cString: $0) } } ?? ""
        let home = entry.flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return NComputerPlaces(account: account, home: home, environment: ProcessInfo.processInfo.environment)
    }
}
