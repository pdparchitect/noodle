// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Only a stable version can enter the notice, whether it came from the network or the disk.
package struct UpdateNotice {
    static let manifest = URL(string: "https://github.com/pdparchitect/noodle/releases/download/terminal-latest/manifest.json")!

    static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({
            (1...9).contains($0.utf8.count) && ($0.count == 1 || $0.first != "0") && $0.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        return parts.compactMap { Int($0) }
    }

    static func version(in data: Data) -> String? {
        guard data.count <= ManifestRequest.limit,
              let manifest = try? JSONDecoder().decode([String: String].self, from: data),
              manifest.count == 1, let version = manifest["version"], components(version) != nil else { return nil }
        return version
    }

    static func message(current: String, latest: String) -> String? {
        guard let installed = components(current), let available = components(latest),
              installed.lexicographicallyPrecedes(available) else { return nil }
        return "Noodle Terminal \(latest) is available. You have \(current). See https://github.com/pdparchitect/noodle/releases/tag/terminal-latest"
    }

    private struct Cache: Codable {
        let attempted: Date
        var version: String?
    }

    private enum Claim {
        case fetch, cached(String?)
    }

    /// Reserve the next 24 hours before making a request. The lock is held only during the local
    /// read and atomic write. A crash, failed request or early quit still counts as an attempt.
    private static func claim(_ file: URL, now: Date) throws -> Claim {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("check.lock").path
        #if os(Windows)
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, GENERIC_READ | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_ALWAYS), 0, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return .cached(nil) }
        defer { CloseHandle(handle) }
        #else
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return .cached(nil) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return .cached(nil) }
        #endif
        if let data = try? Data(contentsOf: file), let cached = try? JSONDecoder().decode(Cache.self, from: data),
           now.timeIntervalSince(cached.attempted) < 86_400 {
            return .cached(cached.version)
        }
        try JSONEncoder().encode(Cache(attempted: now)).write(to: file, options: .atomic)
        return .fetch
    }

    package static func check(current: String, directory: URL) async -> String? {
        await check(current: current, directory: directory, now: Date()) { await ManifestRequest.fetch(manifest) }
    }

    static func check(current: String, directory: URL, now: Date, fetch: @Sendable () async -> Data?) async -> String? {
        guard components(current) != nil else { return nil }
        let file = directory.appendingPathComponent("terminal.json")
        do {
            switch try claim(file, now: now) {
            case .cached(let latest):
                return latest.flatMap { message(current: current, latest: $0) }
            case .fetch:
                guard let data = await fetch(), let latest = version(in: data) else { return nil }
                try JSONEncoder().encode(Cache(attempted: now, version: latest)).write(to: file, options: .atomic)
                return message(current: current, latest: latest)
            }
        } catch { return nil }
    }
}

/// One small, anonymous GET. URLSession serializes this request's delegate callbacks.
final class ManifestRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let limit = 256
    private var body = Data()
    private var redirected = false
    private let result: CheckedContinuation<Data?, Never>

    private init(_ result: CheckedContinuation<Data?, Never>) { self.result = result }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Noodle Terminal", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    static func fetch(_ url: URL) async -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        return await withCheckedContinuation { result in
            let session = URLSession(configuration: configuration, delegate: ManifestRequest(result), delegateQueue: nil)
            session.dataTask(with: request(url)).resume()
        }
    }

    /// GitHub redirects a release asset to its download host. Never carry headers from the redirect.
    static func isAsset(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "release-assets.githubusercontent.com" &&
            url.user == nil && url.password == nil && url.port == nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard !redirected, let url = request.url, Self.isAsset(url) else { return completionHandler(nil) }
        redirected = true
        completionHandler(Self.request(url))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let ok = (response as? HTTPURLResponse)?.statusCode == 200 && response.expectedContentLength <= Self.limit
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= Self.limit - body.count else { return dataTask.cancel() }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        result.resume(returning: error == nil && (task.response as? HTTPURLResponse)?.statusCode == 200 ? body : nil)
    }
}
