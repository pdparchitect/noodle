// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletWeb

/// The web engine a host runs noodlets' pages in: Apple's WebKit on a Mac, WPE WebKit on a server.
@MainActor public protocol NoodletEngine: AnyObject {
    /// A page for `setup`, not yet loaded.
    func page(_ setup: NoodletPageSetup) throws -> any NoodletEnginePage
}

/// What a page is opened with. Its bridge answers what it asks through `noodle`, given by its script
/// (`bridge.script(root:)`); `scripts` run in its main page at the start of every document, before it.
public struct NoodletPageSetup {
    public var package: NoodletPackage
    public var bridge: NoodletBridge
    public var size: CGSize
    /// Where the engine keeps the page's web storage: its local storage, databases and cookies.
    public var websiteData: URL
    /// Opened by a person, so heard from the start; any other page starts silent.
    public var foreground: Bool
    public var testClock: Bool
    public var scripts: [String]
    public var log: AppletLog
}

/// A noodlet's page in a host's web engine.
@MainActor public protocol NoodletEnginePage: AnyObject {
    /// The page stopped by itself, such as when its web process ended, saying why.
    var failed: ((String) -> Void)? { get set }
    /// What a page reports about how it draws, on its `rendering` operation.
    var rendering: AppletRenderingState? { get set }
    /// Whether someone watches it live or a recording runs: while so it must draw as if seen.
    var watched: Bool { get set }
    /// Loads the entry page, returning once it has.
    func load() async throws
    /// Runs `source` as the body of an async function in the page, answering with its JSON result.
    func evaluate(_ source: String) async throws -> String
    /// What the page shows, with its latest changes drawn; `width` pixels wide, or at its own size.
    func picture(width: Int?) async throws -> NoodletPicture
    /// A pointer, secondary click or scroll from a person watching live, as real events. Keys and
    /// typing go to the page as script, the same in every engine.
    func deliver(_ input: SurfaceInput) async throws
    /// Whether the page can be heard.
    func setMuted(_ muted: Bool)
    func stop()
}

/// A picture of a page: `width` by `height` pixels, four bytes each in blue, green, red, alpha order,
/// premultiplied, `stride` bytes a row.
public struct NoodletPicture: Sendable {
    public var width: Int
    public var height: Int
    public var stride: Int
    public var pixels: Data

    public init(width: Int, height: Int, stride: Int, pixels: Data) {
        self.width = width
        self.height = height
        self.stride = stride
        self.pixels = pixels
    }
}

/// The sound a page hands a recording, as its sound tap sends it.
public enum NoodletSound {
    /// Interleaved stereo samples a recording takes, at 48 kHz.
    public static let rate = 48_000.0

    /// The interleaved 16-bit stereo samples in a page's message, base64 within 2 MiB.
    public static func samples(_ encoded: Any?) -> [Int16]? {
        guard let encoded = encoded as? String, encoded.utf8.count <= 2 * 1_048_576,
              let data = Data(base64Encoded: encoded), data.count % 4 == 0
        else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }
}
