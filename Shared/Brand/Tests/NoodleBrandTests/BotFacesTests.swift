// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleBrand

@Suite struct BotFacesTests {
    @Test func everyFaceLoadsAndBothPresentationsHaveSome() {
        #expect(BotFaces.all.count == 149)
        #expect(BotFaces.all.allSatisfy { !$0.imageData.isEmpty })
        #expect(BotFaces.all.contains { $0.presentation == .feminine })
        #expect(BotFaces.all.contains { $0.presentation == .masculine })
        #expect(Set(BotFaces.all.map(\.imageData)).count == BotFaces.all.count)
    }

    @Test func generatedNamesSaySuitWhichFaces() {
        #expect(BotNameGenerator.presentation(of: "Ada") == .some(.feminine))
        #expect(BotNameGenerator.presentation(of: "oscar") == .some(.masculine))
        #expect(BotNameGenerator.presentation(of: "Alex") == .some(nil))
        #expect(BotNameGenerator.presentation(of: "Alfred") == nil)
        #expect(BotNameGenerator.presentation(of: "Clever Otter") == .some(nil))
    }

    @Test func aFaceMatchesTheNameAndSkipsFacesInUse() {
        for _ in 0..<20 {
            let face = BotFaces.random(for: .masculine, avoiding: [])
            #expect(face.flatMap(BotFaces.face(for:))?.presentation == .masculine)
        }
        let women = BotFaces.all.filter { $0.presentation == .feminine }.map(\.imageData)
        let free = women[0]
        let used = Set(women.dropFirst())
        #expect(BotFaces.random(for: .feminine, avoiding: used) == free)
        // Once every fitting face is taken, faces repeat rather than run out.
        #expect(BotFaces.random(for: .feminine, avoiding: Set(women)).map { women.contains($0) } == true)
    }

    @Test func facesForSeveralNamesSuitThemAndAreNeverSharedWhileAnyIsLeft() {
        let men = BotFaces.all.filter { $0.presentation == .masculine }.map(\.imageData)
        // All but two men are worn; a name nobody knows takes any face.
        let faces = BotFaces.faces(for: ["Oscar", "Theo", "Ada", "Alfred"], avoiding: Set(men.dropFirst(2)))
        #expect(Set(faces[0...1].compactMap { $0 }) == Set(men.prefix(2)))
        #expect(faces[2].flatMap(BotFaces.face(for:))?.presentation == .feminine)
        #expect(Set(faces.compactMap { $0 }).count == 4)
        // Someone who knows the name says who it reads as.
        let alfred = BotFaces.faces(for: ["Alfred"], avoiding: []) { $0 == "Alfred" ? .masculine : nil }
        #expect(alfred[0].flatMap(BotFaces.face(for:))?.presentation == .masculine)
        // More bots than faces: every one still gets one.
        let crowd = BotFaces.faces(for: Array(repeating: "Alfred", count: BotFaces.all.count + 5), avoiding: [])
        #expect(crowd.allSatisfy { $0 != nil })
        #expect(Set(crowd.compactMap { $0 }).count == BotFaces.all.count)
    }

    @Test func aChosenFaceStaysWhileItStillFitsTheName() {
        let woman = BotFaces.all.first { $0.presentation == .feminine }!.imageData
        #expect(BotFaces.fits(woman, presentation: .feminine))
        #expect(BotFaces.fits(woman, presentation: nil))
        #expect(!BotFaces.fits(woman, presentation: .masculine))
        #expect(!BotFaces.fits(Data([1, 2, 3]), presentation: nil))
    }
}
