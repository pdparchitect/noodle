// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@_exported import CNoodleWPE
import Foundation
import Glibc
import NoodletWeb

/// WPE WebKit as every Server host starts it, and the calls into its pages they all make.
public enum WPEWebKit {
    /// Check the user and network namespaces before WebKit tries to launch its first sandboxed process.
    public static func sandboxProblem() -> String? {
        sandboxProblem(bubblewrap: URL(fileURLWithPath: "/usr/bin/bwrap"))
    }

    static func sandboxProblem(bubblewrap: URL) -> String? {
        guard FileManager.default.isExecutableFile(atPath: bubblewrap.path) else {
            return "Install the bubblewrap package. WebKit needs \(bubblewrap.path)."
        }
        let probe = Process()
        probe.executableURL = bubblewrap
        probe.arguments = ["--unshare-user", "--unshare-net", "--ro-bind", "/", "/", "--", "/bin/true"]
        let errors = Pipe()
        probe.standardError = errors
        do { try probe.run() }
        catch { return "Cannot start bubblewrap: \(error.localizedDescription)" }
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        probe.waitUntilExit()
        guard probe.terminationStatus != 0 else { return nil }
        let reason = detail.isEmpty ? "status \(probe.terminationStatus)" : detail
        return "WebKit cannot start its sandbox (\(reason)). Check user and network namespace support. "
            + "On Ubuntu 24.04, see WebKit on Ubuntu 24.04 in the Server README for the service AppArmor profile."
    }

    /// Starts WebKit, once, with `scheme` as its pages' own if there is one. `webkit` is the WebKit the host carries,
    /// used with what it carries when it is there; `data` is where WebKit may keep what it learns about it.
    public static func start(scheme: String?, webkit: URL?, data: URL) {
        // A server has nobody to hear a page; sound still reaches a recording, which taps it in the page.
        setenv("GST_PLUGIN_FEATURE_RANK", "fakeaudiosink:MAX", 0)
        // Before WebKit starts, so its helper processes inherit them.
        if let webkit { for (name, value) in environment(webkit: webkit, data: data) { setenv(name, value, 1) } }
        withOptionalCString(scheme) { scheme in
            nw_start(scheme, UUID().uuidString) { address in
                guard let address else { return false }
                return WPEWebKit.permits(String(cString: address))
            }
        }
    }

    // Check the current interface list even for a public address. The server can gain or lose
    // addresses while pages are open. A failed snapshot must not grant access to this machine.
    static func permits(_ address: String, interfaces: () -> Set<Data>? = interfaceAddresses) -> Bool {
        guard WebNetwork.isPublic(address: address), let target = numeric(address), let local = interfaces() else { return false }
        return !local.contains(target)
    }

