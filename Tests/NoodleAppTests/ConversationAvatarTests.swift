// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleCore
import SwiftUI
import XCTest
@testable import Noodle

final class ConversationAvatarTests: XCTestCase {
    @MainActor func testIdleAvatarKeepsTheFrontPortraitOpaqueAtTheOverlap() throws {
        func portrait(_ color: Color) throws -> Data {
            let image = try XCTUnwrap(ImageRenderer(content: color.frame(width: 72, height: 72)).cgImage)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        }
        let participants = [
            AgentRecord(displayName: "Back", avatarImageData: try portrait(.blue)),
            AgentRecord(displayName: "Front", avatarImageData: try portrait(.green)),
        ]
        let size: CGFloat = 60
        let avatar = ConversationAvatar(participants: participants, isGroup: true, size: size)
            .runtimeLook(.idle, size: size)
            .background(.black)
        let renderer = ImageRenderer(content: avatar.environment(\.displayScale, 2))
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        let overlap = try XCTUnwrap(bitmap.colorAt(x: 60, y: 60)?.usingColorSpace(.sRGB))
        let front = try XCTUnwrap(bitmap.colorAt(x: 76, y: 76)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(front.redComponent, 0.1)
        XCTAssertEqual(overlap.redComponent, front.redComponent, accuracy: 0.01)
        XCTAssertEqual(overlap.redComponent, overlap.greenComponent, accuracy: 0.01)
        XCTAssertEqual(overlap.redComponent, overlap.blueComponent, accuracy: 0.01)
    }

    /// Member pictures off the pixel grid get resampled and look soft.
    func testGroupMembersSitOnWholePixels() {
        for scale: CGFloat in [1, 2] {
            for size: CGFloat in [20, 28, 42, 88] {
                for count in 1...3 {
                    for frame in ConversationAvatar.memberFrames(count: count, size: size, scale: scale) {
                        for value in [frame.minX, frame.minY, frame.width, frame.height] {
                            XCTAssertEqual(value * scale, (value * scale).rounded(),
                                "size \(size), \(count) members, scale \(scale): \(frame)")
                        }
                    }
                }
            }
        }
    }

    /// Two members sit diagonally across the middle, each as large as the circle allows.
    func testTwoMembersSitDiagonallyInsideTheCircle() {
        for size: CGFloat in [20, 28, 42, 88] {
            let frames = ConversationAvatar.memberFrames(count: 2, size: size, scale: 2)
            XCTAssertLessThan(frames[0].midX, frames[1].midX)
            XCTAssertLessThan(frames[0].midY, frames[1].midY)
            XCTAssertEqual((frames[0].midX + frames[1].midX) / 2, size / 2, accuracy: 0.5, "size \(size)")
            XCTAssertEqual((frames[0].midY + frames[1].midY) / 2, size / 2, accuracy: 0.5, "size \(size)")
            for frame in frames {
                let reach = hypot(frame.midX - size / 2, frame.midY - size / 2) + frame.width / 2
                XCTAssertLessThanOrEqual(reach, size / 2 + 0.5, "size \(size): \(frame)")
                XCTAssertGreaterThanOrEqual(frame.width, size * 0.58, "size \(size): \(frame)")
            }
        }
    }

    /// A group with one bot shows it where the first of two sits, off the middle, so it doesn't read as the bot's own picture.
    func testOneMemberSitsWhereTheFirstOfTwoDoes() {
        for size: CGFloat in [20, 28, 42, 88] {
            let one = ConversationAvatar.memberFrames(count: 1, size: size, scale: 2)
            XCTAssertEqual(one, [ConversationAvatar.memberFrames(count: 2, size: size, scale: 2)[0]], "size \(size)")
            XCTAssertLessThan(one[0].midX, size / 2, "size \(size)")
            XCTAssertLessThan(one[0].midY, size / 2, "size \(size)")
        }
    }
}
