// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Foundation
import HubLink
import HubWire
@testable import ServerCore
import XCTest

final class LinuxCallMediaTests: XCTestCase {
    private let offer = #"printf '\000\000\000\002Oo'"#

    // A local pipe fixture. It has no WebRTC stack or access to a voice account.
    private func peer(_ script: String, started: @escaping (Process) -> Void = { _ in }) throws -> LinuxCallPeer {
        guard (try? LinkCallEncoder()) != nil else { throw XCTSkip("The optional libopus runtime is absent.") }
        return LinuxCallPeer { input, output in
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", script]
            child.environment = [:]
            child.standardInput = input
            child.standardOutput = output
            try child.run()
            started(child)
            return child
        }
    }

    func testUnevenInputAndEchoOnDeviceChannel() async throws {
        // Read the single-byte answer, then echo complete packet frames until EOF.
        let child = expectation(description: "child stopped")
        let peer = try peer(offer + #"; /bin/dd bs=1 count=6 >/dev/null 2>&1; printf '\000\000\000\001R'; exec /bin/cat"#) {
            $0.terminationHandler = { _ in child.fulfill() }
        }
        defer { peer.close() }
        let got = expectation(description: "device received a whole frame")
        let decoder = try LinkCallDecoder()
        let receive = try LinuxCallMedia.makeAudio(peer) { data in
            guard let packet = LinkCallAudio.packet(in: data), let pcm = try? decoder.decode(packet) else {
                return XCTFail("No audio")
            }
            XCTAssertEqual(pcm.count, 960)
            XCTAssertTrue(pcm.contains { abs(Int($0)) > 500 })
            got.fulfill()
        }
        let sdp = try await peer.makeOffer()
        XCTAssertEqual(sdp, "o")
        try await peer.accept(answer: "a")
        let encoder = try LinkCallEncoder()
        let tone = (0..<960).map { Int16(sin(Double($0) * 2 * .pi * 640 / 48000) * 8000) }
        XCTAssertTrue(try encoder.encode(Array(tone.prefix(221))).isEmpty)
        let packet = try XCTUnwrap(encoder.encode(Array(tone.dropFirst(221))).first)
        receive(Data([1])) // Event
        receive(LinkCallAudio.frame(Data(repeating: 1, count: 1276)))
        // R arrives asynchronously. The caller continues to capture until audio comes back.
        let capture = Task {
            while !Task.isCancelled {
                receive(LinkCallAudio.frame(packet))
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        await fulfillment(of: [got], timeout: 2)
        capture.cancel()
        peer.close()
        peer.close()
        await fulfillment(of: [child], timeout: 2)
    }

    func testInvalidOrTruncatedOfferNeverConnects() async throws {
        for script in [#"printf '\000\001\000\002'"#, #"printf '\000\000\000\002O'"#,
                       #"printf '\000\000\000\002O\377'"#, #"printf '\000\000\000\002Fx'; exit 1"#,
                       #"printf '\000\000\000\001R'"#] {
            let peer = try peer(script)
            do {
                _ = try await peer.makeOffer()
                XCTFail("Accepted a bad offer")
            } catch {}
            peer.close()
        }
    }

    func testLostChildSignalsOnce() async throws {
        let lost = expectation(description: "loss")
        lost.assertForOverFulfill = true
        let peer = try peer(offer + "; exit 1")
        peer.onFailure = { lost.fulfill() }
        _ = try await peer.makeOffer()
        await fulfillment(of: [lost], timeout: 2)
        peer.close()
    }

    func testRejectLargeAnswerAndReapStuckChild() async throws {
        let stopped = expectation(description: "killed child")
        let peer = try peer(offer + "; exec /bin/sleep 20") {
            $0.terminationHandler = { _ in stopped.fulfill() }
        }
        _ = try await peer.makeOffer()
        do {
            try await peer.accept(answer: String(repeating: "a", count: 65537))
            XCTFail("Accepted an oversized answer")
        } catch {}
        await fulfillment(of: [stopped], timeout: 3)
    }
}
#endif
