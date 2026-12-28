// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

final class ProofpointTests: XCTestCase {
    private let tap = try! Proofpoint.preset.makeConnection(name: "Proofpoint TAP")

    func testTheLastHoursMessagesAndClicks() async throws {
        XCTAssertEqual(tap.endpoint.absoluteString, "https://tap-api-v2.proofpoint.com/v2")
        XCTAssertEqual(tap.tokenScheme, "Basic")
        let service = FakeService()
        service.answers["/v2/siem/all"] = (200, #"{"messagesDelivered":[{"messageTime":"2026-11-14T08:51:00Z","sender":"payroll@kestrel-logistlcs.example","recipient":["m.okafor@kestrel.example"],"subject":"Q4 payroll correction","senderIP":"203.0.113.77","threatsInfoMap":[{"threat":"https://payroll-kestrel.example/login","classification":"phish","threatStatus":"active"}]}],"messagesBlocked":[],"clicksPermitted":[{"clickTime":"2026-11-14T09:02:00Z","recipient":"m.okafor@kestrel.example","url":"https://payroll-kestrel.example/login","classification":"phish","clickIP":"198.51.100.20"}],"clicksBlocked":[]}"#)
        let events = try await callTool(Proofpoint.adapter, "siem-events", "{}", on: service, in: tap)
        XCTAssertFalse(events.isError, events.text)
        XCTAssertTrue(events.text.contains("Q4 payroll correction"), events.text)
        XCTAssertTrue(events.text.contains("clicked"), events.text)
        XCTAssertTrue(events.text.contains("m.okafor@kestrel.example"), events.text)
        XCTAssertEqual(queryItems(service.requests.first), ["format": "json", "sinceSeconds": "3600"])
        XCTAssertNotNil(PionAdapters.all["proofpoint"])
    }

    func testItsTriggerFindsThreatsThatGotThrough() async throws {
        // Delivered threats and permitted clicks reached people; blocked ones did not.
        let service = FakeService(), now = Date()
        service.answers["/v2/siem/all"] = (200, """
        {"messagesDelivered":[{"GUID":"m1","messageTime":"\(at(now, -600))"}],"messagesBlocked":[{"GUID":"b1","messageTime":"\(at(now, -500))"}],\
        "clicksPermitted":[{"id":"c1","clickTime":"\(at(now, -300))"}],"clicksBlocked":[{"id":"x1","clickTime":"\(at(now, -400))"}]}
        """)
        let threats = try await Proofpoint.adapter.alerts(since: now.addingTimeInterval(-1_800), connection: tap, access: service)
        XCTAssertEqual(threats.map(\.id), ["c1", "m1"])
        XCTAssertEqual(service.requests.count, 1)
        let seconds = try XCTUnwrap(queryItems(service.requests.last)["sinceSeconds"].flatMap(Int.init))
        XCTAssertTrue((1_800...1_802).contains(seconds), "\(seconds)")
        XCTAssertEqual(Proofpoint.adapter.watchedTool, "siem-events")
        // A quiet check must fit the hour one request may ask for, as checks every five minutes share 1,800 requests a day.
        XCTAssertLessThanOrEqual(Proofpoint.adapter.alertLookBack + 300, 3_600)
    }

    private func at(_ now: Date, _ seconds: TimeInterval) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(seconds)) }

    /// The time each request covered, oldest first.
    private func windows(_ service: FakeService, now: Date) throws -> [(from: Date, to: Date)] {
        try service.requests.map { request in
            let query = queryItems(request)
            if let seconds = query["sinceSeconds"].flatMap(Double.init) { return (now.addingTimeInterval(-seconds), now) }
            let ends = try XCTUnwrap(query["interval"]).split(separator: "/").map { ISO8601DateFormatter().date(from: String($0)) }
            return (try XCTUnwrap(ends[0]), try XCTUnwrap(ends[1]))
        }.sorted { $0.from < $1.from }
    }

    /// Proofpoint gives an hour a request and keeps seven days, so a check after the Mac slept or Pion was closed reads
    /// all it missed, an hour at a time.
    func testACheckAfterALongGapReadsAllOfIt() async throws {
        let quiet = #"{"messagesDelivered":[],"messagesBlocked":[],"clicksPermitted":[],"clicksBlocked":[]}"#
        for (hours, reached) in [(5.0, 5.0), (60, 60), (400, 167.9)] {
            let service = FakeService(), now = Date()
            service.answers["/v2/siem/all"] = (200, quiet)
            _ = try await Proofpoint.adapter.alerts(since: now.addingTimeInterval(-hours * 3_600), connection: tap, access: service)
            let read = try windows(service, now: now)
            XCTAssertLessThanOrEqual(try XCTUnwrap(read.first?.from), now.addingTimeInterval(-reached * 3_600 + 2), "\(hours) hours")
            XCTAssertGreaterThan(try XCTUnwrap(read.first?.from), now.addingTimeInterval(-7 * 86_400), "Proofpoint keeps seven days")
            for (earlier, later) in zip(read, read.dropFirst()) { XCTAssertLessThanOrEqual(later.from, earlier.to, "nothing between requests is missed") }
            for window in read { XCTAssertTrue((30...3_601).contains(window.to.timeIntervalSince(window.from)), "\(window)") }
            XCTAssertLessThanOrEqual(read.count, Int(reached.rounded(.up)) + 1)
        }
    }

    /// Proofpoint's time range is when it recorded something, so mail it finds to be a threat hours after delivery comes
    /// with its delivery time: that is raised too, dated within what was read, and once.
    func testMailFoundToBeAThreatLongAfterDeliveryIsRaisedOnce() async throws {
        let service = FakeService(), now = Date(), since = now.addingTimeInterval(-1_800)
        service.answers["/v2/siem/all"] = (200, #"{"messagesDelivered":[{"GUID":"late","messageTime":"2026-11-19T09:11:00.000Z"}],"clicksPermitted":[]}"#)
        let first = try await Proofpoint.adapter.alerts(since: since, connection: tap, access: service)
        XCTAssertEqual(first.map(\.id), ["late"])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(first.first?.time), since.addingTimeInterval(-1), "an older time is taken for something already seen")
        let second = try await Proofpoint.adapter.alerts(since: since.addingTimeInterval(300), connection: tap, access: service)
        XCTAssertEqual(second.map(\.id), [], "the same message is not news again")
    }

    /// Agents can read the window a wake names, however old, and are told what a result leaves out.
    func testSIEMEventsReadsAnEarlierWindowAndSaysWhatItLeftOut() async throws {
        let service = FakeService(), now = Date()
        let messages = (0..<45).map { #"{"GUID":"m\#($0)","messageTime":"2026-11-14T08:51:00Z","subject":"Invoice \#($0)"}"# }.joined(separator: ",")
        service.answers["/v2/siem/all"] = (200, #"{"messagesDelivered":[\#(messages)],"messagesBlocked":[],"clicksPermitted":[],"clicksBlocked":[]}"#)
        let events = try await callTool(Proofpoint.adapter, "siem-events", #"{"since":"\#(at(now, -50 * 3_600))","until":"\#(at(now, -47 * 3_600))"}"#, on: service, in: tap)
        XCTAssertFalse(events.isError, events.text)
        XCTAssertEqual(service.requests.count, 3)
        XCTAssertTrue(service.requests.allSatisfy { queryItems($0)["interval"] != nil })
        XCTAssertEqual((events.structured?["messagesDelivered"] as? [Any])?.count, 45, "the same message read twice counts once")
        XCTAssertTrue(events.text.contains("5 more"), events.text)
        for wrong in [#"{"since":"\#(at(now, -8 * 86_400))","until":"\#(at(now, -7.5 * 86_400))"}"#, #"{"since":"\#(at(now, -30 * 3_600))"}"#,
                      #"{"since":"\#(at(now, -3_600))","until":"\#(at(now, -7_200))"}"#] {
            let refused = try await callTool(Proofpoint.adapter, "siem-events", wrong, on: service, in: tap)
            XCTAssertTrue(refused.isError, wrong)
        }
    }

    func testItsSkillSaysWhatProofpointLeavesOut() {
        let skill = Proofpoint.preset.defaultInstructions
        for said in ["## Caveats", "seven days", "24 hours", "1,800"] { XCTAssertTrue(skill.contains(said), said) }
    }

    func testCheckAccessReadsTheLastMinuteOnce() async throws {
        let service = FakeService()
        service.answers["/v2/siem/all"] = (200, #"{"queryEndTime":"2026-11-25T10:00:00Z","messagesDelivered":[],"messagesBlocked":[{"GUID":"g1"}],"clicksPermitted":[],"clicksBlocked":[]}"#)
        let access = try await callTool(Proofpoint.adapter, "check-access", "{}", on: service, in: tap)
        XCTAssertFalse(access.isError, access.text)
        XCTAssertTrue(access.text.contains("✓ SIEM API: 1 threat message and 0 clicks in the last minute"), access.text)
        XCTAssertEqual(service.requests.count, 1)
        XCTAssertEqual(queryItems(service.requests.first)["sinceSeconds"], "60")
    }

    func testCheckAccessSaysWhatToChangeWhenProofpointRefusesTheCredential() async throws {
        let service = FakeService()
        service.answers["/v2/siem/all"] = (401, "Unauthorized")
        let wrong = try await callTool(Proofpoint.adapter, "check-access", "{}", on: service, in: tap)
        XCTAssertTrue(wrong.text.contains("✗ SIEM API: Proofpoint did not accept the service principal and secret"), wrong.text)
        XCTAssertTrue(wrong.text.contains("Connected Applications"), wrong.text)
        service.answers["/v2/siem/all"] = (429, "Too many requests")
        let limited = try await callTool(Proofpoint.adapter, "check-access", "{}", on: service, in: tap)
        XCTAssertTrue(limited.text.contains("1,800 requests in the last 24 hours"), limited.text)
    }
}
