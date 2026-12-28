// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleBrand

@Suite struct AutomaticFaceTests {
    private func presentation(_ data: Data?) -> BotFacePresentation? {
        data.flatMap(BotFaces.face(for:))?.presentation
    }

    @Test func aNewBotsFaceFollowsItsNameUntilAPictureIsChosen() {
        var face = AutomaticFace()
        var picture: Data?
        face.follow(name: "Oscar", picture: &picture, isWorn: { _ in false })
        let oscar = picture
        #expect(presentation(oscar) == .masculine)

        // Renaming keeps a face that still suits the name, and changes one that does not.
        face.follow(name: "Owen", picture: &picture, isWorn: { _ in false })
        #expect(picture == oscar)
        face.follow(name: "Nora", picture: &picture, isWorn: { _ in false })
        #expect(presentation(picture) == .feminine)

        // Another generated name brings another face, even one that would still fit.
        let nora = picture
        face.follow(name: "Mia", picture: &picture, isWorn: { _ in false }, fresh: true)
        #expect(presentation(picture) == .feminine)
        #expect(picture != nora)

        // A picture chosen in the editor, symbol included, stays.
        picture = nil
        face.follow(name: "Oscar", picture: &picture, isWorn: { _ in false })
        #expect(picture == nil)
    }

    @Test func facesOtherBotsWearAreLeftForLast() {
        let men = BotFaces.all.filter { $0.presentation == .masculine }.map(\.imageData)
        let worn = Set(men.dropFirst())
        var face = AutomaticFace()
        var picture: Data?
        face.follow(name: "Oscar", picture: &picture, isWorn: worn.contains)
        #expect(picture == men[0])
    }
}
