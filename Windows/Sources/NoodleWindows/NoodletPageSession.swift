// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletFormat

/// A launch has a fresh site even if another window has the same Hub grant.
struct NoodletPageSession {
    let id = UUID()
    let token = UUID().uuidString
    var host: String { id.uuidString.lowercased() + ".invalid" }
    var origin: String { "https://" + host }

    func entry(_ path: String) throws -> String {
        try NoodletPath.validate(path)
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = "/" + path
        guard let result = parts.string else { throw AppletError("Invalid entry page.") }
        return result
    }

    func file(_ url: URL) -> String? {
        guard url.scheme == "https", url.host == host, url.port == nil, url.user == nil, url.password == nil,
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path, path.hasPrefix("/") else { return nil }
        let relative = String(path.dropFirst())
        do { try NoodletPath.validate(relative); return relative } catch { return nil }
    }

    func bridge(_ source: String, personal: Bool) -> String {
        """
        (() => {
          if (window !== window.top || location.origin !== '\(origin)') return;
          const transport = window.chrome.webview, pending = new Map();
          const features = ['browser-fetch','storage','data'\(personal ? ",'personal'" : "")], scriptName = 'noodle';
          transport.addEventListener('message', ({data}) => {
            const callback = pending.get(data.id);
            if (!callback) return;
            pending.delete(data.id);
            if (data.ok) callback.resolve(data.value);
            else callback.reject(new Error('This request could not be completed.'));
          });
          const webkit = {messageHandlers:{noodle:{postMessage(body) {
            if (body.operation === 'log') return Promise.resolve();
            if (pending.size >= 32) return Promise.reject(new Error('Too many pending requests.'));
            const id = crypto.randomUUID();
            return new Promise((resolve,reject) => {
              pending.set(id,{resolve,reject});
              transport.postMessage(JSON.stringify({token:'\(token)',id,body}));
            });
          }}}};
          Object.defineProperty(window, 'webkit', {value:webkit});
          \(source)
        })();
        """
    }

    func decode(_ json: String) throws -> (UUID, String) {
        guard json.utf8.count <= 24 * 1024 * 1024,
              let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              object["token"] as? String == token, let text = object["id"] as? String,
              let id = UUID(uuidString: text), let body = object["body"] as? [String: Any] else {
            throw AppletError("Invalid page request.")
        }
        return (id, String(decoding: try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes]), as: UTF8.self))
    }
}
