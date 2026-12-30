// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The tools a website offers through WebMCP. The page runtime exposes website tools only: it has no native
/// message handler, filesystem access, agent credentials, or way to invoke the Browser broker.
public enum BrowserWebMCP {
    /// Runs among the page's own scripts at the start of every document, in every frame.
    public static let source: String = {
        guard let source = try? BrowserResources.script("WebMCP") else { preconditionFailure("Missing bundled WebMCP runtime") }
        return source
    }()

    /// WebKit does not yet enforce the draft `tools` policy. Honor explicit
    /// response opt-outs at our native discovery/execution boundary as well.
    public static func permits(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse else { return false }
        if response.value(forHTTPHeaderField: "Origin-Agent-Cluster")?.trimmingCharacters(in: .whitespaces) == "?0" { return false }
        guard let policy = response.value(forHTTPHeaderField: "Permissions-Policy") else { return true }
        for directive in policy.split(separator: ",") {
            let parts = directive.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.first?.lowercased() == "tools" else { continue }
            guard parts.count == 2 else { return false }
            if parts[1] == "*" { continue }
            guard parts[1].hasPrefix("("), parts[1].hasSuffix(")") else { return false }
            let origins = parts[1].dropFirst().dropLast().split(whereSeparator: \.isWhitespace)
            if origins.contains("self") { continue }
            guard let url = response.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = components.scheme, let host = components.host else { return false }
            let defaultPort = (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80)
            let origin = "\(scheme)://\(host)" + (defaultPort ? "" : components.port.map { ":\($0)" } ?? "")
            if !origins.contains(Substring("\"" + origin + "\"")) { return false }
        }
        return true
    }
}

extension BrowserEngineTab {
    func webMCP(_ request: BrowserRequest) async throws -> String {
        let frame = request.frame ?? "main"
        guard page.webMCPAllowed, frame == "main" || pageFrames[frame] != nil else {
            throw BrowserError("WebMCP is disabled by this document's policy, or the frame is no longer available.")
        }
        if let url = pageFrames[frame]?.url, !url.isEmpty {
            guard page.webMCPFramePolicies[url.components(separatedBy: "#")[0]] != false else {
                throw BrowserError("WebMCP is disabled by the frame's response policy.")
            }
        }
        let source = """
            const bridge = globalThis.__noodleWebMCP;
            if (!bridge) throw Error('WebMCP runtime unavailable in this document. Reload and inspect the tab.');
            const result = await bridge[operation](toolID, argumentsJSON);
            result.frame = frameID;
            const text = JSON.stringify(result);
            if (new TextEncoder().encode(text).length > 1048576) throw Error('WebMCP result exceeds 1 MiB. The action may have completed; do not retry automatically.');
            return text;
            """
        do {
            guard let text = try await evaluate(source, arguments: [
                "operation": request.operation == .webMCPList ? "list" : "call",
                "toolID": request.toolID ?? "", "argumentsJSON": request.arguments ?? "{}", "frameID": frame
            ], frame: frame, world: .page) as? String else { throw BrowserError("Invalid WebMCP response.") }
            return text
        } catch {
            if request.operation == .webMCPCall {
                throw BrowserError("WebMCP call interrupted: \(error.localizedDescription) The action may have run. Inspect the tab before retrying.")
            }
            throw error
        }
    }
}
