// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@_exported import NoodletFormat
// Apple platforms get live views as well; elsewhere only what crosses the wire.
#if canImport(Surface)
@_exported import Surface
#else
@_exported import SurfaceWire
#endif

public enum AppletOperation: String, Codable, CaseIterable, Sendable {
    case list, info, validate, build, open, status, logs, inspect, eval, click, type, key, scroll, drag
    case screenshot, step
    /// Films the noodlet while it runs `text`, a script, from its first line to its last.
    case record
    case recordStart = "record-start"
    case recordStop = "record-stop"
    case show, hide, close, terminate, restart, artifact, present
    /// A person watching and using a noodlet from Noodle Hub; never a bot's command. The
    /// connection stays open, video coming down it and what they do going up.
    case surfaceStream = "surface-stream"
    /// A noodlet's files as one archive, read with `artifact`, for a person's device to run it itself.
    case archive
    /// An index page or verified slices from an archive granted to this device.
    case noodletUpdate = "noodlet-update"
    /// One call of a noodlet's page on another device on the data and secrets it keeps here.
    case store
    /// Shows the item `text` names in the noodlet's data in this Mac's Finder. Only the noodlet's own app asks.
    case reveal
    /// The sessions the caller's bots opened and then left running unused, each told once.
    case idle
    /// A signed host reading or answering its own bot’s open permission sheet.
    case permissionQuestions
    public var isSurface: Bool { self == .surfaceStream }
    /// Asked by Noodle and Noodle Hub for a person, never by a bot or the command.
    public var isAppOnly: Bool { [.surfaceStream, .archive, .noodletUpdate, .store, .reveal, .idle, .permissionQuestions].contains(self) }
    public var timeout: Int {
        switch self {
        case .build, .open, .restart, .archive: return 180
        // A film that fell behind may take `filmingGrace` longer, and then its sound goes in.
        case .recordStop: return 180
        case .record: return Int(Self.longestRecording + Self.filmingGrace(for: Self.longestRecording)) + 70
        default: return 30
        }
    }
    /// The most seconds a video can last. Its sound is held in memory until it ends, some 11 MB a minute.
    public static let longestRecording = 300.0
    /// How long a script is filmed, and anything else, when nobody says.
    public static let usualScript = 60.0, usualRecording = 30.0
    /// The seconds a noodlet that draws slowly gets beyond a video of `duration` to be filmed whole.
    public static func filmingGrace(for duration: Double) -> Double { max(10, duration / 6) }
    /// What `record` says when the time ran out before its script did.
    public static let cutRecording = "The video ends before the script did. It lasts at most 60 seconds, or --duration seconds, up to 300. A noodlet that draws slowly gets a sixth longer to be filmed."
    public var isFileTransfer: Bool { self == .artifact }
}

/// How a noodlet Noodle opened from a conversation asks to be annotated there: the person's
/// shortcuts, and the distributed notification Noodle listens for, posted with the session's id
/// after `.region` or `.selection` is added to its name. `application` is Noodle's bundle
/// identifier, which the keyboard is handed to.
public struct AppletAnnotation: Codable, Sendable, Equatable {
    /// A key with `modifiers` as Noodle stores them: command 1, shift 2, option 4, control 8.
    public struct Shortcut: Codable, Sendable, Equatable {
        public var key: String
        public var modifiers: Int
        public init(key: String, modifiers: Int) {
            self.key = key
            self.modifiers = modifiers
        }
        var isValid: Bool { key.count == 1 && (1...15).contains(modifiers) }
    }
    public var application: String
    public var notification: String
    public var region: Shortcut?
    public var selection: Shortcut?
    public init(application: String, notification: String, region: Shortcut?, selection: Shortcut?) {
        self.application = application
        self.notification = notification
        self.region = region
        self.selection = selection
    }
    var isValid: Bool {
        let shortcuts = [region, selection].compactMap { $0 }
        return !application.isEmpty && application.utf8.count <= 200 && !notification.isEmpty
            && notification.utf8.count <= 200 && !shortcuts.isEmpty && shortcuts.allSatisfy(\.isValid)
    }
}

