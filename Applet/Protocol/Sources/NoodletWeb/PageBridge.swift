// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NoodletFormat

/// What a noodlet's page is given in every web engine: the scripts it starts with, and the answers
/// to what it asks through `noodle`. Its data and secrets go to a `NoodletStore`, its web requests
/// through `WebNetwork`, and what depends on the app running it to `host`.
@MainActor public final class NoodletBridge {
    public nonisolated static func dataChangeScript(path: String?, personal: Bool?) throws -> String {
        var detail: [String: Any] = ["path": NSNull(), "key": NSNull(), "personal": NSNull()]
        if let path, let personal {
            detail["path"] = path
            detail["personal"] = personal
            if path.hasPrefix("storage/"), path.hasSuffix(".json"),
               let key = path.dropFirst(8).dropLast(5).removingPercentEncoding {
                detail["key"] = key
            }
        }
        let json = try JSONSerialization.data(withJSONObject: detail)
        return "window.dispatchEvent(new CustomEvent('noodledatachange', {detail: \(String(decoding: json, as: UTF8.self))}))"
    }

    public static let unknownOperation = AppletError("Unknown bridge operation.")
    /// What every page may use; an app adds its own, such as "files" or "window".
    public static let commonFeatures = ["storage", "data", "secrets", "network"]

    /// What `noodle.features` lists for the page to check before it relies on something.
    public let features: [String]
    /// Answers a page operation the bridge leaves to its app. Throw `unknownOperation` for one it does not have.
    public var host: ((String, [String: Any]) async throws -> Any)?
    public let responses: NoodletResponses
    /// What every message from the page carries, where the engine cannot say which frame sent it: only
    /// the scripts given to the noodlet's own main page know it. Nil where the engine names the frame.
    public let token: String?
    public private(set) var stopped = false
    /// The noodlet's data and secrets.
    public let store: any NoodletStore
    private let haptics: NoodletHaptics?
    private let network: WebNetwork
    private let offline: Bool
    private let log: (String, String) -> Void

    /// `localNetwork` is whether the person allowed the noodlet this device and the network it is on,
    /// as it declared; `features` are what the app adds to those every page has; `cache` keeps what its
    /// web requests may use again.
    public init(store: any NoodletStore, features: [String] = [], localNetwork: Bool = false, offline: Bool = false,
                onInternetAttempt: (@MainActor @Sendable () -> Void)? = nil, cache: URLCache? = nil,
                responses: NoodletResponses? = nil, tokened: Bool = false, haptics: NoodletHaptics? = nil,
                log: @escaping (String, String) -> Void) {
        token = tokened ? UUID().uuidString + UUID().uuidString : nil
        self.store = store
        self.offline = offline
        self.responses = responses ?? NoodletResponses()
        self.log = log
        network = WebNetwork(localNetwork: localNetwork, cache: cache, onInternetAttempt: onInternetAttempt)
        self.haptics = haptics
        let common = offline ? ["storage", "data"] : Self.commonFeatures + (localNetwork ? ["local-network"] : [])
        self.features = common + (store.supportsPersonalStore ? ["personal"] : []) + features + (haptics == nil ? [] : ["haptics"])
    }

    /// Ends the page's web requests and the responses it never read.
    public func stop() {
        guard !stopped else { return }
        stopped = true
        haptics?.stop()
        network.stop()
        responses.discard()
    }

    /// Returns the (value, error) pair the page receives.
    public func handle(operation: String, body: [String: Any]) async -> (Any?, String?) {
        do {
            if offline && (operation == "fetch" || operation == "secret") {
                throw AppletError("Unavailable in offline applets.")
            }
            switch operation {
            case "haptics":
                return (!stopped && haptics?.play(body) == true, nil)
            case "fetch":
                // The body waits in a file, for the page to read from the package's own site.
                var reply = try await network.fetch(body)
                if let file = reply.removeValue(forKey: "file") as? URL {
                    if stopped { try? FileManager.default.removeItem(at: file) } else { reply["body"] = responses.serve(file).absoluteString }
                }
                return (reply, nil)
            case "cancelFetch":
                if let id = body["id"] as? String { network.cancel(id) }
                return (true, nil)
            case "log":
                log(body["level"] as? String ?? "console", body["text"] as? String ?? "")
                return (true, nil)
            default:
                var message = body
                message["operation"] = operation
                if let call = NoodletStoreCall(page: message) {
                    if call.isPersonal && !store.supportsPersonalStore { throw Self.unknownOperation }
                    return (try await store.perform(call).object, nil)
                }
                guard let host else { throw Self.unknownOperation }
                return (try await host(operation, body), nil)
            }
        } catch { return (nil, error.localizedDescription) }
    }

