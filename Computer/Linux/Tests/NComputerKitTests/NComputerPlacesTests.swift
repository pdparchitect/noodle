import Foundation
import XCTest
@testable import NComputerKit

/// One ncomputerd, two ways to run it: as its own account's system service, or as someone's user service on their
/// desktop, each with its own socket and data.
final class NComputerPlacesTests: XCTestCase {
    func testTheSystemServiceKeepsToTheSystemsPlaces() {
        let places = NComputerPlaces(account: "ncomputerd", home: "/var/lib/ncomputerd", environment: [:])
        XCTAssertEqual(places.socket.path, "/run/ncomputerd/ncomputerd.sock")
        XCTAssertEqual(places.data.path, "/var/lib/ncomputerd")
    }

    func testSomeonesUserServiceKeepsToTheirOwn() {
        let places = NComputerPlaces(account: "ada", home: "/home/ada", environment: ["XDG_RUNTIME_DIR": "/run/user/1000"])
        XCTAssertEqual(places.socket.path, "/run/user/1000/ncomputerd.sock")
        XCTAssertEqual(places.data.path, "/home/ada/.local/share/ncomputerd")
        let elsewhere = NComputerPlaces(account: "ada", home: "/home/ada",
                                        environment: ["XDG_RUNTIME_DIR": "/run/user/1000", "XDG_DATA_HOME": "/data/ada"])
        XCTAssertEqual(elsewhere.data.path, "/data/ada/ncomputerd")
    }

    /// Without a session of their own, as under sudo -u ncomputerd, the system's places are meant.
    func testWithoutASessionTheSystemsPlacesAreMeant() {
        let places = NComputerPlaces(account: "ada", home: "/home/ada", environment: [:])
        XCTAssertEqual(places.socket.path, "/run/ncomputerd/ncomputerd.sock")
        XCTAssertEqual(places.data.path, "/var/lib/ncomputerd")
    }
}
