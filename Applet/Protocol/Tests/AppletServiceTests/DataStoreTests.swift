// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import NoodletFormat
import XCTest

@testable import AppletService

/// What a noodlet saves can be shown in Finder, so macOS must check it before it opens.
final class DataStoreTests: XCTestCase {
    func testWhatANoodletSavesIsQuarantinedAndCannotBeRun() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = AppletDataStore(dataRoot: root, account: "test", secrets: AppletSecrets(storage: MemorySecrets()))
        let file = root.appendingPathComponent("A/setup.terminal")
        // Written again, it is a new file, which needs the mark as much as the first.
        for text in ["one", "two"] {
            _ = try await store.perform(NoodletStoreCall(operation: "write", path: "A/setup.terminal", data: Data(text.utf8).base64EncodedString()))
            XCTAssertGreaterThan(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0, text)
            let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber).intValue
            XCTAssertEqual(mode & 0o111, 0)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        }
    }
}
#endif
