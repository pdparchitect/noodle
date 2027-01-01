// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletFormat
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// A noodlet's package served to its page as a web site of its own, on a scheme each web engine
/// hands to it. A `file://` page could not fetch its own files, load modules or share memory between
/// threads, which the web exports of game engines need. Only files inside the package are served, as
/// `NoodletPath.open` allows.
public enum NoodletPackageSite {
    public static let scheme = AppletFormat.noun + "-package"
    public static let host = AppletFormat.noun
    /// Isolation lets the page share memory between threads. Remote images, scripts and frames
    /// still load: WebKit does not hold them to it on a scheme of the app's own. Only the package
    /// frames its own pages, which would hand an embedded site the page's origin.
    public static let isolation = ["Cross-Origin-Opener-Policy": "same-origin", "Cross-Origin-Embedder-Policy": "require-corp",
                                   "Content-Security-Policy": "frame-ancestors 'self'"]
    /// WebKit isolates such a page but leaves out the SharedArrayBuffer constructor, which engines'
    /// scripts look for by name. Shared memory's own buffer has it. An audio worklet has neither
    /// `self` nor `crossOriginIsolated`; it only runs inside a page that is isolated or not.
    public static let sharedArrayBuffer = "if (typeof SharedArrayBuffer == 'undefined' && globalThis.crossOriginIsolated !== false)"
        + " globalThis.SharedArrayBuffer = new WebAssembly.Memory({initial: 0, maximum: 0, shared: true}).buffer.constructor;"
    /// How much of a file an engine is handed at a time.
    public static let chunk = 1 << 20

    /// Where the page finds `relative`, a path inside the package.
    public static func url(_ relative: String) throws -> URL {
        try NoodletPath.validate(relative)
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/" + relative
        guard let url = components.url else { throw AppletError("Unsafe relative path: \(relative.prefix(100))") }
        return url
    }

    /// Whether `url` is one of the package's own.
    public static func contains(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host?.lowercased() == host
    }

    /// Whether `scheme`, a security origin's protocol, is the package's: its page or a frame of its own pages.
    public static func isOrigin(_ scheme: String?) -> Bool {
        scheme?.lowercased() == Self.scheme
    }

    /// What answers one request: its status and headers, then `body`, or `length` bytes of `file`
    /// from where it stands.
    public struct Reply {
        public var status: Int
        public var headers: [String: String]
        public var body: Data?
        public var file: FileHandle?
        public var length = 0
    }

