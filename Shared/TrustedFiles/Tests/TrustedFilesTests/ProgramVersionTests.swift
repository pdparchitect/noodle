// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import TrustedFiles

final class ProgramVersionTests: XCTestCase {
    func testOnlyTheVersionReachesTheLog() {
        XCTAssertEqual(ProgramVersion.number(in: "QEMU emulator version 10.2.0 (distribution)"), "10.2.0")
        XCTAssertEqual(ProgramVersion.number(in: "cloud-hypervisor v44.0\nother output"), "44.0")
        XCTAssertNil(ProgramVersion.number(in: "no version here"))
    }

    #if !os(Windows)
    func testFixedProbeNeedsATrustedProgram() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let script = "#!/bin/sh\n[ \"$1\" = --version ] && echo tool v1.2.3\n"
        try Data(script.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        XCTAssertEqual(ProgramVersion.read(file, service: "test"), "1.2.3")
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: file.path)
        XCTAssertNil(ProgramVersion.read(file, service: "test"))
    }
    #endif
}
