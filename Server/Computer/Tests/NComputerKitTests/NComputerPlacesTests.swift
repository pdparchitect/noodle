// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NComputerKit

/// One ncomputerd, two ways to run it: as its own account's system service, or as someone's user service on their
/// desktop, each with its own socket and data.
final class NComputerPlacesTests: XCTestCase {
    func testTheSystemServiceKeepsToTheSystemsPlaces() {
        let places = NComputerPlaces(account: "ncomputerd", user: 973, home: "/var/lib/ncomputerd", environment: [:])
        XCTAssertEqual(places.socket.path, "/run/ncomputerd/ncomputerd.sock")
        XCTAssertEqual(places.data.path, "/var/lib/ncomputerd")
    }

    func testSomeonesUserServiceKeepsToTheirOwn() {
        let places = NComputerPlaces(account: "ada", user: 1000, home: "/home/ada", environment: ["XDG_RUNTIME_DIR": "/run/user/1000"])
        XCTAssertEqual(places.socket.path, "/run/user/1000/ncomputerd.sock")
        XCTAssertEqual(places.data.path, "/home/ada/.local/share/ncomputerd")
        let elsewhere = NComputerPlaces(account: "ada", user: 1000, home: "/home/ada",
                                        environment: ["XDG_RUNTIME_DIR": "/run/user/1000", "XDG_DATA_HOME": "/data/ada"])
        XCTAssertEqual(elsewhere.data.path, "/data/ada/ncomputerd")
    }

    /// The account says which is meant, not the session: someone in a shell without one, as a tool's or over ssh,
    /// still means their own, and root, which runs no user service, the system's.
    func testTheAccountSaysWhichIsMeant() {
        let places = NComputerPlaces(account: "ada", user: 1000, home: "/home/ada", environment: [:])
        XCTAssertEqual(places.socket.path, "/run/user/1000/ncomputerd.sock")
        XCTAssertEqual(places.data.path, "/home/ada/.local/share/ncomputerd")
        let root = NComputerPlaces(account: "root", user: 0, home: "/root", environment: ["XDG_RUNTIME_DIR": "/run/user/0"])
        XCTAssertEqual(root.socket.path, "/run/ncomputerd/ncomputerd.sock")
        XCTAssertEqual(root.data.path, "/var/lib/ncomputerd")
    }
}
