// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#else
import Glibc
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NoodletFormat

/// Per-noodlet HTTP requests, independent of browser CORS and browser credentials.
/// Internet and local network permissions are checked separately.
@MainActor public final class WebNetwork {
  /// The largest request body.
  public static let limit = 16 * 1_048_576
  /// The largest response, which waits in a file until the page reads it.
  public nonisolated static let responseLimit = 1 << 30
  private var stopped = false
  private var requests: [String: Task<[String: Any], Error>] = [:]
  private let localNetwork: Bool
  private let cache: URLCache?
  private let onInternetAttempt: (@MainActor @Sendable () -> Void)?
  public static let localRefusal = "This noodlet reaches only the public web. To reach this device or its network, declare the local-network permission."

  /// `localNetwork` is whether the person allowed the noodlet the local network; without it,
  /// requests and the redirects they follow keep to public addresses. `cache` keeps what may be used again.
  /// Supplying an attempt handler keeps the Internet closed for the lifetime of this page.
  public init(localNetwork: Bool = false, cache: URLCache? = nil, onInternetAttempt: (@MainActor @Sendable () -> Void)? = nil) {
    self.localNetwork = localNetwork
    self.cache = cache
    self.onInternetAttempt = onInternetAttempt
  }
  /// How much each noodlet's cache may hold, unless the person says otherwise.
  public nonisolated static let cacheLimit = 256 << 20
  /// A noodlet's own cache in `folder`; none, and nothing left there, without a limit. Linux's
  /// Foundation has not been shown to keep to the same rules, so nothing is kept there.
  public nonisolated static func cache(at folder: URL, limit: Int = cacheLimit) -> URLCache? {
    #if canImport(Darwin)
    guard limit > 0 else {
      try? FileManager.default.removeItem(at: folder)
      return nil
    }
    return URLCache(memoryCapacity: 0, diskCapacity: limit, directory: folder)
    #else
    return nil
    #endif
  }
  /// The cache `request` may use, set to follow the page's `cache` setting as a browser does. Only
  /// what is asked without credentials is kept, so an unknown header, which may carry one, keeps nothing.
  private func cache(for request: inout URLRequest, mode: String) throws -> URLCache? {
    let policies: [String: URLRequest.CachePolicy] = [
      "default": .useProtocolCachePolicy, "no-store": .reloadIgnoringLocalCacheData, "reload": .reloadIgnoringLocalCacheData,
      "no-cache": .reloadRevalidatingCacheData, "force-cache": .returnCacheDataElseLoad, "only-if-cached": .returnCacheDataDontLoad,
    ]
    guard let policy = policies[mode] else { throw AppletError("Invalid cache mode.") }
    let plain = (request.allHTTPHeaderFields ?? [:]).keys.allSatisfy { ["accept", "accept-language"].contains($0.lowercased()) }
    guard let cache, mode != "no-store", request.httpMethod == "GET", plain else { return nil }
    request.cachePolicy = policy
    return cache
  }
  public func cancel(_ id: String) { requests[id]?.cancel() }
  public func stop() {
    stopped = true
    for task in requests.values { task.cancel() }
    requests.removeAll()
  }
  public func fetch(_ body: [String: Any]) async throws -> [String: Any] {
    guard !stopped else { throw CancellationError() }
    guard let id = body["id"] as? String, id.count <= 100,
      requests[id] == nil, requests.count < 8
    else { throw AppletError("A noodlet supports up to eight concurrent web requests.") }
    var request = try Self.request(body)
    // Never resolve an Internet name, consult a shared cache or send a body before consent.
    if let onInternetAttempt, let url = request.url {
      guard Self.isLocalDestination(url) else {
        onInternetAttempt()
        throw AppletError("Internet access is off for this noodlet.")
      }
      guard localNetwork else { throw AppletError(Self.localRefusal) }
    }
    let cache = try cache(for: &request, mode: body["cache"] as? String ?? "default")
    let mode = body["redirect"] as? String ?? "follow"
    guard ["follow", "error", "manual"].contains(mode) else {
      throw AppletError("Invalid redirect mode.")
    }
    if !localNetwork, let host = request.url?.host {
      switch await Task.detached(operation: { Self.isPublic(host: host) }).value {
      case true?: break
      case false?: throw AppletError(Self.localRefusal)
      case nil:
        // Offline, what the page is happy to have from the cache still comes from there.
        guard request.cachePolicy == .returnCacheDataElseLoad, cache?.cachedResponse(for: request) != nil else {
          throw AppletError("Could not find \(host.prefix(100)).")
        }
        request.cachePolicy = .returnCacheDataDontLoad
      }
    }
    guard !stopped else { throw CancellationError() }
    let policy = RedirectPolicy(mode: mode, localNetwork: localNetwork, onInternetAttempt: onInternetAttempt)
    let task = Task { [request] in try await Self.perform(request, policy: policy, cache: cache) }
    requests[id] = task
    defer { requests.removeValue(forKey: id) }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
  public static func request(_ body: [String: Any]) throws -> URLRequest {
    guard let address = body["url"] as? String, address.utf8.count <= 8192,
      let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
      url.host != nil, url.user == nil, url.password == nil
    else {
      throw AppletError("Web requests require an HTTP or HTTPS URL without embedded credentials.")
    }
    let method = (body["method"] as? String ?? "GET").uppercased()
    guard !method.isEmpty, method.count <= 32,
      method.utf8.allSatisfy({ $0 >= 65 && $0 <= 90 }),
      !["CONNECT", "TRACE", "TRACK"].contains(method)
    else { throw AppletError("Unsupported HTTP method.") }
    var request = URLRequest(url: url, timeoutInterval: 60)
    request.httpMethod = method
    request.httpShouldHandleCookies = false
    if let headers = body["headers"] as? [String: String] {
      guard headers.count <= 100,
        headers.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= 65536
      else { throw AppletError("Request headers exceed 64 KiB.") }
      for (key, value) in headers {
        guard !key.isEmpty, !key.contains(where: { $0.isWhitespace || $0 == ":" }),
          !key.utf8.contains(13), !key.utf8.contains(10), !value.utf8.contains(13), !value.utf8.contains(10), !value.utf8.contains(0)
        else { throw AppletError("Invalid HTTP header.") }
        // URLSession supplies framing; the caller may explicitly supply API credentials.
        if !["host", "content-length", "connection", "transfer-encoding"].contains(key.lowercased())
        {
          request.setValue(value, forHTTPHeaderField: key)
        }
      }
    }
    if let encoded = body["body"] as? String {
      guard encoded.utf8.count <= (limit + 2) / 3 * 4,
        let bytes = Data(base64Encoded: encoded), bytes.count <= limit,
        !["GET", "HEAD"].contains(method)
      else {
        throw AppletError("Request body must fit in 16 MiB and cannot be used with GET or HEAD.")
      }
      request.httpBody = bytes
    }
    return request
  }
  /// Classify without DNS. An unknown name requires Internet permission first.
  public nonisolated static func isLocalDestination(_ url: URL) -> Bool {
    guard let host = url.host?.lowercased() else { return false }
    let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if name == "localhost" || name == "localhost." { return true }
    var v4 = in_addr(), v6 = in6_addr()
    guard inet_pton(AF_INET, name, &v4) == 1 || inet_pton(AF_INET6, name, &v6) == 1 else { return false }
    return !isPublic(address: name)
  }

  /// Whether every address `host` names is on the public internet, or nil when it names none.
  /// The connection resolves it again, so a name that changes its answer in between still gets
  /// through; this keeps out plain local addresses and names for them.
  nonisolated static func isPublic(host: String) -> Bool? {
    let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    #if os(Windows)
    // A page can be the first user of Winsock, before URLSession starts.
    var sockets = WSADATA()
    guard WSAStartup(0x0202, &sockets) == 0 else { return nil }
    defer { _ = WSACleanup() }
    var hints = ADDRINFOW()
    hints.ai_socktype = SOCK_STREAM
    var list: UnsafeMutablePointer<ADDRINFOW>?
    let status = name.withCString(encodedAs: UTF16.self) { GetAddrInfoW($0, nil, &hints, &list) }
    guard status == 0, let list else { return nil }
    defer { FreeAddrInfoW(list) }
    #else
    var hints = addrinfo()
    #if canImport(Darwin)
    hints.ai_socktype = SOCK_STREAM
    #else
    hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
    #endif
    var list: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(name, nil, &hints, &list) == 0, let list else { return nil }
    defer { freeaddrinfo(list) }
    #endif
    var addresses: [String] = []
    for entry in sequence(first: list, next: { $0.pointee.ai_next }) {
      var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      #if os(Windows)
      // Winsock stores a size_t in addrinfo but takes an int and a DWORD here.
      guard let length = Int32(exactly: entry.pointee.ai_addrlen) else { return nil }
      let result = getnameinfo(entry.pointee.ai_addr, length, &text, DWORD(text.count), nil, 0, NI_NUMERICHOST)
      #else
      let result = getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST)
      #endif
      guard result == 0 else { return nil }
      addresses.append(String(cString: text).split(separator: "%").first.map(String.init) ?? "")
    }
    return addresses.isEmpty ? nil : addresses.allSatisfy(isPublic(address:))
  }

