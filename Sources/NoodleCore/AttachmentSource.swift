// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import AppletBridge

public enum AttachmentSource {
    public struct InvalidSource: LocalizedError {
        public var errorDescription: String? {
            let links = AppletFormat.embeddedScheme.map { $0 + "://" } ?? "noodlet:// / noodlet-dev://"
            return "Attach a local file path, file:/// URL, public HTTP/HTTPS URL, or \(links) UUID link."
        }
    }

    public static func resolve(_ value: String, relativeTo directory: URL) throws -> URL {
        guard !value.isEmpty else { throw InvalidSource() }
        #if os(Windows)
        // A drive letter, as in C:/Users or C:\Users, starts a path, not a URL scheme.
        if WindowsPath.isAbsolute(value) { return URL(fileURLWithPath: value).standardizedFileURL }
        #endif
        if let components = URLComponents(string: value), let scheme = components.scheme?.lowercased() {
            if let url = components.url, let canonical = NoodletLink.canonical(url) { return canonical }
            switch scheme {
            case "http", "https":
                guard let url = components.url, let safe = MessageLink.publicWebURL(from: url, preservingFragment: true) else {
                    throw InvalidSource()
                }
                return safe
            case "file":
                guard components.host == nil || components.host == "" || components.host?.lowercased() == "localhost",
                      components.user == nil, components.password == nil, components.port == nil,
                      components.query == nil, components.fragment == nil,
                      components.path.hasPrefix("/"), let url = components.url, url.isFileURL else { throw InvalidSource() }
                return URL(fileURLWithPath: url.path).standardizedFileURL
            default: throw InvalidSource()
            }
        }
        return URL(fileURLWithPath: (value as NSString).expandingTildeInPath, relativeTo: directory).standardizedFileURL
    }
}
