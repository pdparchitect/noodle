// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity
#if os(Linux)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The version travels with the program, including when it is copied away from the checkout.
public struct NoodleBuild: Sendable, CustomStringConvertible {
    public let product: String
    public let version: String

    public static let server = Self(product: "Noodle Server", version: Stamp.server)
    public static let terminal = Self(product: "Noodle Terminal", version: Stamp.terminal)
    public static let computer = Self(product: "Noodle Computer",
                                       version: application("noodle-computer", at: executable)?.version ?? Stamp.computer)
    public static let browser = Self(product: "Noodle Browser",
                                       version: application("noodle-browser", at: executable)?.version ?? Stamp.browser)
    public static var messenger: Self { application("messenger", at: executable) ?? Self(product: "Noodle", version: Stamp.noodle) }

    private static var executable: URL? {
        #if os(macOS)
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&path, &size) == 0 else { return nil }
        return URL(fileURLWithPath: String(cString: path))
        #else
        return nil
        #endif
    }

    /// Only a tool in its own app's embedding location inherits that app's version.
    /// In particular, XCTest runs from inside Xcode.app.
    static func application(_ tool: String, at executable: URL?) -> Self? {
        guard let path = executable?.resolvingSymlinksInPath(), path.lastPathComponent == tool else { return nil }
        let folder = path.deletingLastPathComponent()
        let contents = folder.deletingLastPathComponent()
        guard folder.lastPathComponent == (tool == "messenger" ? "Helpers" : "MacOS"),
              contents.lastPathComponent == "Contents", contents.deletingLastPathComponent().pathExtension == "app",
              let data = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty,
              let name = info["CFBundleName"] as? String, !name.isEmpty,
              let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else { return nil }
        switch tool {
        case "noodle-computer":
            let base = ProductIdentity.noodle.identifier + ".computer"
            guard [base, base + ".local", base + ".tests"].contains(id) else { return nil }
        case "noodle-browser":
            let base = ProductIdentity.noodle.identifier + ".browser"
            guard [base, base + ".local"].contains(id) else { return nil }
        case "messenger":
            // Every host, including a local instance with a custom bundle ID, declares this key.
            guard info["NoodleApplicationIdentifier"] as? String == id else { return nil }
        default: return nil
        }
        return Self(product: name, version: version)
    }

    public var description: String {
        version == Stamp.build ? "\(product) \(version)" : "\(product) \(version) (\(Stamp.build))"
    }

    public static func requestsVersion(_ arguments: [String]) -> Bool {
        arguments == ["version"] || arguments == ["--version"]
    }

    public func reportVersionIfRequested() {
        if Self.requestsVersion(Array(CommandLine.arguments.dropFirst())) {
            print(description)
            exit(0)
        }
    }

    public func startup(_ service: String, configuration: URL, data: URL, socket: URL, capabilities: String) -> String {
        let process = ProcessInfo.processInfo
        let account = NSUserName()
        #if os(Windows)
        let system = "Windows \(process.operatingSystemVersionString)"
        let kernel = process.operatingSystemVersion
        let platform = "kernel NT \(kernel.majorVersion).\(kernel.minorVersion).\(kernel.patchVersion)"
        let mode = account.uppercased() == "SYSTEM" ? "system" : "user"
        #else
        let system = process.operatingSystemVersionString
        var info = utsname()
        uname(&info)
        func string<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let platform = "kernel \(string(info.sysname)) \(string(info.release))"
        let mode = getuid() == 0 || account == service ? "system" : "user"
        #endif
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif
        let binary = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
        let hardware = "\(arch), \(process.processorCount) CPUs, \(process.physicalMemory) bytes RAM"
        let location = "\(binary), account \(account) (\(mode)), config \(configuration.path), data \(data.path), socket \(socket.path)"
        let details = "\(location), \(capabilities)".components(separatedBy: .controlCharacters).joined(separator: " ")
        return "\(service): \(description), \(system), \(platform), \(hardware)\n\(service): \(details)"
    }
}
