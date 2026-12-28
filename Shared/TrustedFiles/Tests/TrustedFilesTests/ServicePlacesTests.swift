// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if !os(Windows)
import Foundation
import TrustedFiles
import XCTest

/// Where a Noodle service on Linux keeps its configuration, data and socket, by the account it runs as: a person's
/// own folders for a user service, the system's for its own account or root. ncomputerd and noodled share this.
final class ServicePlacesTests: XCTestCase {
    func testAPersonsServiceUsesTheirOwnFolders() {
        let places = ServicePlaces(service: "noodled", account: "ada", user: 1000, home: "/home/ada", environment: [:])
        XCTAssertEqual(places.configuration.path, "/home/ada/.config/noodled/noodled.yaml")
        XCTAssertEqual(places.data.path, "/home/ada/.local/share/noodled")
        XCTAssertEqual(places.socket.path, "/run/user/1000/noodled.sock")
    }

    func testTheirSessionsFoldersComeFirst() {
        let places = ServicePlaces(service: "noodled", account: "ada", user: 1000, home: "/home/ada",
                                   environment: ["XDG_RUNTIME_DIR": "/run/user/1000-x", "XDG_DATA_HOME": "/d", "XDG_CONFIG_HOME": "/c"])
        XCTAssertEqual(places.configuration.path, "/c/noodled/noodled.yaml")
        XCTAssertEqual(places.data.path, "/d/noodled")
        XCTAssertEqual(places.socket.path, "/run/user/1000-x/noodled.sock")
    }

    func testTheServicesOwnAccountAndRootUseTheSystemsFolders() {
        for (account, user) in [("noodled", uid_t(973)), ("root", uid_t(0))] {
            let places = ServicePlaces(service: "noodled", account: account, user: user, home: "/var/lib/noodled", environment: ["XDG_RUNTIME_DIR": "/run/user/973"])
            XCTAssertEqual(places.configuration.path, "/etc/noodled/noodled.yaml", account)
            XCTAssertEqual(places.data.path, "/var/lib/noodled", account)
            XCTAssertEqual(places.socket.path, "/run/noodled/noodled.sock", account)
        }
    }
}
#endif
