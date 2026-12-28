// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NComputerKit

/// ncomputerd's file says where it keeps its computers, where clients reach it and who they may be; ncomputerctl
/// reads the same file, so it finds ncomputerd wherever the file puts it.
final class NComputerConfigurationTests: XCTestCase {
    private let ada = NComputerPlaces(account: "ada", user: 1000, home: "/home/ada", environment: [:])

    func testTheFileSaysWhereTheComputersAreAndWhoUsesThem() throws {
        let configuration = try NComputerConfiguration(yaml: """
        # Where ncomputerd keeps its computers and answers.
        data: /srv/computers
        socket: /run/computers/ncomputerd.sock
        clients: [noodled, builds]
        """, defaults: ada)
        XCTAssertEqual(configuration.data.path, "/srv/computers")
        XCTAssertEqual(configuration.socket.path, "/run/computers/ncomputerd.sock")
        XCTAssertEqual(configuration.clients, ["noodled", "builds"])
    }

    func testWhatTheFileLeavesOutIsWhereTheAccountKeepsIt() throws {
        for yaml in ["", "# nothing set\n", "data: /srv/computers\n"] {
            let configuration = try NComputerConfiguration(yaml: yaml, defaults: ada)
            XCTAssertEqual(configuration.socket, ada.socket)
            XCTAssertEqual(configuration.clients, ["noodled"])
        }
        XCTAssertEqual(try NComputerConfiguration(yaml: "", defaults: ada).data, ada.data)
    }

    func testAMistakeInTheFileIsNamed() {
        XCTAssertThrowsError(try NComputerConfiguration(yaml: "colour: blue\n", defaults: ada)) {
            XCTAssertEqual($0.localizedDescription, "ncomputerd.yaml: ncomputerd has no setting colour.")
        }
        XCTAssertThrowsError(try NComputerConfiguration(yaml: "data: computers\n", defaults: ada)) {
            XCTAssertEqual($0.localizedDescription, "ncomputerd.yaml: data: expected a full path, starting with /.")
        }
        XCTAssertThrowsError(try NComputerConfiguration(yaml: "clients: noodled\n", defaults: ada)) {
            XCTAssertEqual($0.localizedDescription, "ncomputerd.yaml: clients: expected a list of accounts, as [noodled].")
        }
    }

    /// Cisco's licence has whoever runs OpenH264 able to turn it off; it is on unless the file says otherwise.
    func testTheFileCanTurnOpenH264Off() throws {
        XCTAssertTrue(try NComputerConfiguration(yaml: "", defaults: ada).openH264)
        XCTAssertFalse(try NComputerConfiguration(yaml: "openh264: false\n", defaults: ada).openH264)
        XCTAssertTrue(try NComputerConfiguration(yaml: "openh264: true\n", defaults: ada).openH264)
        XCTAssertThrowsError(try NComputerConfiguration(yaml: "openh264: off-ish\n", defaults: ada)) {
            XCTAssertEqual($0.localizedDescription, "ncomputerd.yaml: openh264: expected true or false.")
        }
    }

    /// Each finds the file where the account says, as they find their places.
    func testTheAccountSaysWhereTheFileIs() {
        XCTAssertEqual(NComputerPlaces(account: "ncomputerd", user: 973, home: "/var/lib/ncomputerd", environment: [:]).configuration.path,
                       "/etc/ncomputerd/ncomputerd.yaml")
        XCTAssertEqual(ada.configuration.path, "/home/ada/.config/ncomputerd/ncomputerd.yaml")
        XCTAssertEqual(NComputerPlaces(account: "ada", user: 1000, home: "/home/ada", environment: ["XDG_CONFIG_HOME": "/cfg"]).configuration.path,
                       "/cfg/ncomputerd/ncomputerd.yaml")
    }

    /// No file where the account keeps it means the defaults; a file named that is not there is a mistake.
    func testAMissingFileIsFineOnlyWhereNobodyNamedIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let places = NComputerPlaces(account: "ada", user: 1000, home: folder.path, environment: [:])
        XCTAssertEqual(try NComputerConfiguration.load(nil, places: places).data, places.data)
        XCTAssertThrowsError(try NComputerConfiguration.load(folder.appendingPathComponent("other.yaml"), places: places))
        try FileManager.default.createDirectory(at: places.configuration.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "socket: /run/elsewhere.sock\n".write(to: places.configuration, atomically: true, encoding: .utf8)
        XCTAssertEqual(try NComputerConfiguration.load(nil, places: places).socket.path, "/run/elsewhere.sock")
    }

    /// ncomputerd, and ncomputerctl acting as its administrator, read the file only when nobody but its own account and
    /// root can change it; ncomputer, which trusts only the socket's owner anyway, reads it as it is.
    func testAFileOtherAccountsCanChangeIsNotTrusted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("ncomputerd.yaml")
        try "socket: /run/elsewhere.sock\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
        XCTAssertThrowsError(try NComputerConfiguration.load(file, places: ada, trusting: "ncomputerd")) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("ncomputerd will not read"), $0.localizedDescription)
        }
        XCTAssertEqual(try NComputerConfiguration.load(file, places: ada).socket.path, "/run/elsewhere.sock")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertEqual(try NComputerConfiguration.load(file, places: ada, trusting: "ncomputerd").socket.path, "/run/elsewhere.sock")
    }
}