public struct AppletPartRequest: Codable, Sendable {
    public let id: String
    public let offset: Int
    public init(id: String, offset: Int) { self.id = id; self.offset = offset }
}

public struct AppletPartSlice: Codable, Sendable {
    public let id: String
    public let offset: Int
    public let data: Data
    public init(id: String, offset: Int, data: Data) { self.id = id; self.offset = offset; self.data = data }
}

public struct AppletPermissionQuestion: Codable, Sendable, Equatable {
    public let id: UUID
    public let agentID: UUID
    public let title: String
    public let text: String
    public let macOnly: Bool
    public init(id: UUID, agentID: UUID, title: String, text: String, macOnly: Bool) {
        self.agentID = agentID; self.title = title
        self.id = id; self.text = text; self.macOnly = macOnly
    }
}

public struct AppletPermissionAnswer: Codable, Sendable {
    public let id: UUID
    public let allow: Bool
    public init(id: UUID, allow: Bool) { self.id = id; self.allow = allow }
}

public struct AppletRequest: Codable, Sendable {
    public var permissionAnswer: AppletPermissionAnswer?
    public var partRequests: [AppletPartRequest]?
    public var id = UUID()
    public var version = 1
    public var operation: AppletOperation
    public var sessionID: UUID?
    public var noodletID: UUID?
    /// Only the signed Noodle UI may request a temporary preview access bookmark.
    public var includePreview: Bool?
    public var previewRevision: String?
    public var path: String?
    public var owner: String?
    /// The bot whose own command this is, named by Noodle or Noodle Hub, never by the bot. Unlike
    /// `owner`, it grants nothing: it is who is asked to close a session left running unused.
    public var agentID: UUID?
    public var files: [String: Data]?
    public var text: String?
    public var target: String?
    public var mode: String?
    public var testClock: Bool?
    public var frames: Int?
    public var x: Double?
    public var y: Double?
    public var toX: Double?
    public var toY: Double?
    public var width: Int?
    public var height: Int?
    public var duration: Double?
    public var offset: Int?
    public var artifactID: UUID?
    /// A PNG and an MP4 of the bot's own that `present` shows the noodlet with, in place of what it captures.
    public var picture: Data?
    public var video: Data?
    /// What a `store` request asks of the noodlet's data or secrets.
    public var store: NoodletStoreCall?
    /// Set by the authenticated host, outside any call the page can supply.
    public var storeContext: AppletStoreContext?
    /// Given by Noodle when a person opens a noodlet from a conversation.
    public var annotation: AppletAnnotation?
    /// The display that opened Play. The request ID identifies the return to that window.
    public var playDisplay: UInt32?
    /// A close for this one Play launch, even if it has not returned a session yet.
    public var cancelPlay: UUID?
    /// A person stopped this bot. Withdraw only its outstanding permission questions on this host.
    public var cancelPermissionsFor: UUID?
    /// Given when the person agreed to close a bot's test session of the noodlet to open it.
    public var closeTestSession: Bool?
    /// Given by a Hub when a person opens a noodlet from one of their devices, so it counts as opened.
    public var forPerson: Bool?
    /// A stream can have multiple viewers. It cannot expose one viewer's or a bot's private store.
    public var streamed: Bool?
    public var viewer: AppletStoreContext?
    public var resumeViewers: [UUID]?
    public var changesAfter: UUID?
    public init(_ operation: AppletOperation, sessionID: UUID? = nil) {
        self.operation = operation
        self.sessionID = sessionID
    }
    /// A noodlet comes in front of a person only when they open it themselves; an agent's
    /// noodlets stay out of sight.
    public func keepOutOfSight() throws {
        if operation == .show || mode == "foreground" {
            throw AppletError("Only the user can bring \(AppletFormat.indefinite) to the foreground, by opening it themselves.", code: "foreground-by-user")
        }
    }
    /// A bot's request, as the applet tool sends it, checked as every Hub checks one before passing it on: never an
    /// operation only the app itself sends, always for a bot, and kept out of sight.
    public func checkedForBot() throws {
        guard !operation.isAppOnly, owner != nil, streamed == nil, viewer == nil, storeContext == nil else { throw AppletError("Unknown command.") }
        try keepOutOfSight()
    }
    /// What asks for the preview of the noodlet `link` names, which only a bot's `present` sets.
    public static func preview(of link: URL) throws -> Self {
        var request = Self(.info)
        request.noodletID = try NoodletLink.requireID(in: link)
        request.includePreview = true
        return request
    }
    /// A request as the companion reads it. One from a newer app it cannot read says which app
    /// to update, rather than that the data could not be read.
    public static func read(_ data: Data) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: data) }
        catch { throw AppletError("This needs a newer \(AppletBuildIdentity.current.appName). Update it.") }
    }
    public func validate() throws {
        guard version == 1 else { throw AppletError("Unsupported Applet protocol version.") }
        if noodletID != nil, path != nil || files != nil {
            throw AppletError("Use --id without --path or package files.")
        }
        if operation.isSurface, sessionID == nil { throw AppletError("Specify --session.") }
        if [.archive, .store, .reveal].contains(operation), noodletID == nil { throw AppletError("Name the \(AppletFormat.noun) by its id.") }
        if (operation == .store) != (store != nil) { throw AppletError("Only a store request carries a store call.") }
        if changesAfter != nil && (operation != .idle || owner != nil) { throw AppletError("Unexpected change request.") }
        if resumeViewers != nil && viewer == nil { throw AppletError("Unexpected viewer list.") }
        if viewer != nil && (operation != .open || mode != "background" || noodletID == nil || streamed == nil || agentID != nil) {
            throw AppletError("Unexpected viewer.")
        }
        if storeContext != nil && operation != .store { throw AppletError("Unexpected store context.") }
        if sessionID != nil, [.open, .build, .validate, .list].contains(operation) {
            throw AppletError("This command does not accept --session.")
        }
        if testClock != nil, ![.open, .restart].contains(operation) {
            throw AppletError("--test-clock is only valid with open or restart.")
        }
        if testClock == true, let mode, mode != "headless" {
            throw AppletError("--test-clock requires --mode headless.")
        }
        if let frames, operation != .step || !(1...600).contains(frames) {
            throw AppletError("--frames is only valid with step, from 1 to 600.")
        }
        if previewRevision != nil, includePreview != true { throw AppletError("A video needs a preview request.") }
        if includePreview == true, operation != .info {
            throw AppletError("Preview access is only valid with info.")
        }
        if operation == .permissionQuestions {
            guard permissionAnswer == nil || agentID != nil, owner == nil, sessionID == nil, path == nil, noodletID == nil else {
                throw AppletError("Only the host can ask about permission for a bot.")
            }
        } else if permissionAnswer != nil {
            throw AppletError("Unexpected permission answer.")
        }
        if cancelPermissionsFor != nil, operation != .close || owner != nil || sessionID != nil || path != nil
            || noodletID != nil || agentID != nil || cancelPlay != nil {
            throw AppletError("Only the host can withdraw a stopped bot’s permission questions.")
        }
        if cancelPlay != nil, operation != .close || sessionID != nil || owner != nil {
            throw AppletError("Cancel only the requested Play launch.")
        }
        if playDisplay != nil, operation != .open || mode != "foreground" {
            throw AppletError("Play requires a foreground open.")
        }
        if let annotation, operation != .open || mode != "foreground" || !annotation.isValid {
            throw AppletError("Only opening \(AppletFormat.indefinite) in the foreground takes a valid annotation shortcut.")
        }
        if closeTestSession != nil, operation != .open || mode != "foreground" {
            throw AppletError("Only opening \(AppletFormat.indefinite) in the foreground closes a test session.")
        }
        if let mode, !["background", "foreground", "headless"].contains(mode) {
            throw AppletError("Use background, foreground, or headless mode.")
        }
        for n in [x, y, toX, toY, duration].compactMap({ $0 }) {
            guard n.isFinite, abs(n) <= 1_000_000 else {
                throw AppletError("Invalid numeric input.")
            }
        }
        for n in [width, height].compactMap({ $0 }) {
            guard (64...4096).contains(n) else {
                throw AppletError("Viewport must be 64–4096 points.")
            }
        }
        guard (text?.utf8.count ?? 0) <= 1_048_576, (offset ?? 0) >= 0 else {
            throw AppletError("Input exceeds its limit.")
        }
        if operation == .record, text?.isEmpty != false { throw AppletError("record needs a --script to film.") }
        if operation == .present, text != nil, video != nil { throw AppletError("Use either --script or --video.") }
        if let duration, !(0...AppletOperation.longestRecording).contains(duration) {
            throw AppletError("Duration must be 0–\(Int(AppletOperation.longestRecording)) seconds.")
        }
        // Together, and as text on the way, they fit one message (`AppletConnection.maxFrame`).
        if let picture {
            guard operation == .present, picture.count <= 4 * 1_048_576, picture.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else {
                throw AppletError("--picture is only valid with present, and takes a PNG of at most 4 MB.")
            }
        }
        if let video {
            guard operation == .present, video.count <= 15 * 1_048_576, video.dropFirst(4).starts(with: Data("ftyp".utf8)) else {
                throw AppletError("--video is only valid with present, and takes an MP4 of at most 15 MB.")
            }
        }
        if let files {
            guard files.count <= 512, files.values.reduce(0, { $0 + $1.count }) <= 20 * 1_048_576
            else { throw AppletError("Send at most 512 files and 20 MiB.") }
            for name in files.keys { try NoodletPath.validate(name) }
        }
    }
}

