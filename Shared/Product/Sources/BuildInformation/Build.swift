// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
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
    public static let computer = Self(product: "Noodle Computer", version: Stamp.computer)
    public static let browser = Self(product: "Noodle Browser", version: Stamp.browser)

    public static var messenger: Self {
        #if os(macOS)
        // Several apps ship their own messenger.
        var folder = Bundle.main.bundleURL.resolvingSymlinksInPath()
        while folder.path.count > 1 {
            if folder.pathExtension == "app", let info = Bundle(url: folder)?.infoDictionary,
               let name = info["CFBundleName"] as? String, let version = info["CFBundleShortVersionString"] as? String {
                return Self(product: name, version: version)
            }
            folder.deleteLastPathComponent()
        }
        #endif
        return Self(product: "Noodle", version: Stamp.noodle)
    }

    public var description: String {
        #if DEBUG
        let kind = "development"
        #else
        let kind = Stamp.ci ? "release" : "development"
        #endif
        return "\(product) \(version) (\(kind), commit \(Stamp.commit), tree \(Stamp.changes), built \(Stamp.date))"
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