    /// The response a URL from `NoodletResponses.serve` names.
    public static func response(in url: URL) -> String? {
        guard contains(url), url.path == "/" || url.path.isEmpty else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "response" }?.value
    }

    /// A response kept in `file`, which goes once it is open: what is read from it stays readable.
    public static func reply(sending file: URL) -> Reply {
        defer { try? FileManager.default.removeItem(at: file) }
        guard let handle = try? FileHandle(forReadingFrom: file), let size = try? handle.seekToEnd() else {
            return Reply(status: 404, headers: isolation)
        }
        try? handle.seek(toOffset: 0)
        let headers = isolation.merging(["Content-Type": "application/octet-stream", "Content-Length": "\(size)"]) { $1 }
        return Reply(status: 200, headers: headers, file: handle, length: Int(size))
    }

    #if !os(Windows)
    // Windows serves verified package bytes from memory. Only Unix hosts have
    // NoodletPath.open for serving from a directory without following links.
    /// The package's file at `url`. `method` and `range` are the request's, as its HTTP method and
    /// `Range` header give them.
    public static func reply(to url: URL?, method: String?, range: String?, root: URL, offline: Bool,
                             restrictInternet: Bool = false) -> Reply {
        var isolation = Self.isolation
        if offline || restrictInternet {
            isolation["Content-Security-Policy"] = "default-src 'self' data: blob:; script-src 'self' 'unsafe-inline' 'unsafe-eval' blob:; style-src 'self' 'unsafe-inline'; connect-src 'self' data: blob:; form-action 'none'; object-src 'none'; frame-ancestors 'self'; base-uri 'none'"
            if restrictInternet {
                // WebKit versions differ on the WebRTC directive. Also restrict
                // child execution contexts before the first document is parsed.
                isolation["Content-Security-Policy"]?.append("; frame-src 'none'; worker-src 'none'; webrtc 'block'")
            }
            isolation["X-DNS-Prefetch-Control"] = "off"
        }
        func status(_ code: Int, _ headers: [String: String] = [:]) -> Reply {
            Reply(status: code, headers: headers.merging(isolation) { $1 })
        }
        guard let url else { return status(404) }
        let relative = String(url.path.dropFirst())
        guard contains(url), let file = try? NoodletPath.open(relative, in: root),
              let size = try? file.seekToEnd()
        else { return status(404) }
        let type = mimeType(relative)
        var headers = isolation.merging(["Content-Type": type, "Cache-Control": "no-cache", "Accept-Ranges": "bytes"]) { $1 }
        let head = method == "HEAD"
        if type == "text/javascript" {
            // Scripts are read whole, to give each the constructor before it runs.
            try? file.seek(toOffset: 0)
            let body = withSharedArrayBuffer((try? file.readToEnd()) ?? Data())
            headers["Content-Length"] = "\(body.count)"
            return Reply(status: 200, headers: headers, body: head ? nil : body)
        }
        var start: UInt64 = 0, length = size
        var code = 200
        if let range {
            guard let range = byteRange(range, size: size) else {
                return status(416, ["Content-Range": "bytes */\(size)"])
            }
            (start, length, code) = (range.lowerBound, range.upperBound - range.lowerBound, 206)
            headers["Content-Range"] = "bytes \(start)-\(start + length - 1)/\(size)"
        }
        headers["Content-Length"] = "\(length)"
        try? file.seek(toOffset: start)
        return Reply(status: code, headers: headers, file: head ? nil : file, length: head ? 0 : Int(length))
    }
    #endif

    /// The single range a `Range` header asks for, as offsets into `size` bytes; nil when it
    /// asks for none of them. Several ranges get the whole file.
    public static func byteRange(_ header: String, size: UInt64) -> Range<UInt64>? {
        let spec = header.trimmingCharacters(in: .whitespaces)
        guard spec.lowercased().hasPrefix("bytes="), !spec.contains(",") else { return 0..<size }
        let bounds = spec.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard bounds.count == 2 else { return 0..<size }
        if bounds[0].isEmpty {
            guard let suffix = UInt64(bounds[1]), suffix > 0, size > 0 else { return nil }
            return size - min(suffix, size)..<size
        }
        guard let first = UInt64(bounds[0]), first < size else { return nil }
        let last = bounds[1].isEmpty ? size - 1 : UInt64(bounds[1]).map { min($0, size - 1) }
        guard let last, last >= first else { return nil }
        return first..<last + 1
    }

    /// The script with the constructor given first, keeping a `#!` line or `"use strict"`
    /// directive in front and every line where it was.
    public static func withSharedArrayBuffer(_ script: Data) -> Data {
        let bytes = [UInt8](script)
        var at = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        if bytes[at...].starts(with: Array("#!".utf8)) {
            guard let end = bytes[at...].firstIndex(of: UInt8(ascii: "\n")) else { return script }
            at = end + 1
        }
        var shim = Array(sharedArrayBuffer.utf8)
        for directive in ["\"use strict\"", "'use strict'"] where bytes[at...].starts(with: Array(directive.utf8)) {
            at += directive.utf8.count
            if bytes[at...].first == UInt8(ascii: ";") { at += 1 } else { shim.insert(UInt8(ascii: ";"), at: 0) }
        }
        return Data(bytes[..<at] + shim + bytes[at...])
    }

    public static func mimeType(_ path: String) -> String {
        let suffix = (path as NSString).pathExtension.lowercased()
        switch suffix {
        case "js", "mjs", "cjs": return "text/javascript"
        case "wasm": return "application/wasm"
        default:
            #if canImport(UniformTypeIdentifiers)
            return UTType(filenameExtension: suffix)?.preferredMIMEType ?? "application/octet-stream"
            #else
            // Linux has no system catalogue of types to ask: what web pages load.
            return commonTypes[suffix] ?? "application/octet-stream"
            #endif
        }
    }

    #if !canImport(UniformTypeIdentifiers)
    private static let commonTypes = [
        "html": "text/html", "htm": "text/html", "css": "text/css", "json": "application/json", "txt": "text/plain",
        "xml": "application/xml", "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "gif": "image/gif", "webp": "image/webp", "avif": "image/avif", "ico": "image/vnd.microsoft.icon", "bmp": "image/bmp",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "mp3": "audio/mpeg", "wav": "audio/wav", "ogg": "audio/ogg", "oga": "audio/ogg", "opus": "audio/ogg", "flac": "audio/flac",
        "m4a": "audio/mp4", "aac": "audio/aac", "mp4": "video/mp4", "m4v": "video/mp4", "webm": "video/webm", "ogv": "video/ogg",
        "mov": "video/quicktime", "pdf": "application/pdf", "csv": "text/csv", "md": "text/markdown",
    ]
    #endif
}

/// Responses to the page's web requests, each waiting in a file to be read once from the package's site.
@MainActor public final class NoodletResponses {
    private var files: [String: URL] = [:]

    public init() {}

    /// Where the page reads `file`, which is gone once read.
    public func serve(_ file: URL) -> URL {
        let id = UUID().uuidString
        files[id] = file
        return URL(string: "\(NoodletPackageSite.scheme)://\(NoodletPackageSite.host)/?response=\(id)")!
    }

    /// The file `url` names, once: a request for it takes it.
    public func take(_ url: URL?) -> URL? {
        url.flatMap(NoodletPackageSite.response(in:)).flatMap { files.removeValue(forKey: $0) }
    }

    /// Discards the responses the page never read.
    public func discard() {
        for file in files.values { try? FileManager.default.removeItem(at: file) }
        files.removeAll()
    }
}
