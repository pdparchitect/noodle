// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What a person does to a surface, in the surface's points.
public enum SurfaceInput: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case move, down, drag, up }
    public enum Key: String, Codable, Sendable {
        case enter, tab, escape, backspace, space, left, right, up, down
    }
    case pointer(Phase, x: Double, y: Double, clickCount: Int = 1)
    /// The secondary button, a right click or a two-finger click, which opens a context menu: pressed, moved with and
    /// let go. A case of its own, so a surface that predates it drops it rather than taking it as the main button.
    case secondary(Phase, x: Double, y: Double)
    case scroll(x: Double, y: Double, dx: Double, dy: Double)
    case key(Key)
    case text(String)
    /// An explicit paste into this live session. Never replay it on another connection.
    case paste(String)
    /// A key held down or let go, as a game reads it: a named key, a lowercase letter or a digit.
    case hold(key: String, pressed: Bool)
}

extension SurfaceInput: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .pointer: "pointer"
        case .secondary: "secondary"
        case .scroll: "scroll"
        case .key: "key"
        case .hold: "hold"
        case .text: "text"
        case .paste: "paste"
        }
    }
    public var debugDescription: String { description }
}

/// Sent down a live view only to its own viewer. Start unavailable on every connection.
/// One paste at a time. Failures describe the operation without echoing clipboard contents.
public enum SurfacePaste: Codable, Equatable, Sendable {
    case available(Bool)
    case accepted
    case failed(String)

    // A control byte can expand to six bytes in JSON. Leave room for the envelope in a 1 MiB Hub request.
    public static let maximumBytes = 160 * 1024
    public static func rejection(for text: String) -> String? {
        if text.isEmpty { return "There’s no text to paste." }
        if text.utf8.count > maximumBytes { return "Paste up to 160 KiB of text at a time." }
        if text.utf8.contains(0) { return "The text contains a null character." }
        return nil
    }

    /// A WebKit function body. Bind the string as `text` in an isolated world.
    public static func editorScript(for text: String) -> String {
        """
        function activeEditor() {
            let field = document.activeElement;
            while (field?.shadowRoot?.activeElement) field = field.shadowRoot.activeElement;
            if (!field || field.disabled || field.readOnly) return null;
            if (field.matches("textarea") ||
                (field.matches("input") && ["text","email","tel","url","search","password"].includes(field.type))) {
                if (field.maxLength >= 0 &&
                    field.value.length - (field.selectionEnd - field.selectionStart) + text.length > field.maxLength) return null;
                return field;
            }
            return field.isContentEditable ? field : null;
        }
        const field = activeEditor();
        if (!field) return false;

        // Keep ordinary pastes on the editor's normal typing path.
        const insertText = () => document.execCommand("insertText", false, text);
        if (\(text.count <= 4_000)) return insertText();

        // WebKit can stall for seconds typing a large paste. Insert one undoable fragment.
        // Only the DOM serializer produces markup.
        const span = document.createElement("span");
        span.style.whiteSpace = "pre-wrap";
        span.textContent = text;
        // WebKit drops the final break when converting the fragment to a plain-text edit.
        if ((field.matches("textarea") || field.contentEditable === "plaintext-only") && /[\\r\\n]$/.test(text))
            span.append(document.createElement("br"));

        // An editor can handle the edit itself. Never insert twice or follow focus elsewhere.
        const contents = () => field.matches("input, textarea") ? field.value : field.innerHTML;
        const before = contents();
        try {
            if (document.execCommand("insertHTML", false, span.outerHTML)) return true;
        } catch { /* Trusted Types can refuse a string here. */ }
        if (contents() !== before) return true;
        return activeEditor() === field && insertText();
        """
    }

    private struct Frame: Codable { var surfacePaste: SurfacePaste }
    public init?(_ data: Data) {
        guard data.first == UInt8(ascii: "{"),
              let frame = try? JSONDecoder().decode(Frame.self, from: data) else { return nil }
        self = frame.surfacePaste
    }
    public var encoded: Data { (try? JSONEncoder().encode(Frame(surfacePaste: self))) ?? Data() }
}

