// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletRuntime
import XCTest

@MainActor final class InternetConsentTests: XCTestCase {
    private typealias Consent = NoodletInternetConsent

    private func fixture() -> Consent {
        let name = UUID().uuidString
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return Consent(defaults: UserDefaults(suiteName: name)!)
    }

    func testBothChoicesBelongToOnePersonOnOneHubForOneCopy() async {
        let store = fixture(), person = UUID(), id = UUID(), hub = Data([1])
        let first = Consent.Scope(hub: hub, person: person, id: id)
        let second = Consent.Scope(hub: hub, person: person, id: UUID())
        let otherHub = Consent.Scope(hub: Data([2]), person: person, id: id)
        let otherPerson = Consent.Scope(hub: hub, person: UUID(), id: id)
        store.set(.allow, for: first, title: "Game")
        for scope in [second, otherHub, otherPerson] {
            XCTAssertNil(store.decision(for: scope))
            store.set(.offline, for: scope, title: "Game")
        }
        for scope in [first, second] {
            let revision = await store.request(for: scope, title: "New title") {
                XCTFail("An update is still the same copy")
                return nil
            }
            XCTAssertEqual(revision, scope == first ? .allow : .offline)
        }
        store.revoke(first)
        XCTAssertNil(store.decision(for: first))
        XCTAssertEqual(store.decision(for: second), .offline)
        store.revoke(hub: hub, person: person)
        XCTAssertEqual(Set(store.all.map(\.scope)), [otherPerson, otherHub])
    }

    func testPromptAndSettingsNotifyAndPersistBothChoices() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = Consent(defaults: defaults), scope = Consent.Scope(hub: Data([2]), person: UUID(), id: UUID())
        var events: [Bool] = []
        let token = NotificationCenter.default.addObserver(forName: Consent.changed, object: nil, queue: nil) { note in
            guard note.object as? Consent.Scope == scope, let fromPrompt = note.userInfo?["prompt"] as? Bool else { return }
            MainActor.assumeIsolated { events.append(fromPrompt) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let answer = await store.request(for: scope, title: "Book") { .allow }
        XCTAssertEqual(answer, .allow)
        let reopened = Consent(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        XCTAssertEqual(reopened.decision(for: scope), .allow)
        reopened.set(.offline, for: scope, title: "Book")
        XCTAssertEqual(store.decision(for: scope), .offline)
        reopened.revoke(scope)
        XCTAssertNil(store.decision(for: scope))
        XCTAssertEqual(events, [true, false, false])
    }

    func testDismissalIsUnsavedAndConcurrentRequestsAskOnlyOnce() async {
        let store = fixture(), scope = Consent.Scope(hub: Data([1]), person: UUID(), id: UUID())
        let dismissed = await store.request(for: scope, title: "Book") { nil }
        XCTAssertNil(dismissed)
        XCTAssertTrue(store.all.isEmpty)
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (resume, answer) = AsyncStream<Void>.makeStream()
        let first = Task { await store.request(for: scope, title: "Book") {
            signal.finish()
            for await _ in resume {}
            return .offline
        } }
        for await _ in entered {}
        let second = Task { await store.request(for: scope, title: "Book") {
            XCTFail("Duplicate prompt")
            return .allow
        } }
        await Task.yield()
        answer.finish()
        let one = await first.value, two = await second.value
        XCTAssertEqual(one, .offline)
        XCTAssertEqual(two, .offline)
        XCTAssertEqual(store.all.count, 1)
    }

    func testSettingsRevocationAndCancellationWinOverLateAnswers() async {
        let store = fixture(), scope = Consent.Scope(hub: Data([1]), person: UUID(), id: UUID())
        for operation in ["settings", "revoke", "leave", "cancel"] {
            let (entered, signal) = AsyncStream<Void>.makeStream()
            let (resume, answer) = AsyncStream<Void>.makeStream()
            let task = Task { await store.request(for: scope, title: "Book") {
                signal.finish()
                for await _ in resume {}
                return .allow
            } }
            for await _ in entered {}
            switch operation {
            case "settings": store.set(.offline, for: scope, title: "Book")
            case "revoke": store.revoke(scope)
            case "leave": store.revoke(hub: scope.hub, person: scope.person)
            default: task.cancel()
            }
            answer.finish()
            let result = await task.value
            XCTAssertEqual(result, operation == "settings" ? .offline : nil)
            XCTAssertEqual(store.decision(for: scope), result)
            store.revoke(scope)
        }
    }
}