  /// Whether a numeric address is on the public internet, not loopback, private, link-local,
  /// shared, multicast or reserved, including IPv4 carried inside IPv6.
  public nonisolated static func isPublic(address: String) -> Bool {
    var v4 = in_addr(), v6 = in6_addr()
    if inet_pton(AF_INET, address, &v4) == 1 {
      return isPublic(v4: withUnsafeBytes(of: v4) { Array($0) })
    }
    guard inet_pton(AF_INET6, address, &v6) == 1 else { return false }
    let b = withUnsafeBytes(of: v6) { Array($0) }
    if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return isPublic(v4: Array(b[12...])) }
    if b[0..<12].allSatisfy({ $0 == 0 }) { return false }
    if b[0..<12] == [0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0] { return isPublic(v4: Array(b[12...])) }
    if b[0] & 0xfe == 0xfc || b[0] == 0xff || (b[0] == 0xfe && b[1] & 0x80 == 0x80) { return false }
    return true
  }

  private nonisolated static func isPublic(v4 b: [UInt8]) -> Bool {
    switch (b[0], b[1], b[2]) {
    case (0, _, _), (10, _, _), (127, _, _), (169, 254, _), (192, 168, _), (192, 0, 0), (224...255, _, _): false
    case (100, 64...127, _), (172, 16...31, _), (198, 18...19, _): false
    default: true
    }
  }

  private static func perform(_ request: URLRequest, policy: RedirectPolicy, cache: URLCache?) async throws -> [String: Any]
  {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = cache
    configuration.timeoutIntervalForResource = 600
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("NoodletResponse-\(Foundation.UUID().uuidString)")
    let download = ResponseFile(file, redirect: policy)
    // The session's own delegate, as Linux's Foundation has no delegate for each task.
    let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let response: HTTPURLResponse
    do {
      response = try await download.run(request, in: session)
    } catch {
      try? FileManager.default.removeItem(at: file)
      throw error
    }
    var headers: [String: String] = [:]
    for (key, value) in response.allHeaderFields {
      headers[String(describing: key)] = String(describing: value)
    }
    return [
      "url": response.url?.absoluteString ?? request.url!.absoluteString,
      "status": response.statusCode, "headers": headers, "file": file,
      "redirected": response.url != request.url,
    ]
  }
}

