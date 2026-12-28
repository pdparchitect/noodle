// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif
import Foundation
import XCTest
@testable import ComputerService

/// Where there is no Keychain, each SSH computer's key or password is a file only the provider's account can read.
final class SSHSecretFilesTests: XCTestCase {
    func testASignInIsKeptReadBackAndRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SSHSecretStore.files(in: folder)
        let key = SSHKey.generate(), computer = UUID(), other = UUID()
        try store.save(.key(key), computer)
        try store.save(.password("open sesame"), other)
        XCTAssertEqual(try store.load(computer), .key(key))
        XCTAssertEqual(try store.load(other), .password("open sesame"))
        XCTAssertNil(try store.load(UUID()))

        var info = stat()
        XCTAssertEqual(stat(folder.appendingPathComponent("\(computer.uuidString.lowercased()).json").path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600, "Only the provider's account reads it")
        XCTAssertEqual(stat(folder.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)

        store.delete(computer)
        XCTAssertNil(try store.load(computer))
        XCTAssertEqual(try store.load(other), .password("open sesame"))
    }
}
