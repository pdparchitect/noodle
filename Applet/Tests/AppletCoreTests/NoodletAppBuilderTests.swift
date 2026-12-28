// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import XCTest

/// Making a noodlet's own app from the blank one Applet carries, in folders of the test's own.
final class NoodletAppBuilderTests: XCTestCase {
    private var root: URL!
    private var applications: URL { root.appendingPathComponent("Applications") }
    private var trash: URL { root.appendingPathComponent("Trash") }
    private let blankID = AppletBuildIdentity.development.providerID + ".noodlet"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
        let contents = root.appendingPathComponent("Blank.app/Contents")
        for folder in ["MacOS", "Resources"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: contents.appendingPathComponent("MacOS/NoodletApp"))
        let info: [String: Any] = ["CFBundleIdentifier": blankID, "CFBundleExecutable": "NoodletApp", "CFBundlePackageType": "APPL",
                                   "CFBundleVersion": "1", "NoodleAppletGroup": "TEAM123456.group"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        // As every file of an app downloaded from the web is.
        let mark = Data("0081;0;Safari;".utf8)
        for file in ["Blank.app", "Blank.app/Contents/MacOS/NoodletApp"] {
            XCTAssertEqual(mark.withUnsafeBytes { setxattr(root.appendingPathComponent(file).path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }, 0)
        }
    }

    private var builder: NoodletAppBuilder { builder(moved: nil) }
    private func builder(moved: URL?) -> NoodletAppBuilder {
        let trash = trash
        return NoodletAppBuilder(
            blank: root.appendingPathComponent("Blank.app"), applications: applications, home: "/Users/some \"one\"",
            locate: { moved.flatMap(Bundle.infoIdentifier) == $0 ? moved : nil },
            discard: { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent(UUID().uuidString)) })
    }

    private func request(_ title: String = "Matinee", id: UUID = UUID(), permissions: [String] = [], icon: String = "icon") -> NoodletAppRequest {
        NoodletAppRequest(noodlet: id, title: title, game: false, permissions: permissions, icon: Data(icon.utf8))
    }

    private func info(_ app: URL) throws -> [String: Any] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any])
    }

    private func entitlements(_ app: URL) throws -> [String: Any] {
        var code: SecStaticCode?, details: CFDictionary?
        XCTAssertEqual(SecStaticCodeCreateWithPath(app as CFURL, [], &code), errSecSuccess)
        XCTAssertEqual(SecStaticCodeCheckValidity(try XCTUnwrap(code), SecCSFlags(rawValue: kSecCSStrictValidate), nil), errSecSuccess)
        XCTAssertEqual(SecCodeCopySigningInformation(try XCTUnwrap(code), SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation), &details), errSecSuccess)
        let signing = try XCTUnwrap(details as? [String: Any])
        XCTAssertNotEqual((signing[kSecCodeInfoFlags as String] as? UInt32 ?? 0) & SecCodeSignatureFlags.runtime.rawValue, 0, "not hardened")
        return signing[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
    }

    func testAnAppIsNamedForItsNoodletSignedAndConfined() throws {
        let request = request(permissions: ["camera"])
        let made = try builder.make(request)
        XCTAssertEqual(made.app.lastPathComponent, "Matinee.app")
        XCTAssertEqual(made.fingerprint.count, 40)
        let info = try info(made.app)
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, AppletBuildIdentity.development.appID(for: request.noodlet))
        XCTAssertEqual(info["CFBundleName"] as? String, "Matinee")
        XCTAssertNotNil(info["NSCameraUsageDescription"])
        XCTAssertNil(info["NSMicrophoneUsageDescription"], "asks for what the noodlet does not declare")
        XCTAssertEqual(try Data(contentsOf: made.app.appendingPathComponent("Contents/Resources/AppIcon.icns")), Data("icon".utf8))
        let entitlements = try entitlements(made.app)
        XCTAssertEqual(entitlements["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertEqual(entitlements["com.apple.security.device.camera"] as? Bool, true)
        XCTAssertNil(entitlements["com.apple.security.device.audio-input"])
        XCTAssertNil(entitlements["com.apple.security.device.bluetooth"])
        XCTAssertNil(entitlements["com.apple.security.get-task-allow"])
        XCTAssertEqual(entitlements["com.apple.security.temporary-exception.sbpl"] as? [String],
                       [#"(allow network-outbound (literal "/Users/some \"one\"/Library/Group Containers/TEAM123456.group/a.sock"))"#])
    }

    /// macOS refuses to open an app signed on this Mac while its files are marked as downloaded.
    func testAnAppMadeByADownloadedAppletOpens() throws {
        let app = try builder.make(request()).app
        for file in ["", "Contents/MacOS/NoodletApp"] {
            XCTAssertEqual(getxattr(app.appendingPathComponent(file).path, "com.apple.quarantine", nil, 0, 0, 0), -1, file)
        }
    }

    func testMakingItAgainReplacesItAndFollowsANewName() throws {
        let id = UUID()
        let first = try builder.make(request("Films", id: id))
        let same = try builder.make(request("Films", id: id))
        XCTAssertEqual(same.fingerprint, first.fingerprint, "the same app counts as another, so its permissions would be asked again")
        let renamed = try builder.make(request("Matinee", id: id))
        XCTAssertNotEqual(renamed.fingerprint, first.fingerprint)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: applications.path), ["Matinee.app"])
    }

    /// Never takes the place of another app, the person's own or another noodlet's.
    func testAnAppOfTheSameNameIsLeftAlone() throws {
        let theirs = applications.appendingPathComponent("Chess.app")
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: theirs.appendingPathComponent("file"))
        let id = UUID()
        XCTAssertEqual(try builder.make(request("Chess", id: id)).app.lastPathComponent, "Chess 2.app")
        XCTAssertEqual(try builder.make(request("Chess")).app.lastPathComponent, "Chess 3.app")
        XCTAssertEqual(try builder.make(request("Chess", id: id, icon: "new")).app.lastPathComponent, "Chess 2.app", "moved when made again")
        XCTAssertEqual(try Data(contentsOf: theirs.appendingPathComponent("file")), Data("theirs".utf8))
    }

    func testAnAppThePersonMovedIsUpdatedWhereItIs() throws {
        let id = UUID(), elsewhere = root.appendingPathComponent("Elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let moved = elsewhere.appendingPathComponent("Films.app")
        try FileManager.default.moveItem(at: try builder.make(request("Films", id: id)).app, to: moved)
        XCTAssertFalse(builder.has(id))
        XCTAssertTrue(builder(moved: moved).has(id))
        _ = try builder(moved: moved).make(request("Matinee", id: id))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), ["Matinee.app"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: applications.path), [])
    }

    func testATitleNeverLeavesTheApplicationsFolder() throws {
        for title in ["../../Evil", "/etc/evil", "..", ".hidden", "a:b", "", "  "] {
            let app = try builder.make(request(title)).app
            XCTAssertEqual(app.deletingLastPathComponent().standardizedFileURL.path, applications.standardizedFileURL.path, title)
            XCTAssertFalse(app.lastPathComponent.hasPrefix("."), title)
        }
    }

    func testRemovingTakesOnlyTheNoodletsApp() throws {
        let id = UUID()
        _ = try builder.make(request("One", id: id))
        _ = try builder.make(request("Two"))
        try builder.remove(id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: applications.path), ["Two.app"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path).count, 1, "not in the Trash")
        // One already gone is not an error.
        try builder.remove(id)
    }
}
