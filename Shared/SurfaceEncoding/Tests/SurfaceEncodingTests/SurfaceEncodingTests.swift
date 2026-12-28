// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(Glibc)
import Glibc
#endif
import SurfaceEncoding
import SurfaceWire
import XCTest

/// What a live view and a preview carry: H.264 in the form Noodle Computer's own encoder gives the Mac's viewers,
/// parameter sets apart and each NAL unit with its length before it, and JPEG stills.
final class SurfaceEncodingTests: XCTestCase {
    /// openh264 writes NAL units with start codes; viewers take parameter sets apart and the rest length-prefixed.
    func testAnnexBBecomesParameterSetsAndALengthPrefixedSample() {
        let sps = Data([0x67, 1, 2]), pps = Data([0x68, 3]), slice = Data([0x65, 9, 9, 9])
        let stream = Data([0, 0, 0, 1]) + sps + Data([0, 0, 1]) + pps + Data([0, 0, 0, 1]) + slice
        let split = H264Frame(annexB: stream, keyFrame: true)
        XCTAssertEqual(split.parameterSets, [sps, pps])
        XCTAssertEqual(split.sample, Data([0, 0, 0, 4]) + slice)
        XCTAssertTrue(split.keyFrame)
    }

    @MainActor func testOpenH264TurnedOffIsNeitherDownloadedNorUsed() async throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: data) }
        let codec = OpenH264(data: data, allowed: false,
                             download: .init(url: data.appendingPathComponent("nowhere.bz2"), sha256: String(repeating: "0", count: 64)),
                             service: "ncomputerd")
        do {
            try await codec.ready()
            XCTFail("Turned off, it is not ready")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "Live views are off on this machine: ncomputerd.yaml has openh264: false, which keeps ncomputerd from downloading and using Cisco's OpenH264.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: codec.file.path))
    }

    /// Only the file whose checksum Cisco publishes is kept: anything else is thrown away and never loaded.
    @MainActor func testADownloadThatIsNotCiscosIsThrownAway() async throws {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: data) }
        let impostor = data.appendingPathComponent("libopenh264.so")
        try Data("not Cisco's".utf8).write(to: impostor)
        let packed = Process()
        packed.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        packed.arguments = ["bzip2", "-k", impostor.path]
        try packed.run()
        packed.waitUntilExit()
        XCTAssertEqual(packed.terminationStatus, 0)
        let codec = OpenH264(data: data, allowed: true,
                             download: .init(url: data.appendingPathComponent("libopenh264.so.bz2"), sha256: String(repeating: "0", count: 64)),
                             service: "nappletd")
        do {
            try await codec.fetch()
            XCTFail("A file that is not Cisco's is refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The OpenH264 download did not match the checksum Cisco publishes, so nappletd did not use it.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: codec.file.path))
    }

    @MainActor func testAFileThatIsNotTheLibraryIsNotLoaded() throws {
        let junk = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".so")
        try Data("junk".utf8).write(to: junk)
        defer { try? FileManager.default.removeItem(at: junk) }
        XCTAssertThrowsError(try OpenH264(data: junk, allowed: true, download: nil, service: "ncomputerd").load(junk)) {
            XCTAssertEqual($0.localizedDescription, "ncomputerd could not load Cisco's OpenH264 from \(junk.path).")
        }
    }

    @MainActor func testItEncodesAPictureAndOnlyWhatChangesAfterwards() throws {
        _ = try ciscosOpenH264()
        let width = 320, height = 200
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height { for x in 0..<width { pixels[(y * width + x) * 4] = UInt8(x % 256); pixels[(y * width + x) * 4 + 1] = UInt8(y) } }
        let encoder = try H264Encoder(width: width, height: height, fps: 30, bitRate: 2_000_000)
        let first = try XCTUnwrap(try encoder.encode(pixels, stride: width * 4, keyFrame: true, at: 0))
        XCTAssertTrue(first.keyFrame)
        XCTAssertEqual(first.parameterSets.map { $0.first.map { $0 & 0x1f } }, [7, 8], "SPS then PPS")
        XCTAssertGreaterThan(first.sample.count, 4)
        let second = try encoder.encode(pixels, stride: width * 4, keyFrame: false, at: 0.033)
        if let second {
            XCTAssertFalse(second.keyFrame)
            XCTAssertEqual(second.parameterSets, [])
            XCTAssertLessThan(second.sample.count, first.sample.count, "An unchanged picture costs little")
        }
        let asked = try XCTUnwrap(try encoder.encode(pixels, stride: width * 4, keyFrame: true, at: 0.066))
        XCTAssertTrue(asked.keyFrame, "A viewer that joins gets a key frame when it asks")
    }

    func testAStillIsAJPEG() throws {
        let pixels = [UInt8](repeating: 200, count: 64 * 48 * 4)
        let jpeg = try XCTUnwrap(JPEG.encode(pixels, width: 64, height: 48, stride: 64 * 4, quality: 90))
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(Array(jpeg.suffix(2)), [0xFF, 0xD9])
    }

    /// A viewer that joins gets a key frame of the picture, sized in points, and what it does reaches the surface.
    @MainActor func testAViewerGetsAKeyFrameAndWhatItDoesReachesTheSurface() async throws {
        _ = try ciscosOpenH264()
        let (width, height) = (320, 200)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) { pixels[index] = UInt8(index / 4 % 256) }
        var applied: [SurfaceInput] = []
        let streamer = SurfaceStreamer(capture: { SurfaceFrame(width: width, height: height, pixels: pixels, changed: true) },
                                       points: { (Double($0.width) / 2, Double($0.height) / 2) },
                                       apply: { applied.append($0) })
        var watching: [Bool] = []
        streamer.watchingChanged = { watching.append($0) }
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let ours = SurfaceSocket(fd: fds[0]), theirs = SurfaceSocket(fd: fds[1])
        streamer.attach(ours)
        XCTAssertTrue(streamer.isWatched)
        var frames = theirs.frames.makeAsyncIterator()
        let next = await frames.next()
        let first = try XCTUnwrap(next)
        let packet = try XCTUnwrap(SurfacePacket.decode(first)?.first)
        XCTAssertTrue(packet.keyFrame)
        XCTAssertEqual(packet.width, 160)
        XCTAssertEqual(packet.height, 100)
        XCTAssertEqual(packet.parameterSets.count, 2)

        theirs.send(SurfaceControl.input(.pointer(.down, x: 10, y: 20)).encoded)
        let deadline = ContinuousClock.now + .seconds(5)
        while applied.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(applied, [.pointer(.down, x: 10, y: 20)])
        XCTAssertEqual(watching, [true])
        theirs.close()
        let gone = ContinuousClock.now + .seconds(5)
        while streamer.isWatched, ContinuousClock.now < gone { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(streamer.isWatched)
        XCTAssertEqual(watching, [true, false], "Told when the last viewer leaves")
        streamer.stop()
    }

    /// Live views' codec, loaded from Cisco's own build as the services download it, named by OPENH264: CI fetches it
    /// before the tests, which never reach the network themselves. Without it, what needs it is skipped.
    @MainActor private func ciscosOpenH264() throws -> OpenH264 {
        guard let path = ProcessInfo.processInfo.environment["OPENH264"] else {
            throw XCTSkip("Set OPENH264 to Cisco's libopenh264 \(OpenH264.version) to encode.")
        }
        let codec = OpenH264(data: FileManager.default.temporaryDirectory, allowed: true, download: nil, service: "nappletd")
        try codec.load(URL(fileURLWithPath: path))
        return codec
    }
}
