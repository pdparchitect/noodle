// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What to suggest when no address of a Hub answers, from the Hub's addresses and what the
/// device found out about its own connection.
public enum HubTroubleshooting {
    public struct Device: Equatable, Sendable {
        public var isOnline: Bool
        public var isOnWiFi: Bool
        public var isOnTailnet: Bool
        /// The system kept this app off the local network.
        public var isLocalNetworkDenied: Bool

        public init(isOnline: Bool, isOnWiFi: Bool, isOnTailnet: Bool, isLocalNetworkDenied: Bool) {
            self.isOnline = isOnline
            self.isOnWiFi = isOnWiFi
            self.isOnTailnet = isOnTailnet
            self.isLocalNetworkDenied = isLocalNetworkDenied
        }
    }

    public enum Advice: Equatable, Sendable {
        case goOnline, allowLocalNetwork, joinSameWiFi, connectTailscale, wakeHubMac, tryAgain
    }

    /// The most likely fix first. A Hub answering now, or being offline, makes the rest moot.
    /// `answered` are the endpoints that reached the Hub when tried one by one.
    public static func advice(for endpoints: [LinkEndpoint], on device: Device, answered: [LinkEndpoint] = []) -> [Advice] {
        guard answered.isEmpty else { return [.tryAgain] }
        guard device.isOnline else { return [.goOnline] }
        let networks = Set(endpoints.map(\.network))
        let throughTailnet = device.isOnTailnet && networks.contains(.tailnet)
        var advice: [Advice] = []
        if device.isLocalNetworkDenied { advice.append(.allowLocalNetwork) }
        if networks.contains(.home), !throughTailnet { advice.append(.joinSameWiFi) }
        if networks.contains(.tailnet), !device.isOnTailnet { advice.append(.connectTailscale) }
        advice.append(.wakeHubMac)
        return advice
    }
}

extension HubTroubleshooting {
    /// Whether this device has an address of its own on a Tailscale network.
    public static func isOnTailnet(_ interfaces: [LinkInterfaceAddress] = LinkInterfaceAddress.system()) -> Bool {
        interfaces.contains { LinkEndpoint(host: $0.address, port: 0).network == .tailnet }
    }

    /// The likely reason a Hub can or cannot be reached, in one sentence or two for the person, from what was tried
    /// since it last answered. Like the report, it names no address, network, Hub or person.
    public static func reason(for attempts: [HubRouteHistory.Attempt], isConnected: Bool, isOnline: Bool) -> String {
        let answer = attempts.lastIndex { $0.result == .answered }
        if isConnected {
            if let answer, attempts[answer].endpoint.isThisComputer { return "Your Hub answers on this computer." }
            switch answer.map({ attempts[$0].endpoint.network }) {
            case .home?: return "Your Hub answers over your home network."
            case .tailnet?: return "Your Hub answers over Tailscale."
            case .internet?: return "Your Hub answers over the internet."
            case nil: return "Your Hub answers."
            }
        }
        guard isOnline else { return "This device is offline." }
        let since = attempts[(answer.map { $0 + 1 } ?? 0)...]
        // One that lost to a faster address, or was given up, says nothing about the Hub. Nor does this computer, which
        // is tried in case the Hub runs on it, while there are other addresses.
        let elsewhere = since.contains { !$0.endpoint.isThisComputer }
        let ended = since.filter { $0.result != .waiting && $0.result != .cancelled && !(elsewhere && $0.endpoint.isThisComputer) }
        guard let last = ended.last else {
            if since.contains(where: { $0.result == .waiting }) { return "Noodle is trying to reach your Hub." }
            return answer == nil ? "Noodle hasn't tried to reach your Hub yet."
                : "Your Hub answered last time, but isn't connected now. Noodle tries again by itself."
        }
        if last.result == .connected || last.stage == .reply {
            return "Your Hub was reached, but then stopped answering. It may be busy or restarting."
        }
        let tried = ended[(ended.lastIndex { $0.result == .connected || $0.stage == .reply }.map { $0 + 1 } ?? 0)...]
        if tried.contains(where: { $0.result == .refused }) {
            return "A computer answered, but not as your Hub. The Hub may not be running, another computer may have its address now, or the Hub removed this device."
        }
        if tried.allSatisfy({ $0.endpoint.network == .home }) {
            return "Your Hub didn't answer. It may be off, or this device isn't on its home network, the only place where it can be reached."
        }
        return "Your Hub didn't answer on any address. It may be off, or not reachable from this network."
    }
}

extension LinkEndpoint {
    /// Whether this is the device itself, as for a Hub that runs on it.
    public var isThisComputer: Bool { LinkInterfaceAddress(interface: "", address: host).isLoopback }

    /// What every app calls this address's way to the Hub.
    public var way: String { isThisComputer ? "This computer" : network.title }
}

extension LinkEndpoint.Network {
    /// What every app calls this way to a Hub.
    public var title: String {
        switch self {
        case .home: "Home network"
        case .tailnet: "Tailscale"
        case .internet: "Internet"
        }
    }
}

extension HubRouteHistory.Network {
    /// What this device was connected with.
    public var title: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .cellular: "Mobile data"
        case .wired: "Cable"
        case .other: "Another network"
        case .unknown: "Unknown network"
        }
    }
}

extension HubRouteHistory.Attempt {
    /// What came of it, in plain words.
    public var outcome: String {
        let time = elapsed.map { $0 < .seconds(1) ? "\(Int($0 / .milliseconds(1))) ms" : "\(Int(($0 / .seconds(1)).rounded())) s" } ?? ""
        switch (stage, result) {
        case (.handshake, .waiting): return "Connecting…"
        case (.reply, .waiting): return "Waiting for an answer…"
        case (_, .connected): return "Reached in \(time)"
        case (_, .answered): return "Answered in \(time)"
        case (_, .unanswered): return "No answer after \(time)"
        case (_, .refused): return "Refused after \(time)"
        case (_, .cancelled): return "Stopped after \(time)"
        case (.handshake, .interrupted): return "Failed after \(time)"
        case (.reply, .interrupted): return "Stopped answering after \(time)"
        }
    }
}