public struct AppletResponse: Codable, Sendable {
    public var indexDigest: String?
    public var indexPending: Bool?
    public var archiveBytes: Int?
    public var permissionQuestions: [AppletPermissionQuestion]?
    public var partSlices: [AppletPartSlice]?
    public var version = 1
    public var error: String?
    public var errorCode: String?
    /// Only on a successful Play launch. Noodle also returns if this instance quits.
    public var playProcessID: Int32?
    public var sessionID: UUID?
    public var noodletID: UUID?
    /// The folder a noodlet sent as files came from, as its sender named it. Applet runs its own
    /// copy (`path`); this says whose it is.
    public var sourcePath: String?
    public var url: URL?
    public var title: String?
    public var runtime: String?
    public var previewBookmark: Data?
    public var previewRevision: String?
    public var state: String?
    /// Why a failed session stopped. Reported without making the command itself fail.
    public var failure: String?
    public var mode: String?
    public var dataScope: String?
    public var testClock: Bool?
    public var viewAvailable: Bool?
    public var rendering: AppletRenderingState?
    public var path: String?
    public var text: String?
    public var value: String?
    public var offset: Int?
    public var done: Bool?
    public var data: Data?
    public var artifactID: UUID?
    public var mediaType: String?
    public var width: Int?
    public var height: Int?
    public var items: [AppletItem]?
    public var capabilities: [String]?
    /// What this Noodle Applet can do beyond its first version, on `list`.
    public var features: [String]?
    public static let playFeature = "mac-play"
    /// Each permission the manifest declares: granted, denied or not-requested.
    public var permissions: [String: String]?
    /// The controls the manifest declares, for a viewer to show as a controller.
    public var controls: Gamepad?
    /// The manifest's category, on `info`.
    public var category: String?
    /// The sites the manifest lets its page show in frames, such as player.vimeo.com, on `info`.
    public var embeds: [String]?
    /// The noodlet's manifest and the revision of its files, with an `archive`.
    public var manifest: NoodletManifest?
    public var revision: String?
    /// The size of a noodlet's files, unpacked, on `archive`; of the archive, on `artifact`. An
    /// `artifact` still being written answers no data and no size, to be asked for again.
    public var byteCount: Int?
    /// What a `store` call answered.
    public var stored: NoodletValue?
    public var repeatedWrite: Bool?
    public static let viewerFeature = "viewerStore"
    public static let sharedStreamFeature = "sharedStream"
    public static let personalFeature = "personalStore"
    public static let replayFeature = "replaySafeWrites"
    /// Where a session's page and its window are while on screen, in screen coordinates.
    public var screenFrame: CGRect?
    public var windowFrame: CGRect?
    /// On `idle`, late permission results and reminders about sessions the caller's bots left unused.
    public var idle: [AppletIdleNotice]?
    public var changeCursor: UUID?
    public var changes: [AppletDataChange]?
    public var activeViewers: [UUID]?
    public init(error: String? = nil, errorCode: String? = nil) {
        self.error = error
        self.errorCode = errorCode
    }
    public func checked() throws -> Self {
        if let error { throw AppletError(error, code: errorCode) }
        return self
    }
    /// The noodlet's preview, in an answer to `AppletRequest.preview(of:)`.
    public var preview: Data? { mediaType == "image/png" ? data : nil }
}

