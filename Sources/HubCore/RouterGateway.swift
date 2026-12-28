// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import CLinkNetwork
#if canImport(SystemConfiguration)
import SystemConfiguration
#endif

/// Only OS route lookup differs. The mapping protocols and lease policy are shared by every host.
enum RouterGateway {
    static func address(local: String?) -> String? {
        let interface = local.flatMap { local in LinkInterfaceAddress.system().first { $0.address == local }?.interface }
        if local != nil, interface == nil { return nil }
        #if os(Linux)
        return (try? String(contentsOfFile: "/proc/net/route", encoding: .utf8)).flatMap { linux($0, interface: interface) }
        #elseif canImport(SystemConfiguration)
        if let interface {
            let pattern = "State:/Network/Service/.*/IPv4" as CFString
            let keys = SCDynamicStoreCopyKeyList(nil, pattern) as? [String] ?? []
            for key in keys {
                if let value = SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any], value["InterfaceName"] as? String == interface {
                    return value["Router"] as? String
                }
            }
            return nil
        }
        return (SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any])?["Router"] as? String
        #elseif os(Windows)
        var buffer = [CChar](repeating: 0, count: 46)
        guard nln_windows_gateway(local, &buffer, buffer.count) != 0 else { return nil }
        return String(cString: buffer)
        #else
        return nil
        #endif
    }

    static func linux(_ routes: String, interface: String?) -> String? {
        routes.split(whereSeparator: \.isNewline).compactMap { line -> (metric: Int, gateway: String)? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 8, fields[1] == "00000000", fields[7] == "00000000",
                  (interface.map { fields[0] == $0 } ?? true), let flags = UInt32(fields[3], radix: 16), flags & 3 == 3,
                  let gateway = UInt32(fields[2], radix: 16), gateway != 0, let metric = Int(fields[6]) else { return nil }
            return (metric, (0..<4).map { String((gateway >> ($0 * 8)) & 255) }.joined(separator: "."))
        }.min { $0.metric < $1.metric }?.gateway
    }
}