/// What travels up a live view, from the viewer to the surface: what the person does, how many
/// pixels the viewer shows it at, so video is never sent larger, or a request to start again at
/// a key frame after missing some.
public enum SurfaceControl: Codable, Equatable, Sendable {
    case input(SurfaceInput)
    case view(width: Double, height: Double)
    /// A private applet page's layout in points. Omit both dimensions for its desktop layout.
    case viewport(width: Double?, height: Double?, id: UInt64)
    case keyFrame
    case rate(bitsPerSecond: Double)
    case shown(sequence: UInt64)
    /// Frames were skipped, but the viewer can still decode on from those it has shown.
    case recover

    public init?(_ data: Data) {
        guard let control = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        if case .viewport(let width, let height, let id) = control, width != nil || height != nil {
            guard let width, let height, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
            self = .viewport(width: min(2048, max(200, width.rounded())), height: min(2048, max(200, height.rounded())), id: id)
            return
        }
        // A triple click is the most any surface tells apart; the count reaches the system as a small number.
        if case .input(.pointer(let phase, let x, let y, let count)) = control {
            self = .input(.pointer(phase, x: x, y: y, clickCount: min(max(count, 1), 3)))
        } else {
            self = control
        }
    }

    public var encoded: Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

/// Sent immediately before the first key frame laid out for a viewport request.
public struct SurfaceViewportApplied: Codable, Equatable, Sendable {
    public let id: UInt64
    public let sequence: UInt64
    public let width: Double
    public let height: Double
    public let wide: Bool

    public init(id: UInt64, sequence: UInt64, width: Double, height: Double, wide: Bool) {
        self.id = id
        self.sequence = sequence
        self.width = width
        self.height = height
        self.wide = wide
    }

    public init?(_ data: Data) {
        guard data.first == UInt8(ascii: "{"), let value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = value
    }

    public var encoded: Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

/// Why a surface shows nothing new: its page has not drawn yet, or is too busy to answer.
public enum SurfaceNotice: String, Codable, Equatable, Sendable {
    case starting, notResponding

    public var title: String {
        switch self {
        case .starting: "Starting…"
        case .notResponding: "Not responding"
        }
    }
}

/// What a companion says down a live view besides video, as JSON: why its surface shows nothing
/// new, or nil once it does again.
public struct SurfaceStatus: Codable, Equatable, Sendable {
    public var notice: SurfaceNotice?

    public init(notice: SurfaceNotice?) { self.notice = notice }

    /// The key is always there, null for no notice, so no other JSON on the channel reads as a status.
    private enum CodingKeys: String, CodingKey { case notice = "surfaceNotice" }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.notice) else {
            throw DecodingError.keyNotFound(CodingKeys.notice, .init(codingPath: [], debugDescription: "Not a status."))
        }
        notice = try container.decodeIfPresent(SurfaceNotice.self, forKey: .notice)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(notice, forKey: .notice)
    }

    public init?(_ data: Data) {
        guard data.first == UInt8(ascii: "{"), let status = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = status
    }

    public var encoded: Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

/// What a person sends up a computer's terminal stream, a frame each: what they type, or the terminal's new size.
/// What the terminal prints comes down the stream as it is, a piece a frame.
public enum TerminalInput: Equatable, Sendable {
    case keys(Data)
    case resize(columns: Int, rows: Int)

    public var encoded: Data {
        switch self {
        case .keys(let data): return Data([0]) + data
        case .resize(let columns, let rows):
            return Data([1, UInt8(columns >> 8 & 0xff), UInt8(columns & 0xff), UInt8(rows >> 8 & 0xff), UInt8(rows & 0xff)])
        }
    }

    public init?(_ frame: Data) {
        let bytes = [UInt8](frame)
        switch bytes.first {
        case 0?: self = .keys(Data(bytes.dropFirst()))
        case 1? where bytes.count == 5:
            self = .resize(columns: Int(bytes[1]) << 8 | Int(bytes[2]), rows: Int(bytes[3]) << 8 | Int(bytes[4]))
        default: return nil
        }
    }
}
