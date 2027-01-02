// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@testable import HubLink
import HubWire
import XCTest

/// What every app says about how it reaches a Hub, or why it can't.
final class HubConnectionWordsTests: XCTestCase {
    private let home = [LinkEndpoint(host: "Mac-mini.local", port: 38_415), LinkEndpoint(host: "192.168.1.20", port: 38_415)]
    private let tailnet = [LinkEndpoint(host: "mac-mini.tail1234.ts.net", port: 38_415), LinkEndpoint(host: "100.101.1.2", port: 38_415)]

    private func reason(_ history: HubRouteHistory, isConnected: Bool = false, isOnline: Bool = true) -> String {
        HubTroubleshooting.reason(for: history.attempts, isConnected: isConnected, isOnline: isOnline)
    }

    func testTheReasonFollowsWhatWasTriedSinceTheHubLastAnswered() {
        let history = HubRouteHistory(), internet = LinkEndpoint(host: "203.0.113.9", port: 38_415)
        XCTAssertEqual(reason(history), "Noodle hasn't tried to reach your Hub yet.")
        history.begin(home[1], .handshake).finish(.connected)
        XCTAssertEqual(reason(history), "Your Hub was reached, but then stopped answering. It may be busy or restarting.")
        history.begin(home[1], .reply).finish(.answered)
        XCTAssertEqual(reason(history, isConnected: true), "Your Hub answers over your home network.")
        XCTAssertEqual(reason(history), "Your Hub answered last time, but isn't connected now. Noodle tries again by itself.")
        let waiting = history.begin(home[1], .handshake)
        XCTAssertEqual(reason(history), "Noodle is trying to reach your Hub.")
        waiting.finish(.unanswered)
        XCTAssertEqual(reason(history), "Your Hub didn't answer. It may be off, or this device isn't on its home network, the only place where it can be reached.")
        history.begin(internet, .handshake).finish(.unanswered)
        history.begin(tailnet[1], .handshake).finish(.cancelled)
        XCTAssertEqual(reason(history), "Your Hub didn't answer on any address. It may be off, or not reachable from this network.")
        history.begin(home[1], .handshake).finish(.refused)
        XCTAssertTrue(reason(history).hasPrefix("A computer answered, but not as your Hub. The Hub may not be running,"))
        XCTAssertEqual(reason(history, isOnline: false), "This device is offline.")
    }

    /// Joining also tries this computer, in case the Hub runs on it. Nothing there is no reason.
    func testThisComputerDecidesNothingWhileOtherAddressesWereTried() {
        let history = HubRouteHistory(), here = LinkEndpoint(host: "127.0.0.1", port: 38_415)
        history.begin(here, .handshake).finish(.refused)
        XCTAssertTrue(reason(history).hasPrefix("A computer answered, but not as your Hub."))
        history.begin(LinkEndpoint(host: "203.0.113.9", port: 38_415), .handshake).finish(.unanswered)
        history.begin(home[1], .handshake).finish(.unanswered)
        history.begin(here, .handshake).finish(.refused)
        XCTAssertEqual(reason(history), "Your Hub didn't answer on any address. It may be off, or not reachable from this network.")
        XCTAssertTrue(history.report().hasSuffix("This computer"), history.report())
        history.begin(here, .reply).finish(.answered)
        XCTAssertEqual(reason(history, isConnected: true), "Your Hub answers on this computer.")
    }

    func testEachAttemptSaysWhatCameOfIt() {
        let history = HubRouteHistory()
        let all: [(HubRouteHistory.Stage, HubRouteHistory.Result, String)] = [
            (.handshake, .connected, "Reached in "), (.handshake, .unanswered, "No answer after "), (.handshake, .refused, "Refused after "),
            (.handshake, .cancelled, "Stopped after "), (.handshake, .interrupted, "Failed after "), (.reply, .answered, "Answered in "),
            (.reply, .interrupted, "Stopped answering after ")]
        for (stage, result, _) in all { history.begin(home[0], stage).finish(result) }
        for (attempt, expected) in zip(history.attempts, all) {
            XCTAssertTrue(attempt.outcome.hasPrefix(expected.2) && attempt.outcome.hasSuffix(" ms"), attempt.outcome)
        }
        _ = history.begin(home[0], .handshake)
        XCTAssertEqual(history.attempts.last?.outcome, "Connecting…")
    }

    /// People paste it into public issues.
    func testTheReportNamesNobodyAndNoAddress() {
        let history = HubRouteHistory()
        history.setNetwork(.wifi)
        history.begin(home[0], .handshake).finish(.unanswered)
        history.begin(tailnet[0], .handshake).finish(.unanswered)
        let report = history.report(app: "Noodle 1.0 for Windows", reason: reason(history))
        XCTAssertTrue(report.hasPrefix("Noodle 1.0 for Windows\n\nYour Hub didn't answer on any address."), report)
        XCTAssertTrue(report.contains("wifi Address 1 handshake unanswered") && report.hasSuffix("Tailscale"), report)
        for secret in ["Mac-mini", "mac-mini", "tail1234", "38415"] { XCTAssertFalse(report.contains(secret), secret) }
        XCTAssertTrue(HubRouteHistory().report(app: "Noodle", reason: "Offline.").hasSuffix("No attempts yet."))
    }

    func testATailscaleAddressOfThisDevicePutsItOnATailnet() {
        func on(_ address: String) -> Bool { HubTroubleshooting.isOnTailnet([LinkInterfaceAddress(interface: "Ethernet", address: address)]) }
        XCTAssertTrue(on("100.101.1.2"))
        XCTAssertTrue(on("fd7a:115c:a1e0::1"))
        XCTAssertFalse(on("192.168.1.20"))
        XCTAssertFalse(HubTroubleshooting.isOnTailnet([]))
    }
}
