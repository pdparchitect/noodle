// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import ServerCore
import XCTest

/// noodled's output under systemd, or redirected to a file, is a pipe rather than a terminal.
final class ServerOutputTests: XCTestCase {
    #if os(Linux) || os(macOS)
    /// A pipe is otherwise filled in large blocks, so a running server's lines reach the journal only when it stops.
    func testEachLineReachesAPipeAsSoonAsItIsWritten() throws {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        defer { close(ends[0]) }
        XCTAssertEqual(fcntl(ends[0], F_SETFL, fcntl(ends[0], F_GETFL) | O_NONBLOCK), 0)
        let stream = try XCTUnwrap(fdopen(ends[1], "w"))
        defer { fclose(stream) }

        ServerOutput.writeEachLine(stream)
        fputs("noodled serves Home on port 38415.\n", stream)

        var buffer = [UInt8](repeating: 0, count: 256)
        let count = read(ends[0], &buffer, buffer.count)
        XCTAssertEqual(count > 0 ? String(decoding: buffer[..<count], as: UTF8.self) : nil, "noodled serves Home on port 38415.\n")
    }
    #endif
}
