// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// The policy every host uses to turn explicit interface names or IPs into listeners and advertised addresses.
/// An omitted server policy uses `localOnly`; desktop hosts can explicitly choose `all` for their existing UI.
public struct LinkNetwork: Equatable, Sendable {
    public struct Binding: Equatable, Sendable {
        public var interface: String
        public var port: UInt16
        public var openRouterPort: Bool
        public init(interface: String, port: UInt16, openRouterPort: Bool = false) {
            self.interface = interface; self.port = port; self.openRouterPort = openRouterPort
        }
    }
    public var bindings: [Binding]
    public var addresses: [LinkEndpoint]
    public init(bindings: [Binding], addresses: [LinkEndpoint] = []) { self.bindings = bindings; self.addresses = addresses }
    public static let localOnly = LinkNetwork(bindings: [.init(interface: "127.0.0.1", port: LinkEndpoint.defaultPort),
                                                        .init(interface: "::1", port: LinkEndpoint.defaultPort)])

    public struct Resolved: Equatable, Sendable {
        public var binding: Binding
        /// Nil is an explicitly requested wildcard listener, never a resolution failure.
        public var host: String?
        public var advertised: [LinkEndpoint]
        public var index: Int
    }

    public func resolve(interfaces: [LinkInterfaceAddress]) throws -> [Resolved] {
        guard !bindings.isEmpty else { throw LinkError("Specify at least one network binding.") }
        var result: [Resolved] = []
        for (index, binding) in bindings.enumerated() {
            let matches: [LinkInterfaceAddress]
            if binding.interface == "all" { matches = interfaces }
            else if let address = Self.canonicalIP(binding.interface) { matches = interfaces.filter { Self.canonicalIP($0.address) == address } }
            else { matches = interfaces.filter { $0.interface == binding.interface || $0.aliases.contains(binding.interface) } }
            guard !matches.isEmpty else { throw LinkError("Network binding \(binding.interface): no active interface has that name or IP address.") }
            var seen = Set<String>()
            let hosts = matches.filter { seen.insert($0.address).inserted }
            if binding.openRouterPort, !hosts.contains(where: { !$0.address.contains(":") && !$0.isLoopback }) {
                throw LinkError("Network binding \(binding.interface): router port mapping needs a non-loopback IPv4 address.")
            }
            let endpoints = hosts.filter { !$0.isLoopback }.map { LinkEndpoint(host: $0.address, port: binding.port) }
            if binding.interface == "all" { result.append(Resolved(binding: binding, host: nil, advertised: endpoints, index: index)) }
            else {
                for host in hosts {
                    result.append(Resolved(binding: binding, host: host.address,
                        advertised: [.init(host: host.address, port: binding.port)], index: index))
                }
            }
        }
        for (index, item) in result.enumerated() {
            guard !result.prefix(index).contains(where: { $0.binding.port == item.binding.port && ($0.host == nil || item.host == nil || $0.host == item.host) }) else {
                throw LinkError("Network bindings overlap on UDP port \(item.binding.port). Choose distinct addresses or ports.")
            }
        }
        return result
    }

    /// Numeric addresses are canonicalised before matching, so alternate IPv6 spellings cannot bypass overlap checks.
    public static func canonicalIP(_ text: String) -> String? {
        var v4 = in_addr(), v6 = in6_addr(), buffer = [CChar](repeating: 0, count: 46)
        if inet_pton(AF_INET, text, &v4) == 1 {
            guard inet_ntop(AF_INET, &v4, &buffer, 46) != nil else { return nil }
        } else if inet_pton(AF_INET6, text, &v6) == 1 {
            guard inet_ntop(AF_INET6, &v6, &buffer, 46) != nil else { return nil }
        } else { return nil }
        return String(cString: buffer)
    }

    public static func isHost(_ text: String) -> Bool {
        if let ip = canonicalIP(text) { return ip != "0.0.0.0" && ip != "::" }
        guard !text.isEmpty, text.utf8.count <= 253, text.unicodeScalars.allSatisfy({ $0.isASCII }) else { return false }
        let host = text.hasSuffix(".") ? String(text.dropLast()) : text
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }
}

/// OS discovery supplies facts, not policy: selection and advertisement use `LinkNetwork.resolve` everywhere.
public struct LinkInterfaceAddress: Equatable, Sendable {
    public var interface: String
    public var address: String
    public var aliases: [String]
    public init(interface: String, address: String, aliases: [String] = []) {
        self.interface = interface; self.address = LinkNetwork.canonicalIP(address) ?? address; self.aliases = aliases
    }
    public var isLoopback: Bool { address.hasPrefix("127.") || address == "::1" || address.hasPrefix("::ffff:127.") }

    public static func system() -> [Self] {
        var result: [Self] = []
        func append(_ name: String, _ aliases: [String], _ address: UnsafeMutablePointer<sockaddr>) {
            var buffer = [CChar](repeating: 0, count: 46)
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                var value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                guard inet_ntop(AF_INET, &value, &buffer, 46) != nil else { return }
                let text = String(cString: buffer)
                guard !text.hasPrefix("169.254.") else { return }
                result.append(Self(interface: name, address: text, aliases: aliases))
            case AF_INET6:
                var value = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                let bytes = withUnsafeBytes(of: value) { Array($0) }
                guard !(bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80), inet_ntop(AF_INET6, &value, &buffer, 46) != nil else { return }
                result.append(Self(interface: name, address: String(cString: buffer), aliases: aliases))
            default: break
            }
        }
        #if os(Windows)
        var size: ULONG = 16384, buffer = [UInt8](), status = DWORD(ERROR_BUFFER_OVERFLOW)
        for _ in 0..<3 where status == DWORD(ERROR_BUFFER_OVERFLOW) {
            buffer = [UInt8](repeating: 0, count: Int(size))
            status = buffer.withUnsafeMutableBytes {
                GetAdaptersAddresses(ULONG(AF_UNSPEC), ULONG(GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER), nil,
                    $0.baseAddress?.assumingMemoryBound(to: IP_ADAPTER_ADDRESSES.self), &size)
            }
        }
        guard status == DWORD(ERROR_SUCCESS) else { return [] }
        buffer.withUnsafeMutableBytes { raw in
            var adapter = raw.baseAddress?.assumingMemoryBound(to: IP_ADAPTER_ADDRESSES.self)
            while let current = adapter {
                if current.pointee.OperStatus == IfOperStatusUp {
                    let identifier = current.pointee.AdapterName.map { String(cString: $0) } ?? ""
                    let name = current.pointee.FriendlyName.map { String(decodingCString: $0, as: UTF16.self) } ?? identifier
                    var unicast = current.pointee.FirstUnicastAddress
                    while let item = unicast {
                        if let address = item.pointee.Address.lpSockaddr { append(name, [identifier], address) }
                        unicast = item.pointee.Next
                    }
                }
                adapter = current.pointee.Next
            }
        }
        #else
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard Int32(entry.ifa_flags) & Int32(IFF_UP) != 0, Int32(entry.ifa_flags) & Int32(IFF_RUNNING) != 0,
                  let address = entry.ifa_addr else { continue }
            append(String(cString: entry.ifa_name), [], address)
        }
        #endif
        return result
    }
}
