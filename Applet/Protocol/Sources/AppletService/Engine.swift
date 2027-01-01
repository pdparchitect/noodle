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
/// An engine whose page has a bridge of its own passes on to `bridge.host` what it does not answer.
public struct NoodletPageSetup {
    public var package: NoodletPackage
    public var bridge: NoodletBridge
    public var size: CGSize
    /// Where the engine keeps the page's web storage: its local storage, databases and cookies.
    public var websiteData: URL
    public var isViewer = false
    /// Opened by a person, so heard from the start; any other page starts silent.
    public var foreground: Bool
    public var testClock: Bool
    public var scripts: [String]
    public var log: AppletLog
    /// A test run, whose web storage is kept apart as its data is.
    public var isTest: Bool
    /// Whether its window opens where the person last left it, and is remembered: not a test, nor one given a size.
    public var remembersPlace: Bool

    public init(package: NoodletPackage, bridge: NoodletBridge, size: CGSize, websiteData: URL, foreground: Bool,
                testClock: Bool, scripts: [String], log: AppletLog, isTest: Bool = false, isViewer: Bool = false, remembersPlace: Bool = false) {
        self.package = package
        self.bridge = bridge
        self.size = size
        self.websiteData = websiteData
        self.isViewer = isViewer
        self.foreground = foreground
        self.testClock = testClock
        self.scripts = scripts
        self.log = log
        self.isTest = isTest
        self.remembersPlace = remembersPlace
    }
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
    /// Returns as soon as the page is free to answer. One that keeps freezing answers a script's promise only after
    /// its next freeze, so an engine that can ask without one does.
    func answer() async
    /// What the page shows, with its latest changes drawn; `width` pixels wide, or at its own size.
    func picture(width: Int?) async throws -> NoodletPicture
    /// A pointer, secondary click or scroll from a person watching live, as real events. Keys and
    /// typing go to the page as script, the same in every engine.
    func deliver(_ input: SurfaceInput) async throws
    /// Whether the page can be heard.
    func setMuted(_ muted: Bool)
    func stop()

    // A page in a window on the host's own screen adds these; one that is only watched from elsewhere has the defaults.

    /// What a screenshot saves.
    func screenshot() async throws -> NoodletScreenshot
    /// The person closed its window.
    var closed: (() -> Void)? { get set }
    /// Whether the person at the host sees it now.
    var isShown: Bool { get }
    /// Where the page is on screen, and its window, while it is shown.
    var screenFrame: CGRect? { get }
    var windowFrame: CGRect? { get }
    /// Brings it to the person, heard.
    func show()
    /// Takes it out of sight, silent.
    func hide()
    /// Its next version is about to open. It stays up until that one has taken its place.
    func makeWay()
    /// Loads the entry page, taking the place of `old` once it has.
    func load(replacing old: (any NoodletEnginePage)?) async throws
}

extension NoodletEnginePage {
    public func screenshot() async throws -> NoodletScreenshot {
        let picture = try await picture(width: nil)
        return NoodletScreenshot(png: try picture.png(), width: picture.width, height: picture.height)
    }
    public var closed: (() -> Void)? { get { nil } set {} }
    public var isShown: Bool { false }
    public func answer() async { _ = try? await evaluate("return 0") }
    public var screenFrame: CGRect? { nil }
    public var windowFrame: CGRect? { nil }
    public func show() { setMuted(false) }
    public func hide() { setMuted(true) }
    public func makeWay() {}
    public func load(replacing old: (any NoodletEnginePage)?) async throws { try await load() }
}

/// A screenshot as a PNG, and its size as the page has it: a denser screen's picture holds more pixels.
public struct NoodletScreenshot: Sendable {
    public var png: Data
    public var width: Int
    public var height: Int

    public init(png: Data, width: Int, height: Int) {
        self.png = png
        self.width = width
        self.height = height
    }

    /// A picture given as a PNG, which says its size in its first bytes.
    init(given png: Data) throws {
        func number(at offset: Int) -> Int { png.dropFirst(offset).prefix(4).reduce(0) { $0 << 8 | Int($1) } }
        guard png.count >= 24 else { throw AppletError("The picture could not be read. Use a PNG.") }
        self.init(png: png, width: number(at: 16), height: number(at: 20))
    }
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

    /// The picture `width` pixels wide, its height in proportion, for an engine that pictures a page only at its own
    /// size. Each pixel averages what it covers of the picture, or repeats the one it falls on when larger.
    public func scaled(width target: Int) -> NoodletPicture {
        let targetHeight = max(1, (height * target + width / 2) / width)
        var output = [UInt8](repeating: 0, count: target * targetHeight * 4)
        pixels.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            for y in 0..<targetHeight {
                let top = y * height / targetHeight, bottom = max(top + 1, (y + 1) * height / targetHeight)
                for x in 0..<target {
                    let left = x * width / target, right = max(left + 1, (x + 1) * width / target)
                    var sums = [0, 0, 0, 0]
                    for row in top..<bottom {
                        for column in left..<right {
                            for channel in 0..<4 { sums[channel] += Int(source[row * stride + column * 4 + channel]) }
                        }
                    }
                    let count = (bottom - top) * (right - left)
                    for channel in 0..<4 { output[(y * target + x) * 4 + channel] = UInt8((sums[channel] + count / 2) / count) }
                }
            }
        }
        return NoodletPicture(width: target, height: targetHeight, stride: target * 4, pixels: Data(output))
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
