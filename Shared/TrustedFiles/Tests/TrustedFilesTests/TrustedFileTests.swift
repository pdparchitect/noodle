// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if !os(Windows)
import Foundation
import XCTest
@testable import TrustedFiles

/// A service reads its settings only from a file nobody else can change, as sshd does with StrictModes.
final class TrustedFileTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("noodled.yaml") }

    override func setUpWithError() throws {
        // Under /tmp, which is sticky: others can not remove or rename what is ours there.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("trusted-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try Data("name: Box\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }

    func testAFileOnlyItsOwnerCanChangeIsTrusted() throws {
        XCTAssertNoThrow(try TrustedFile.check(file, service: "noodled"))
    }

    func testAFileOthersCanChangeIsRefused() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o646], ofItemAtPath: file.path)
        XCTAssertThrowsError(try TrustedFile.check(file, service: "noodled")) {
            XCTAssertEqual($0.localizedDescription, "noodled will not read \(self.file.path): other accounts can change it. Make it writable only by its owner, as with chmod go-w.")
        }
    }

    func testAFolderOthersCanChangeIsRefused() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.path)
        XCTAssertThrowsError(try TrustedFile.check(file, service: "noodled")) {
            XCTAssertEqual($0.localizedDescription, "noodled will not read \(self.file.path): other accounts can replace it, through \(self.folder.path). Make that folder writable only by its owner, as with chmod go-w.")
        }
    }

    /// A link is followed, and where it leads is checked as the file is.
    func testALinkIsTrustedOnlyWhereItLeads() throws {
        let link = folder.appendingPathComponent("linked.yaml")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertNoThrow(try TrustedFile.check(link, service: "noodled"))
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
        XCTAssertThrowsError(try TrustedFile.check(link, service: "noodled"))
    }

    /// Writable by a group only its owner is in, as many systems give each person, is still theirs alone.
    func testItsOwnersPrivateGroupMayWrite() throws {
        guard TrustedFile.isPrivateGroup(getgid(), of: getuid()) else { throw XCTSkip("This account's group is shared.") }
        try FileManager.default.setAttributes([.posixPermissions: 0o664], ofItemAtPath: file.path)
        XCTAssertNoThrow(try TrustedFile.check(file, service: "noodled"))
    }
}
#endif
