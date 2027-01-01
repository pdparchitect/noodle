// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleWindowsApp

struct NoodletPageSessionTests {
    @Test func packageIsPrivateToEachLaunch() throws {
        let first = NoodletPageSession(), second = NoodletPageSession()
        let name = "pages/a #b?.html"
        let url = try #require(URL(string: first.entry(name)))
        #expect(first.file(url) == name)
        #expect(second.file(url) == nil)
        for address in ["file:///C:/work/index.html", first.origin + ":444/index.html",
                        first.origin + "/a%5Cb", first.origin + "/%2Foutside", first.origin + "/%2e%2e%2foutside",
                        first.origin + ".example/index.html", "https://name@" + first.host + "/file"] {
            let other = try #require(URL(string: address))
            #expect(first.file(other) == nil)
        }
    }

    @Test func onlyThisLaunchCanCallTheStore() throws {
        let first = NoodletPageSession(), second = NoodletPageSession(), id = UUID()
        let json = #"{"token":"\#(first.token)","id":"\#(id)","body":{"operation":"read","path":"answer"}}"#
        let (actual, request) = try first.decode(json)
        #expect(actual == id)
        #expect(!request.contains(first.token))
        #expect(throws: (any Error).self) { try second.decode(json) }
    }
}