/// Writes a response's body to `file` as it arrives, refusing one larger than the limit.
final class ResponseFile: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let file: URL
  private let redirect: RedirectPolicy
  private let lock = NSLock()
  private var handle: FileHandle?
  private var written = 0
  private var response: HTTPURLResponse?
  private var failure: Error?
  private var done: CheckedContinuation<HTTPURLResponse, Error>?

  init(_ file: URL, redirect: RedirectPolicy) {
    self.file = file
    self.redirect = redirect
  }

  func run(_ request: URLRequest, in session: URLSession) async throws -> HTTPURLResponse {
    let task = session.dataTask(with: request)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        lock.withLock { done = continuation }
        task.resume()
      }
    } onCancel: { task.cancel() }
  }

  private func fail(_ message: String) -> URLSession.ResponseDisposition {
    lock.withLock { failure = AppletError(message) }
    return .cancel
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    redirect.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request,
                        completionHandler: completionHandler)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                  completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    guard let response = response as? HTTPURLResponse else {
      return completionHandler(fail("The server did not return an HTTP response."))
    }
    if redirect.mode == "error", (300..<400).contains(response.statusCode),
      response.value(forHTTPHeaderField: "Location") != nil
    {
      return completionHandler(fail("The server returned a redirect."))
    }
    guard response.expectedContentLength <= WebNetwork.responseLimit else {
      return completionHandler(fail("Response exceeds 1 GiB."))
    }
    guard FileManager.default.createFile(atPath: file.path, contents: nil),
      let handle = try? FileHandle(forWritingTo: file)
    else { return completionHandler(fail("The response could not be kept.")) }
    lock.withLock {
      self.response = response
      self.handle = handle
    }
    completionHandler(.allow)
  }

  /// A failure is not kept, or a page that prefers the cache would never get past it.
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposed: CachedURLResponse,
                  completionHandler: @escaping (CachedURLResponse?) -> Void) {
    guard (proposed.response as? HTTPURLResponse)?.statusCode == 200 else { return completionHandler(nil) }
    // The system keeps it by where a redirect led; the page asks for it by where it started.
    if let asked = dataTask.originalRequest, asked.cachePolicy == .returnCacheDataElseLoad, asked.url != proposed.response.url {
      session.configuration.urlCache?.storeCachedResponse(proposed, for: asked)
    }
    completionHandler(proposed)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let kept: Bool = lock.withLock {
      written += data.count
      guard written <= WebNetwork.responseLimit, (try? handle?.write(contentsOf: data)) != nil else { return false }
      return true
    }
    if !kept {
      lock.withLock { failure = failure ?? AppletError(written > WebNetwork.responseLimit ? "Response exceeds 1 GiB." : "The response could not be kept.") }
      dataTask.cancel()
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let (continuation, result): (CheckedContinuation<HTTPURLResponse, Error>?, Result<HTTPURLResponse, Error>) = lock.withLock {
      try? handle?.close()
      handle = nil
      let continuation = done
      done = nil
      if let failure { return (continuation, .failure(failure)) }
      if let error { return (continuation, .failure(error)) }
      guard let response else { return (continuation, .failure(AppletError("The server did not return an HTTP response."))) }
      return (continuation, .success(response))
    }
    continuation?.resume(with: result)
  }
}

final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  let mode: String
  let localNetwork: Bool
  private let onInternetAttempt: (@MainActor @Sendable () -> Void)?
  init(mode: String, localNetwork: Bool, onInternetAttempt: (@MainActor @Sendable () -> Void)? = nil) {
    self.mode = mode
    self.onInternetAttempt = onInternetAttempt
    self.localNetwork = localNetwork
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard mode == "follow", let url = request.url,
      ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil,
      url.password == nil
    else {
      completionHandler(nil)
      return
    }
    if let onInternetAttempt {
      guard localNetwork, WebNetwork.isLocalDestination(url) else {
        completionHandler(nil)
        Task { @MainActor in onInternetAttempt() }
        return
      }
    } else if !localNetwork && url.host.flatMap(WebNetwork.isPublic(host:)) != true {
      completionHandler(nil)
      return
    }
    var next = request
    if url.host != response.url?.host || url.port != response.url?.port
      || url.scheme != response.url?.scheme
    {
      for header in ["Authorization", "Cookie", "Proxy-Authorization"] {
        next.setValue(nil, forHTTPHeaderField: header)
      }
    }
    completionHandler(next)
  }
}