    // An IPv4 address and its IPv4-mapped IPv6 representation name the same endpoint.
    static func numeric(_ address: String) -> Data? {
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, address, &v4) == 1 { return withUnsafeBytes(of: v4) { Data($0) } }
        guard inet_pton(AF_INET6, address, &v6) == 1 else { return nil }
        return withUnsafeBytes(of: v6) { bytes in
            let mapped = bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 255 && bytes[11] == 255
            return mapped ? Data(bytes.suffix(4)) : Data(bytes)
        }
    }

    static func interfaceAddresses() -> Set<Data>? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(first) }
        var addresses = Set<Data>()
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = item.pointee.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let size = family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0,
                  let text = String(cString: host).split(separator: "%").first,
                  let value = numeric(String(text)) else { return nil }
            addresses.insert(value)
        }
        return addresses
    }

    /// What has a carried WebKit play media only through the GStreamer plugins it carries and fetch only through its TLS
    /// module, never mixing in the system's; nothing when there is none, and the system's WebKit is used as it is.
    public static func environment(webkit: URL, data: URL) -> [String: String] {
        let plugins = webkit.appendingPathComponent("lib/gstreamer-1.0")
        guard FileManager.default.fileExists(atPath: plugins.path) else { return [:] }
        return [
            "GST_PLUGIN_SYSTEM_PATH_1_0": plugins.path,
            "GST_PLUGIN_PATH_1_0": "",
            "GST_PLUGIN_SCANNER": webkit.appendingPathComponent("libexec/gst-plugin-scanner").path,
            "GST_REGISTRY_1_0": data.appendingPathComponent("gstreamer-registry.bin").path,
            "GIO_MODULE_DIR": webkit.appendingPathComponent("lib/gio/modules").path,
        ]
    }

    /// Runs `body` as an async function's in `page`, in `world` or the page's own, answering with its value as JSON.
    public static func evaluate(_ page: OpaquePointer, _ body: String, world: String? = nil, frame: String? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let call = Unmanaged.passRetained(WPECall(continuation)).toOpaque()
            withOptionalCString(world) { world in
                nw_page_evaluate_frame(page, frame, body, world, call) { call, json, error in
                    let box = Unmanaged<WPECall<CheckedContinuation<String, Error>>>.fromOpaque(call!).takeRetainedValue()
                    if let json { box.value.resume(returning: String(cString: json)) }
                    else { box.value.resume(throwing: WPEError(error.map { String(cString: $0) } ?? "The script failed.")) }
                }
            }
        }
    }

    /// Run in an isolated world. Restrict insertion to the current editor and do not use the system clipboard.
    public static func paste(_ text: String, into page: OpaquePointer) async throws {
        let encoded = try JSONEncoder().encode(text)
        let body = """
            let target = document.activeElement;
            while (target?.shadowRoot?.activeElement) target = target.shadowRoot.activeElement;
            if (!target || target.disabled || target.readOnly) return false;
            const field = target instanceof HTMLTextAreaElement || (target instanceof HTMLInputElement &&
                ['text', 'search', 'url', 'tel', 'password', 'email'].includes(target.type));
            if (!field && !target.isContentEditable) return false;
            const text = \(String(decoding: encoded, as: UTF8.self));
            if (field && target.maxLength >= 0 &&
                target.value.length - (target.selectionEnd - target.selectionStart) + text.length > target.maxLength) return false;
            return document.execCommand('insertText', false, text);
            """
        guard (try? await evaluate(page, body, world: "noodle-paste")) == "true" else {
            throw WPEError("Paste needs a focused editable field.")
        }
    }

    /// What `page` shows, as WebKit pictures it: premultiplied BGRA rows of `stride` bytes.
    public static func picture(_ page: OpaquePointer) async throws -> WPEPicture {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WPEPicture, Error>) in
            let call = Unmanaged.passRetained(WPECall(continuation)).toOpaque()
            nw_page_picture(page, call) { call, width, height, stride, bytes, length, error in
                let box = Unmanaged<WPECall<CheckedContinuation<WPEPicture, Error>>>.fromOpaque(call!).takeRetainedValue()
                guard let bytes, width > 0, height > 0, length >= Int(stride) * Int(height) else {
                    box.value.resume(throwing: WPEError(error.map { String(cString: $0) } ?? "The page could not be pictured."))
                    return
                }
                box.value.resume(returning: WPEPicture(width: Int(width), height: Int(height), stride: Int(stride),
                                                       pixels: Data(bytes: bytes, count: length)))
            }
        }
    }
}

/// A page's picture: premultiplied BGRA, which is Cairo's 32-bit ARGB on the little-endian machines servers run.
public struct WPEPicture: Sendable {
    public let width: Int
    public let height: Int
    public let stride: Int
    public var pixels: Data

    public init(width: Int, height: Int, stride: Int, pixels: Data) {
        self.width = width; self.height = height; self.stride = stride; self.pixels = pixels
    }

    /// As a PNG.
    public func png() throws -> Data {
        var out: UnsafeMutablePointer<UInt8>?
        var length = 0
        let made = pixels.withUnsafeBytes { bytes in
            nw_png(bytes.bindMemory(to: UInt8.self).baseAddress, Int32(width), Int32(height), Int32(stride), &out, &length)
        }
        guard made, let out else { throw WPEError("The picture could not be encoded.") }
        defer { nw_free(out) }
        return Data(bytes: out, count: length)
    }
}

public struct WPEError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A value carried through C and back.
public final class WPECall<Value>: @unchecked Sendable {
    public let value: Value
    public init(_ value: Value) { self.value = value }
}

/// `strings` as C strings for the length of `body`.
public func withCStrings<T>(_ strings: [String], _ body: (UnsafeBufferPointer<UnsafePointer<CChar>?>) -> T) -> T {
    let copies = strings.map { strdup($0) }
    defer { copies.forEach { free($0) } }
    let pointers = copies.map { UnsafePointer($0) }
    return pointers.withUnsafeBufferPointer(body)
}

public func withOptionalCString<T>(_ string: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
    guard let string else { return body(nil) }
    return string.withCString(body)
}
