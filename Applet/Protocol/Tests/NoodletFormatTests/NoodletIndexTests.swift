// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if !os(Windows)
import Foundation
import NoodletFormat
import XCTest

final class NoodletIndexTests: XCTestCase {
    func testGearV1VectorsAndReadBoundaries() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("game.bin")
        var state: UInt32 = 123
        var bytes = Data()
        for _ in 0..<(2 * 1024 * 1024 + 417) {
            state = state &* 1664525 &+ 1013904223
            bytes.append(UInt8(state >> 24))
        }
        try bytes.write(to: url)
        let file = try NoodletIndex.file("game.bin", in: root)
        XCTAssertEqual(file.parts.map(\.byteCount), [367464, 555068, 263350, 683901, 166071, 61715])
        XCTAssertEqual(file.sha256, "82506019e3db440ad3234df1c801e733f70805854621e4abbf38270d45ef0494")
        var offset = 0
        for part in file.parts {
            XCTAssertEqual(part.sha256, NoodletIndex.sha256(bytes.subdata(in: offset..<(offset + part.byteCount))))
            offset += part.byteCount
        }
        XCTAssertEqual(offset, bytes.count)
        let index = NoodletIndex(files: [file]), data = try index.encoded()
        XCTAssertEqual(try NoodletIndex.verified(data, digest: NoodletIndex.sha256(data), revision: index.revision, byteCount: bytes.count), index)
        XCTAssertThrowsError(try NoodletIndex.verified(data, digest: "bad", revision: index.revision, byteCount: bytes.count))
        for n in [0, 1, 1048576, 1048577] {
            try Data(repeating: 0, count: n).write(to: url)
            let entry = try NoodletIndex.file("game.bin", in: root)
            XCTAssertEqual(entry.parts.map(\.byteCount), n <= 1048576 ? [] : [1048576, 1])
            XCTAssertEqual(entry.units.reduce(0) { $0 + $1.byteCount }, n)
        }
    }
}
#endif
