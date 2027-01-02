// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletFormat
import NoodletWeb
import WebKit

/// Hands Apple's WebKit the package's site, as `NoodletPackageSite` serves it.
@MainActor final class NoodletPackageScheme: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = NoodletPackageSite.scheme

    private let root: URL
    private var running: Set<ObjectIdentifier> = []
    /// Responses to the page's web requests, which the page's bridge hands out.
    let responses: NoodletResponses
    private let offline: Bool
    private let restrictInternet: Bool

    init(root: URL, offline: Bool = false, restrictInternet: Bool = false, responses: NoodletResponses) {
        self.root = root
        self.offline = offline
        self.restrictInternet = restrictInternet
        self.responses = responses
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        running.insert(id)
        let request = task.request
        let root = root, offline = offline, restrictInternet = restrictInternet
        let response = responses.take(request.url)
        Task.detached { [weak self] in
            let reply = response.map(NoodletPackageSite.reply(sending:)) ?? NoodletPackageSite.reply(
                to: request.url, method: request.httpMethod, range: request.value(forHTTPHeaderField: "Range"), root: root,
                offline: offline, restrictInternet: restrictInternet)
            let url = request.url ?? URL(string: "\(NoodletPackageSite.scheme)://\(NoodletPackageSite.host)/")!
            let head = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            guard await self?.send(head, to: task, id: id) == true else { return }
            if let body = reply.body, await self?.send(body, to: task, id: id) != true { return }
            var left = reply.length
            while left > 0, let file = reply.file {
                let data = (try? file.read(upToCount: min(left, NoodletPackageSite.chunk))) ?? Data()
                guard !data.isEmpty, await self?.send(data, to: task, id: id) == true else { break }
                left -= data.count
            }
            await self?.finish(task, id: id)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.remove(ObjectIdentifier(task))
    }

    /// WebKit throws if a task hears anything after it was stopped.
    private func send(_ response: URLResponse, to task: any WKURLSchemeTask, id: ObjectIdentifier) -> Bool {
        guard running.contains(id) else { return false }
        task.didReceive(response)
        return true
    }

    private func send(_ data: Data, to task: any WKURLSchemeTask, id: ObjectIdentifier) -> Bool {
        guard running.contains(id) else { return false }
        task.didReceive(data)
        return true
    }

    private func finish(_ task: any WKURLSchemeTask, id: ObjectIdentifier) {
        guard running.remove(id) != nil else { return }
        task.didFinish()
    }
}
