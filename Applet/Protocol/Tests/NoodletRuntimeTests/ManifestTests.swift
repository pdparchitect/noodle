// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodletFormat
import XCTest

final class ManifestTests: XCTestCase {
    private func manifest(_ fields: String) throws -> NoodletManifest {
        let manifest = try JSONDecoder().decode(NoodletManifest.self, from: Data(
            #"{"title":"Fixture","runtime":"html","entry":"index.html"\#(fields)}"#.utf8))
        try manifest.validate()
        return manifest
    }

    func testMenusAreCheckedBeforeTheyReachTheMenuBar() throws {
        XCTAssertNil(try manifest("").menus)
        let menus = #","menus":[{"title":"Playback","items":[{"id":"play","title":"Play","key":"cmd+P"},"-",{"id":"mute","title":"Mute","checked":false}]}]"#
        let good = try manifest(menus)
        let items = try XCTUnwrap(good.menus?.first).items
        guard items.count == 3, case .item(let play) = items[0], case .item(let mute) = items[2] else { return XCTFail("\(items)") }
        XCTAssertEqual([play.id, play.title, play.key], ["play", "Play", "cmd+P"])
        XCTAssertNil(play.checked)
        XCTAssertEqual(items[1], .separator)
        XCTAssertEqual(mute.checked, false)
        XCTAssertEqual(try JSONDecoder().decode(NoodletManifest.self, from: JSONEncoder().encode(good)), good)
        func refused(_ menus: String, _ message: String, line: UInt = #line) {
            XCTAssertThrowsError(try manifest(#","menus":\#(menus)"#), line: line) { XCTAssertEqual($0.localizedDescription, message, line: line) }
        }
        func item(_ fields: String) -> String { #"[{"title":"Go","items":[{"id":"a","title":"A"\#(fields)}]}]"# }
        refused(#"[{"title":"Edit","items":[{"id":"a","title":"A"}]}]"#, "The Mac already has a menu called Edit. Give yours another title.")
        refused(#"[{"title":"Go","items":["-"]}]"#, "Menu Go needs 1–30 items.")
        refused(#"[{"title":"Go","items":["A"]}]"#, #"Unknown menu item A. Use an object with id and title, or "-" for a line."#)
        refused(#"[{"title":"Go","items":[{"id":"a'","title":"A"}]}]"#, "Menu item id a' must be 1–60 letters, digits, -, _ or .")
        refused(#"[{"title":"Go","items":[{"id":"a","title":"A"},{"id":"a","title":"B"}]}]"#, "Two menu items have the id a.")
        refused(#"[{"title":"Go","items":[{"id":"a","title":"A","key":"cmd+shift+p"},{"id":"b","title":"B","key":"shift+cmd+P"}]}]"#,
                "Menu items a and b share the key shift+cmd+P.")
        for key in ["p", "shift+p", "cmd+", "cmd+cmd+p", "cmd+f13", "cmd+é", "meta+p"] {
            refused(item(#","key":"\#(key)""#), "Menu item a has an unknown key \(key). Use cmd, with shift, option or control, and one key, such as cmd+shift+p.")
        }
        for key in ["cmd+q", "CMD+W", "option+cmd+h", "cmd+,", "cmd+o"] {
            refused(item(#","key":"\#(key)""#), "Menu item a cannot use \(key), which the Mac or Applet uses. Choose another.")
        }
        for key in ["cmd+left", "cmd+shift+s", "cmd+control+option+/", "cmd+return"] { XCTAssertNoThrow(try manifest(#","menus":"# + item(#","key":"\#(key)""#)), key) }
        refused("[" + (0..<6).map { #"{"title":"M\#($0)","items":[{"id":"i\#($0)","title":"A"}]}"# }.joined(separator: ",") + "]", "Use at most 5 menus.")
    }

    /// An item with items of its own is a submenu, one level deep, checked as its menu is.
    func testAMenuCanHaveSubmenus() throws {
        func menus(_ speed: String) -> String { #"[{"title":"Playback","items":[{"id":"play","title":"Play","key":"cmd+p"},"-",\#(speed)]}]"# }
        // A submenu can be called what no menu may, as only the menu bar has those.
        let good = try manifest(#","menus":"# + menus(#"{"title":"View","items":[{"id":"slow","title":"0.5×","key":"cmd+shift+1"},"-",{"id":"normal","title":"1×","checked":true}]}"#))
        XCTAssertEqual(try JSONDecoder().decode(NoodletManifest.self, from: JSONEncoder().encode(good)), good)
        XCTAssertEqual(good.menus?.first?.items.count, 3)
        // A menu of nothing but a submenu is one too.
        XCTAssertNoThrow(try manifest(#","menus":[{"title":"Go","items":[{"title":"Speed","items":[{"id":"a","title":"A"}]}]}]"#))
        for (speed, message) in [
            (#"{"title":"Speed","items":[]}"#, "Menu Speed needs 1–30 items."),
            (#"{"title":"Speed","items":["-"]}"#, "Menu Speed needs 1–30 items."),
            (#"{"title":" ","items":[{"id":"a","title":"A"}]}"#, "A menu needs a title of 1–60 characters on one line."),
            (#"{"title":"Speed","items":[{"id":"play","title":"A"}]}"#, "Two menu items have the id play."),
            (#"{"title":"Speed","items":[{"id":"a","title":"A","key":"cmd+p"}]}"#, "Menu items play and a share the key cmd+p."),
            (#"{"title":"Speed","items":[{"title":"More","items":[{"id":"a","title":"A"}]}]}"#, "Menu Speed is a submenu, so More cannot be one inside it."),
        ] {
            XCTAssertThrowsError(try manifest(#","menus":"# + menus(speed)), message) { XCTAssertEqual($0.localizedDescription, message) }
        }
    }

    /// What the page is laid out for, and where it works best from another device, are hints a bot
    /// gives; a noodlet without them is laid out for a desktop window and runs anywhere.
    func testLayoutAndPlacementAreKnownHints() throws {
        let plain = try manifest("")
        XCTAssertNil(plain.layout)
        XCTAssertNil(plain.runs)
        XCTAssertEqual(try manifest(#","layout":"phone""#).layout, .phone)
        XCTAssertEqual(try manifest(#","layout":"adaptive","runs":"device""#).runs, .device)
        XCTAssertEqual(try manifest(#","runs":"hub""#).runs, .hub)
        XCTAssertThrowsError(try manifest(#","layout":"tablet""#)) {
            XCTAssertEqual($0.localizedDescription, "Unknown layout tablet. Use desktop, phone or adaptive.")
        }
        XCTAssertNil(plain.display)
        XCTAssertNil(plain.orientation)
        XCTAssertNil(plain.backgroundColor)
        let game = try manifest(##","display":"fullscreen","orientation":"landscape","backgroundColor":"#1D1d1f""##)
        XCTAssertEqual(game.display, .fullscreen)
        XCTAssertEqual(game.orientation, .landscape)
        XCTAssertEqual(game.backgroundColor, "#1D1d1f")
        XCTAssertEqual(try manifest(##","display":"standalone","orientation":"portrait","backgroundColor":"#000""##).display, .standalone)
        XCTAssertThrowsError(try manifest(#","display":"kiosk""#)) {
            XCTAssertEqual($0.localizedDescription, "Unknown display kiosk. Use browser, standalone or fullscreen.")
        }
        XCTAssertThrowsError(try manifest(#","orientation":"upside""#)) {
            XCTAssertEqual($0.localizedDescription, "Unknown orientation upside. Use any, portrait or landscape.")
        }
        for colour in ["black", "#12345", "#1d1d1f;}", "rgb(0,0,0)"] {
            XCTAssertThrowsError(try manifest(#","backgroundColor":"\#(colour)""#), colour) {
                XCTAssertEqual($0.localizedDescription, "Unknown backgroundColor \(colour). Use a hex colour such as #1d1d1f.")
            }
        }
        XCTAssertNil(plain.theme)
        XCTAssertEqual(try manifest(#","theme":"dark""#).theme, .dark)
        XCTAssertThrowsError(try manifest(#","theme":"sepia""#)) {
            XCTAssertEqual($0.localizedDescription, "Unknown theme sepia. Use system, light or dark.")
        }
        XCTAssertThrowsError(try manifest(#","runs":"cloud""#)) {
            XCTAssertEqual($0.localizedDescription, "Unknown runs cloud. Use device or hub.")
        }
    }

    /// Opened from another device, a noodlet runs where the person last chose, else where its bot
    /// said, else on the device. One that uses the camera, microphone or screen runs on the device
    /// whatever was chosen: streamed from the Hub it would get the Hub's.
    func testWhereANoodletRuns() throws {
        let plain = try manifest("")
        XCTAssertTrue(plain.streams)
        XCTAssertEqual(plain.placement(chosen: nil), .device)
        XCTAssertEqual(plain.placement(chosen: .hub), .hub)
        let hinted = try manifest(#","runs":"hub""#)
        XCTAssertEqual(hinted.placement(chosen: nil), .hub)
        XCTAssertEqual(hinted.placement(chosen: .device), .device)
        XCTAssertEqual(hinted.placement(chosen: .hub, hubRuns: false), .device, "Refused by the Hub, it runs on the device")
        for permission in NoodletManifest.knownPermissions {
            let sensing = try manifest(#","runs":"hub","permissions":["\#(permission)"]"#)
            XCTAssertFalse(sensing.streams, permission)
            XCTAssertEqual(sensing.placement(chosen: .hub), .device, permission)
        }
    }

    /// One that plays on its install page has only what a browser gives it.
    func testOneThatRunsOnTheWebAsksForNoPermissions() throws {
        let played = try manifest(#","web":true"#)
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(played), as: UTF8.self).contains(#""web":true"#))
        XCTAssertThrowsError(try manifest(#","web":true,"permissions":["camera"]"#)) {
            XCTAssertTrue("\($0.localizedDescription)".contains("web"), "\($0)")
        }
        XCTAssertNoThrow(try manifest(#","web":false,"permissions":["camera"]"#))
        XCTAssertEqual(try manifest(#","web":true,"touch":true"#).touch, true)
        XCTAssertNil(played.touch, "Nothing says it works by touch")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(try manifest("")), as: UTF8.self).contains("web"))
    }

    /// The files its install page has before it plays it are its own.
    func testAssetsAreFilesOfItsOwn() throws {
        XCTAssertNil(try manifest("").assets)
        let listed = try manifest(#","web":true,"assets":["data/pak0.pak","game.wasm"]"#)
        XCTAssertEqual(listed.assets, ["data/pak0.pak", "game.wasm"])
        XCTAssertEqual(try JSONDecoder().decode(NoodletManifest.self, from: JSONEncoder().encode(listed)).assets, listed.assets)
        for path in ["../pak0.pak", "/pak0.pak", ""] {
            XCTAssertThrowsError(try manifest(#","assets":["\#(path)"]"#), path)
        }
    }

    /// The sites a noodlet may show in a frame are whole https sites, written as their origin.
    func testEmbedsAreHttpsSites() throws {
        XCTAssertNil(try manifest("").embeds)
        let linked = try manifest(#","embeds":["https://www.youtube-nocookie.com","https://Player.Vimeo.com/","https://example.com:8443"]"#)
        XCTAssertEqual(linked.embeds, ["https://www.youtube-nocookie.com", "https://Player.Vimeo.com/", "https://example.com:8443"])
        XCTAssertEqual(linked.embeddedSites, ["www.youtube-nocookie.com", "player.vimeo.com", "example.com:8443"])

        // A frame's address belongs to a listed site by scheme, host and port, whatever its path.
        for url in ["https://www.youtube-nocookie.com/embed/aircAruvnKk?autoplay=1", "https://player.vimeo.com/video/76979871",
                    "https://PLAYER.vimeo.com:443/video/1", "https://example.com:8443/"] {
            XCTAssertTrue(linked.mayEmbed(URL(string: url)!), url)
        }
        for url in ["http://player.vimeo.com/video/1", "https://vimeo.com/76979871", "https://www.youtube.com/embed/aircAruvnKk",
                    "https://example.com/", "https://evil.player.vimeo.com/", "https://player.vimeo.com.evil.com/",
                    "wss://player.vimeo.com/", "noodlet-package://noodlet/index.html"] {
            XCTAssertFalse(linked.mayEmbed(URL(string: url)!), url)
        }
        XCTAssertFalse(try manifest("").mayEmbed(URL(string: "https://player.vimeo.com/video/1")!))

        // validate says what is wrong with each kind of entry.
        let refusals = [
            "http://player.vimeo.com": "Embed http://player.vimeo.com must use https, such as https://player.vimeo.com.",
            "player.vimeo.com": "Embed player.vimeo.com must use https, such as https://player.vimeo.com.",
            "https://www.youtube.com/embed": "Embed https://www.youtube.com/embed is not a whole site. List only https://www.youtube.com.",
            "https://www.youtube.com/?x=1": "Embed https://www.youtube.com/?x=1 is not a whole site. List only https://www.youtube.com.",
            "https://*.vimeo.com": "Embed https://*.vimeo.com cannot use a wildcard. List each site, such as https://player.vimeo.com.",
            "https://user@player.vimeo.com": "Embed https://user@player.vimeo.com is not a whole site. List only https://player.vimeo.com.",
            "https://": "Embed https:// is not a site. Use one such as https://player.vimeo.com.",
            " ": "An embed is empty. Use a site such as https://player.vimeo.com.",
        ]
        for (entry, message) in refusals {
            XCTAssertThrowsError(try manifest(#","embeds":["\#(entry)"]"#), entry) {
                XCTAssertEqual($0.localizedDescription, message)
            }
        }

        // Written back, the list stays as the bot wrote it.
        let again = try JSONDecoder().decode(NoodletManifest.self, from: try JSONEncoder().encode(linked))
        XCTAssertEqual(again.embeds, linked.embeds)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(try manifest("")), as: UTF8.self).contains("embeds"))
    }

    /// Written back, a noodlet keeps only the hints it gave.
    func testHintsRoundTrip() throws {
        let data = try JSONEncoder().encode(try manifest(#","layout":"adaptive","runs":"hub""#))
        let again = try JSONDecoder().decode(NoodletManifest.self, from: data)
        XCTAssertEqual(again.layout, .adaptive)
        XCTAssertEqual(again.runs, .hub)
        let plain = String(decoding: try JSONEncoder().encode(try manifest("")), as: UTF8.self)
        XCTAssertFalse(plain.contains("layout"))
        XCTAssertFalse(plain.contains("runs"))
    }
}
