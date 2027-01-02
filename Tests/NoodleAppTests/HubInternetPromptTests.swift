// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodletRuntime
import XCTest
@testable import Noodle

@MainActor final class HubInternetPromptTests: XCTestCase {
    typealias Consent = NoodletInternetConsent
    private let scope = Consent.Scope(hub: Data([1, 2]), person: UUID(), id: UUID())
    private var received: NoodletInternetProvenance { .received(hub: scope.hub, person: scope.person) }

    func testOnlyExplicitAnswersAreRemembered() async throws {
        let suite = "HubInternetPromptTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Consent(defaults: defaults)
        let prompt = HubInternetPrompt()
        let title = HubInternetPrompt.question("Orbit", from: "Sam")
        XCTAssertEqual(title, "Allow ‘Orbit’ from Sam to use the internet?")
        for choice: Consent.Decision? in [nil, .offline, .allow] {
            let request = Task {
                await store.request(for: scope, title: "Orbit") { await prompt.ask(title) }
            }
            for _ in 0..<100 where prompt.title == nil { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(prompt.title, title)
            prompt.resolve(choice)
            prompt.resolve(.allow)
            let result = await request.value
            XCTAssertEqual(result, choice)
            XCTAssertNil(prompt.title)
            XCTAssertEqual(store.decision(for: scope), choice)
            store.revoke(scope)
        }
    }

    func testPolicyBeforeLoading() throws {
        let suite = "HubInternetPromptTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Consent(defaults: defaults)
        let prompt = HubInternetPrompt()
        func access(_ provenance: NoodletInternetProvenance, id: UUID) -> NoodletInternetAccess? {
            prompt.access(provenance, id: id, name: "Orbit", sender: "Sam", consent: store) { XCTFail() }
        }
        XCTAssertNil(access(.unrestricted, id: scope.id))
        XCTAssertEqual(access(received, id: scope.id)?.allowed, false)
        XCTAssertNil(prompt.title)
        store.set(.allow, for: scope, title: "Old title")
        XCTAssertEqual(access(received, id: scope.id)?.allowed, true)
        XCTAssertEqual(access(received, id: UUID())?.allowed, false)
        XCTAssertEqual(access(.unresolved, id: scope.id)?.allowed, false)
        store.set(.offline, for: scope, title: "Orbit")
        XCTAssertEqual(access(received, id: scope.id)?.allowed, false)
        XCTAssertNil(prompt.title)
    }

    func testSettingsCancelsPendingSheetAndIgnoresLateAnswer() async throws {
        let suite = "HubInternetPromptTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Consent(defaults: defaults)
        let prompt = HubInternetPrompt()
        let request = Task {
            await store.request(for: scope, title: "Orbit") { await prompt.ask("Question") }
        }
        for _ in 0..<100 where prompt.title == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(prompt.title, "Question")
        store.set(.offline, for: scope, title: "Orbit")
        prompt.cancel()
        prompt.resolve(.allow)
        _ = await request.value
        XCTAssertNil(prompt.title)
        XCTAssertEqual(store.decision(for: scope), .offline)
    }

    func testSettingsEndsOnlyMatchingReceivedOpening() {
        func ends(_ provenance: NoodletInternetProvenance, id: UUID, prompt: Bool = false) -> Bool {
            let notice = Notification(name: Consent.changed, object: scope, userInfo: ["prompt": prompt])
            return HubInternetPrompt.endsOpening(notice, provenance: provenance, id: id)
        }
        XCTAssertTrue(ends(received, id: scope.id))
        XCTAssertFalse(ends(received, id: scope.id, prompt: true))
        XCTAssertFalse(ends(received, id: UUID()))
        XCTAssertFalse(ends(.unrestricted, id: scope.id))
        XCTAssertFalse(ends(.received(hub: Data([3]), person: scope.person), id: scope.id))
        XCTAssertFalse(ends(.received(hub: scope.hub, person: UUID()), id: scope.id))
    }
}