/// A one-time notice for a bot about a session it opened.
public struct AppletIdleNotice: Codable, Equatable, Sendable {
    public var sessionID: UUID
    public var agentID: UUID
    public var note: String
    public init(sessionID: UUID, agentID: UUID, note: String) {
        self.sessionID = sessionID; self.agentID = agentID; self.note = note
    }
}

/// Page-reported diagnostics, not proof of a painted Canvas/WebGL frame.
public struct AppletRenderingState: Codable, Sendable {
    public var readyState: String
    public var visibilityState: String
    public var nativeVisibilityState: String
    public var synthetic: Bool
    public var animationFrameCount: Int
    public var lastAnimationFrameTimestamp: Double?
}

public struct AppletItem: Codable, Sendable, Identifiable, Equatable {
    public var id: String { path }
    public var path: String
    public var noodletID: UUID?
    public var url: URL?
    public var title: String
    public var runtime: String
    public var sessionID: UUID?
    public var state: String?
    /// For the host app's own library, never for a bot: what the noodlet says of itself, the bot whose workspace holds
    /// it, and when a person last opened it.
    public var manifest: NoodletManifest?
    public var bot: String?
    public var openedAt: Date?
    /// What changes whenever its preview picture does, which `info` gives; none without one.
    public var pictureRevision: String?
    /// Its preview video, read as an `artifact`, and what changes whenever the video does; none without one.
    public var clipID: UUID?
    public var clipRevision: String?
    public init(
        path: String, title: String, runtime: String, sessionID: UUID? = nil, state: String? = nil
    ) {
        self.path = path
        self.title = title
        self.runtime = runtime
        self.sessionID = sessionID
        self.state = state
    }
}

/// A committed edit in an Applet page. A personal change without a store ID belongs to the local user.
public struct AppletDataChange: Codable, Sendable {
    public let noodlet: UUID
    public let path: String
    public let personal: Bool
    public let storeID: UUID?

    public init(noodlet: UUID, path: String, personal: Bool, storeID: UUID?) {
        self.noodlet = noodlet
        self.path = path
        self.personal = personal
        self.storeID = storeID
    }
}

/// Only the Hub supplies these, after checking the device and the opening it names.
/// The random store name stays with the same person across devices and renewals.
public struct AppletStoreContext: Codable, Sendable {
    public let storeID: UUID
    public let localOwner: Bool?
    public let limit: Int?
    public let bots: [UUID]

    public init(storeID: UUID, limit: Int? = nil, bots: [UUID] = [], localOwner: Bool = false) {
        self.localOwner = localOwner ? true : nil
        self.storeID = storeID
        self.limit = limit
        self.bots = bots
    }
}