    /// A message from a page whose engine cannot say which frame sent it: answered only when it carries
    /// the token the noodlet's own main page was given.
    public func receive(_ message: [String: Any]) async -> (Any?, String?) {
        var body = message
        guard let token, body.removeValue(forKey: "token") as? String == token, let operation = body["operation"] as? String
        else { return (nil, "The bridge is available only to the \(AppletFormat.noun)'s main page.") }
        return await handle(operation: operation, body: body)
    }

    /// Whether a bridge message really came from the noodlet's own main page.
    public nonisolated static func isTrustedSource(isMainFrame: Bool, url: URL?) -> Bool {
        isMainFrame && url.map(NoodletPackageSite.contains) == true
    }

    /// Whether a page may capture what `needed` names: the manifest declares it and the package
    /// itself asks, never a frame of a site it embeds. `origin` and `frame` are the protocols of the
    /// origin the engine names and of the asking frame's own.
    public nonisolated static func mayCapture(_ needed: Set<String>, permissions: [String]?, origin: String, frame: String) -> Bool {
        NoodletPackageSite.isOrigin(origin) && NoodletPackageSite.isOrigin(frame) && needed.isSubset(of: Set(permissions ?? []))
    }

    /// The page's own script, which gives it `noodle` (or the app's name for it) before anything of its own runs.
    /// `root` is the package, whose extension says which name.
    public func script(root: URL) -> String {
        let scriptName = root.pathExtension == "noodlet" ? "noodle" : AppletFormat.scriptName
        let listed = (try? JSONSerialization.data(withJSONObject: features)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "(() => { const features = \(listed), scriptName = '\(scriptName)'\(declaredToken);\n\(Self.pageScript("Bridge"))\n})();"
    }

    /// The page's film clock and sound tap, which recordings use, as every page starts with them:
    /// `testClock` puts the clock under `step`.
    public func recordingScripts(testClock: Bool) -> [String] {
        ["(() => { const synthetic = \(testClock)\(declaredToken);\n\(Self.pageScript("Animation"))\n})();",
         "(() => { const noodleToken = \(quotedToken);\n\(Self.pageScript("Sound"))\n})();"]
    }

    /// The web's own Bluetooth API, for a page whose app answers its `bluetooth` operations.
    public func bluetoothScript() -> String {
        "(() => { const noodleToken = \(quotedToken);\n\(Self.pageScript("Bluetooth"))\n})();"
    }

    private var quotedToken: String { token.map { "'\($0)'" } ?? "null" }
    private var declaredToken: String { ", noodleToken = \(quotedToken)" }

    /// One of the scripts pages are given: Bridge, Animation, Sound or Bluetooth.
    public static func pageScript(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: "js") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// What the page is given to present itself as its manifest says: its background colour, and
    /// for an app the styles and viewport that keep it to its view. They carry no weight in the
    /// page's own styles, so it can take back what it wants, such as selectable text in a field.
    public static func presentation(of manifest: NoodletManifest) -> String? {
        var style = ""
        if let colour = manifest.backgroundColor, NoodletManifest.isHexColour(colour) {
            style += ":where(:root){background-color:\(colour)}"
        }
        var viewport: String?
        if manifest.display?.fitsView == true {
            style += ":where(html,body){overscroll-behavior:none;-webkit-user-select:none;user-select:none;"
                + "-webkit-touch-callout:none;-webkit-tap-highlight-color:transparent;touch-action:manipulation}"
            // Laid out for a desktop window, it keeps that window's width, scaled to fit the view.
            if (manifest.layout ?? .desktop) == .desktop {
                let width = Int((manifest.window ?? NoodletWindowOptions()).size(width: nil, height: nil).width)
                viewport = "width=\(width), user-scalable=no, viewport-fit=cover"
            } else {
                viewport = "width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover"
            }
        }
        guard !style.isEmpty || viewport != nil else { return nil }
        var script = "const style = document.createElement('style'); style.textContent = \(quoted(style));"
            + " document.documentElement.prepend(style);"
        if let viewport {
            // After the page's own, which it replaces: the last one counts.
            script += " const fit = () => { const meta = document.createElement('meta'); meta.name = 'viewport';"
                + " meta.content = \(quoted(viewport)); document.head.append(meta); };"
                + " if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', fit); else fit();"
        }
        return "(() => { \(script) })();"
    }

    private static func quoted(_ text: String) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8), as: UTF8.self)
            .dropFirst().dropLast().description
    }

    /// The content rules that keep a page off the network entirely, for an offline app.
    public static let offlineRules = #"""
        [
          {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}}
        ]
        """#
}
