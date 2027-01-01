// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import ProductIdentity
import WinSDK

/// IP Helper calls back on its own threads. Post to the existing notification window, which
/// also receives power broadcasts while Noodle is tucked away in the notification area.
@MainActor final class HubNetworkMonitor {
    nonisolated static let message = UINT(WM_APP + 2)
    private(set) var handles: [HANDLE] = []
    typealias Path = (state: HubNetworkChanges, kind: HubRouteHistory.Network)
    private let changed: @MainActor (HubRouteHistory.Network, Bool) -> Void
    private let snapshot: () -> Path
    private var previous: HubNetworkChanges
    private(set) var pending: Task<Void, Never>?
    private var resumed = false

    init(window: HWND?, snapshot: @escaping () -> Path = HubNetworkMonitor.path,
         changed: @escaping @MainActor (HubRouteHistory.Network, Bool) -> Void) {
        self.snapshot = snapshot
        self.changed = changed
        let first = snapshot()
        previous = first.state
        changed(first.kind, false)
        guard let window else { return }
        let context = UnsafeMutableRawPointer(window)
        let family = ADDRESS_FAMILY(AF_UNSPEC)
        var address: HANDLE?, route: HANDLE?, interface: HANDLE?
        _ = NotifyUnicastIpAddressChange(family, { raw, _, _ in postNetworkChange(raw) }, context, 0, &address)
        _ = NotifyRouteChange2(family, { raw, _, _ in postNetworkChange(raw) }, context, 0, &route)
        _ = NotifyIpInterfaceChange(family, { raw, _, _ in postNetworkChange(raw) }, context, 0, &interface)
        handles = [address, route, interface].compactMap { $0 }
        if handles.count != 3 {
            ProductLog(.app, .link).warning("Windows could not register all Hub network notifications")
        }
    }

    /// Before DestroyWindow. The callbacks post without waiting, so cancellation can drain them here.
    func stop() {
        for handle in handles { _ = CancelMibChangeNotify2(handle) }
        handles.removeAll()
        pending?.cancel()
        pending = nil
    }

    /// A single lease change can produce dozens of notifications. Take one settled snapshot
    /// per burst, and always refresh after sleep, even on the same network.
    func signal(resumed: Bool = false) {
        self.resumed = self.resumed || resumed
        guard pending == nil else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            pending = nil
            let next = snapshot()
            let refresh = self.resumed || next.state.changed(since: previous)
            self.resumed = false
            previous = next.state
            if refresh { changed(next.kind, true) }
        }
    }

    /// Match the active adapters to LinkInterfaceAddress.system() by their Windows aliases.
    /// Only default routes belong in the snapshot. A rotating privacy address also creates
    /// a host route, which must not make the connection look new.
    nonisolated static func path() -> Path {
        var routes: [String] = []
        var active: Set<String> = []
        var best: (cost: UInt64, index: UInt32)?
        var kind = HubRouteHistory.Network.unknown
        var table: UnsafeMutablePointer<MIB_IPFORWARD_TABLE2>?
        if GetIpForwardTable2(ADDRESS_FAMILY(AF_UNSPEC), &table) == 0, let table {
            defer { FreeMibTable(table) }
            let count = Int(table.pointee.NumEntries)
            withUnsafePointer(to: &table.pointee.Table) { first in
                first.withMemoryRebound(to: MIB_IPFORWARD_ROW2.self, capacity: count) { rows in
                    for row in UnsafeBufferPointer(start: rows, count: count) where row.DestinationPrefix.PrefixLength == 0 {
                        var adapter = MIB_IF_ROW2()
                        adapter.InterfaceIndex = row.InterfaceIndex
                        guard GetIfEntry2(&adapter) == 0, adapter.OperStatus == IfOperStatusUp else { continue }
                        let name = withUnsafeBytes(of: &adapter.Alias) { bytes in
                            String(decoding: bytes.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
                        }
                        active.insert(name)
                        routes.append("\(row.InterfaceIndex)/\(address(row.NextHop))")
                        // Windows ranks routes by the sum of the route and interface metrics.
                        var ip = MIB_IPINTERFACE_ROW()
                        ip.InterfaceIndex = row.InterfaceIndex
                        ip.Family = row.DestinationPrefix.Prefix.si_family
                        let metric = GetIpInterfaceEntry(&ip) == 0 ? ip.Metric : 0
                        let candidate = (UInt64(metric) + UInt64(row.Metric), row.InterfaceIndex)
                        if let best, best <= candidate { continue }
                        best = candidate
                        kind = network(adapter.Type)
                    }
                }
            }
        }
        if let best { routes.append("default/\(best.index)") }
        return (HubNetworkChanges(routes: routes, activeInterfaces: active), kind)
    }

    nonisolated static func network(_ type: UInt32) -> HubRouteHistory.Network {
        switch type {
        case UInt32(IF_TYPE_IEEE80211): .wifi
        case UInt32(IF_TYPE_ETHERNET_CSMACD): .wired
        case UInt32(IF_TYPE_WWANPP), UInt32(IF_TYPE_WWANPP2): .cellular
        default: .other
        }
    }

    nonisolated private static func address(_ value: SOCKADDR_INET) -> String {
        var text = [CChar](repeating: 0, count: 46)
        if Int32(value.si_family) == AF_INET {
            var host = value.Ipv4.sin_addr
            _ = inet_ntop(AF_INET, &host, &text, 46)
        } else {
            var host = value.Ipv6.sin6_addr
            _ = inet_ntop(AF_INET6, &host, &text, 46)
        }
        return String(cString: text)
    }
}

private func postNetworkChange(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    _ = PostMessageW(HWND(OpaquePointer(context)), HubNetworkMonitor.message, 0, 0)
}
