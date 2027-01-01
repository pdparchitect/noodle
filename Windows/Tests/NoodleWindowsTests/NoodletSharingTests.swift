// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Testing
@testable import NoodleWindowsApp

@MainActor struct NoodletSharingTests {
    @Test func clearingSelectionDoesNotShareWithEveryone() throws {
        let guest = UUID()
        typealias Audience = NoodletSharing.Audience
        #expect(Audience.choice(everyone: false, selected: []) == nil)
        #expect(Audience.choice(everyone: false, selected: [guest])?.ids == [guest])
        let all = try #require(Audience.choice(everyone: true, selected: [guest]))
        #expect(all.ids == nil)
        let ownerOnly = try #require(Audience.choice(everyone: true, selected: [], removingOnly: true))
        #expect(ownerOnly.ids == [])
        #expect(Audience.choice(everyone: true, selected: [guest], removingOnly: true)?.ids == [guest])
    }

    @Test func withdrawnDuringPreparationCannotBecomeANewShare() async throws {
        let id = UUID()
        let payload = try NoodletSharing.Audience.update.payload(source: id, files: ["index.html": Data()])
        var published = false
        var rejected = false
        do {
            try await LinkNoodletUpload.send(payload) { request in
                guard case .shareNoodlet(let piece) = request else { throw LinkError("Unexpected request") }
                let update = try JSONDecoder().decode(LinkNoodletShare.self, from: piece.data)
                #expect(update.sourceID == id)
                // The copy is gone. The Hub now checks the audience as for a new share.
                if update.people == [] { throw LinkError("Choose other people on this Hub.") }
                published = true
                return .done
            } progress: { _ in Issue.record("The Hub did not acknowledge this update.") }
        } catch let error as LinkError {
            rejected = error.message == "Choose other people on this Hub."
        }
        #expect(rejected && !published)
    }

    @Test func requiresExplicitOptIn() throws {
        #expect(throws: LinkError.self) { try NoodletSharing.checkSupport(nil) }
        #expect(throws: LinkError.self) { try NoodletSharing.checkSupport(false) }
        try NoodletSharing.checkSupport(true)
    }

    @Test func updateFindsOnlyOurCopyAndPreservesItsAudience() {
        let me = UUID(), guest = UUID(), source = UUID()
        func copy(_ owner: UUID, _ original: UUID, mine: Bool) -> LinkKeptNoodlet {
            var item = LinkKeptNoodlet(id: UUID(), manifest: Data())
            item.share = .init(ownerID: owner, ownerName: "Ada", sourceID: original, isOwner: mine, people: [guest])
            return item
        }
        let others = [copy(guest, source, mine: false), copy(me, UUID(), mine: true), copy(me, source, mine: false)]
        #expect(NoodletSharing.ownedCopy(of: source, in: others, by: me) == nil)
        let all = others + [copy(me, source, mine: true)]
        #expect(NoodletSharing.ownedCopy(of: source, in: all, by: me)?.people == [guest])
    }
}
