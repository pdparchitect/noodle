// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerContainers
import Foundation
import Glibc
import SurfaceWire
import XCTest

/// A Desktop's surface as the image's desktop-surface helper serves it, read and driven by ncomputerd as Noodle
/// Computer does on the Mac: only the tiles that changed arrive, and the picture keeps the rest.
final class DesktopSurfaceTests: XCTestCase {
    private func words(_ values: [UInt32]) -> Data { values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } } }

    func testFramesKeepWhatDidNotChangeAndInputGoesAsTheHelperTakesIt() async throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let guest = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        let ours = fds[0]
        let surface = DesktopSurfaceConnection { FileHandle(fileDescriptor: ours, closeOnDealloc: true) }

        // First: the whole 4x2 screen, red.
        let red = Data([0, 0, 255, 0])
        guest.write(words([4, 2, 1]) + words([0, 0, 4, 2]) + Data((0..<8).flatMap { _ in red }))
        let first = try await surface.frame()
        XCTAssertEqual(try guest.read(upToCount: 1), Data([1]), "A frame request")
        XCTAssertEqual(first.width, 4)
        XCTAssertEqual(first.height, 2)
        XCTAssertTrue(first.changed)
        XCTAssertEqual(Array(first.pixels[0..<4]), [0, 0, 255, 0])

        // Then only one blue pixel at (3, 1).
        guest.write(words([4, 2, 1]) + words([3, 1, 1, 1]) + Data([255, 0, 0, 0]))
        let second = try await surface.frame()
        _ = try guest.read(upToCount: 1)
        XCTAssertEqual(Array(second.pixels[(1 * 4 + 3) * 4..<(1 * 4 + 3) * 4 + 4]), [255, 0, 0, 0])
        XCTAssertEqual(Array(second.pixels[0..<4]), [0, 0, 255, 0], "The rest is kept")

        // Nothing new.
        guest.write(words([4, 2, 0]))
        let third = try await surface.frame()
        _ = try guest.read(upToCount: 1)
        XCTAssertFalse(third.changed)

        try await surface.send(.pointer(.down, x: 3.4, y: 1))
        XCTAssertEqual(try guest.read(upToCount: 10), Data([2, 1]) + words([3, 1]))
        // The secondary button's press, drag and release, which a helper that predates them takes as moves.
        try await surface.send(.secondary(.down, x: 5, y: 6))
        XCTAssertEqual(try guest.read(upToCount: 10), Data([2, 4]) + words([5, 6]))
        try await surface.send(.secondary(.up, x: 5, y: 6))
        XCTAssertEqual(try guest.read(upToCount: 10), Data([2, 6]) + words([5, 6]))
        try await surface.send(.key(.enter))
        XCTAssertEqual(try guest.read(upToCount: 5), Data([4]) + words([0xff0d]))
        try await surface.send(.text("hé"))
        XCTAssertEqual(try guest.read(upToCount: 8), Data([5]) + words([3]) + Data("hé".utf8))
        try await surface.send(.hold(key: "a", pressed: false))
        try await surface.send(.scroll(x: 1, y: 2, dx: 0, dy: -40))
        XCTAssertEqual(try guest.read(upToCount: 17), Data([3]) + words([1, 2, 0, UInt32(bitPattern: -40)]), "A release is dropped")
    }
}
