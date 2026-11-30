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
}
