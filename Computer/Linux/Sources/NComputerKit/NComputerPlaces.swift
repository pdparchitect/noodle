import Foundation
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
        if account != "ncomputerd", user != 0 {
            // A session says where its runtime folder is; without one, as in a tool's shell, it is still systemd's.
            let runtime = environment["XDG_RUNTIME_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/run/user/\(user)"
            socket = URL(fileURLWithPath: runtime).appendingPathComponent("ncomputerd.sock")
            let shared = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.local/share"
            data = URL(fileURLWithPath: shared).appendingPathComponent("ncomputerd")
            let settings = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
            configuration = URL(fileURLWithPath: settings).appendingPathComponent("ncomputerd/ncomputerd.yaml")
        } else {
            socket = URL(fileURLWithPath: "/run/ncomputerd/ncomputerd.sock")
            data = URL(fileURLWithPath: "/var/lib/ncomputerd")
            configuration = URL(fileURLWithPath: "/etc/ncomputerd/ncomputerd.yaml")
        }
    }

    /// For the account this runs as.
    public static var current: NComputerPlaces {
        let entry = getpwuid(getuid())
        let account = entry.flatMap { $0.pointee.pw_name.map { String(cString: $0) } } ?? ""
        let home = entry.flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return NComputerPlaces(account: account, user: getuid(), home: home, environment: ProcessInfo.processInfo.environment)
    }
}
