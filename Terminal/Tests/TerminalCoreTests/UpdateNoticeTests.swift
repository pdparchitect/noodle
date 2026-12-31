// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import TerminalCore

struct UpdateNoticeTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func strictStableVersionAndLocalMessage() {
        let sample = Data(#"{"version":"0.10.3"}"#.utf8)
        #expect(UpdateNotice.version(in: sample) == "0.10.3")
        #expect(UpdateNotice.message(current: "0.9.10", latest: "0.10.3") ==
                "Noodle Terminal 0.10.3 is available. You have 0.9.10. See https://github.com/pdparchitect/noodle/releases/tag/terminal-latest")
        #expect(UpdateNotice.message(current: "0.10.3", latest: "0.10.3") == nil)
        #expect(UpdateNotice.message(current: "1.0.0", latest: "0.99.9") == nil)
        for bad in ["", "development", "1", "1.0", "1..2", "1.0.1.2", "01.0.0", "+1.0.0", "1.0.-1",
                    "2.3.4-beta", "2.3.4+test", "1.2.3 ", "1.2.3\n", "2.3.4\u{202E}", "٢.٠.٠", "1234567890.2.3"] {
            #expect(UpdateNotice.message(current: "0.0.0", latest: bad) == nil)
        }
        for bad in ["{}", "null", #"{"version":42}"#, #"{"version":"1.2.3","url":"https://example.com"}"#,
                    #"{"version":"1.2.3\u001b[2J"}"#, #"{"version":"1.2.3"}"# + String(repeating: " ", count: 256)] {
            #expect(UpdateNotice.version(in: Data(bad.utf8)) == nil)
        }
    }

    @Test func onlyTheReleaseAssetCanRedirect() throws {
        #expect(UpdateNotice.manifest.absoluteString == "https://github.com/pdparchitect/noodle/releases/download/terminal-latest/manifest.json")
        let host = "release-assets.githubusercontent.com"
        #expect(ManifestRequest.isAsset(try #require(URL(string: "https://\(host)/asset"))))
        for url in ["http://\(host)/asset", "https://\(host).example.com", "https://somebody@\(host)/asset", "https://\(host):8080"] {
            #expect(!ManifestRequest.isAsset(try #require(URL(string: url))))
        }
    }

    @Test func developmentDoesNotTouchNetworkOrDisk() async {
        let notice = await UpdateNotice.check(current: "development", directory: directory, now: now) {
            Issue.record("Development builds must not fetch a manifest")
            return nil
        }
        #expect(notice == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func failuresCountForADayAndCachedVersionsAreRechecked() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let failed = await UpdateNotice.check(current: "1.0.0", directory: directory, now: now) { nil }
        #expect(failed == nil)
        let early = await UpdateNotice.check(current: "1.0.0", directory: directory, now: now.addingTimeInterval(86_399)) {
            Issue.record("Retried too soon")
            return nil
        }
        #expect(early == nil)
        let tomorrow = now.addingTimeInterval(86_400)
        let fresh = await UpdateNotice.check(current: "1.0.0", directory: directory, now: tomorrow) {
            Data(#"{"version":"2.0.0"}"#.utf8)
        }
        #expect(fresh != nil)
        for current in ["1.0.0", "2.0.0"] {
            let cached = await UpdateNotice.check(current: current, directory: directory, now: tomorrow) {
                Issue.record("Fetched twice")
                return nil
            }
            #expect(cached == (current == "1.0.0" ? fresh : nil))
        }
    }
}
