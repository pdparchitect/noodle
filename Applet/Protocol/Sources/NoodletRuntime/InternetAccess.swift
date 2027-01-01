// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletWeb
import WebKit

/// The Internet decision for this opening. Omit it for an unrestricted original.
/// A blocked first use can ask the host for a decision. The host replaces the page
/// when the policy changes. A blocked request is never queued for replay.
public struct NoodletInternetAccess {
    public let allowed: Bool
    fileprivate let onAttempt: @MainActor () -> Void

    public init(allowed: Bool, onAttempt: @escaping @MainActor () -> Void = {}) {
        self.allowed = allowed
        self.onAttempt = onAttempt
    }
}

@MainActor final class NoodletInternetGate: NSObject, WKScriptMessageHandler {
    private static let name = "noodletInternet"
    private var firstAttempt: (@MainActor () -> Void)?

    init?(_ access: NoodletInternetAccess?) {
        guard let access, !access.allowed else { return nil }
        firstAttempt = access.onAttempt
    }

    func attempted() {
        let ask = firstAttempt
        firstAttempt = nil
        ask?()
    }

    func attempted(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["https", "http", "ws", "wss", "ftp"].contains(scheme),
              url.host != nil, !WebNetwork.isLocalDestination(url) else { return }
        attempted()
    }

    func install(in controller: WKUserContentController) {
        // Content rules block loads silently. The package's CSP also reports the
        // rejected resource to an isolated listener, including the first script.
        controller.add(self, contentWorld: .defaultClient, name: Self.name)
        controller.addUserScript(WKUserScript(source: Self.listener, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: false, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: Self.peerPolicy, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: false))
    }

    func stop(in controller: WKUserContentController) {
        firstAttempt = nil
        controller.removeScriptMessageHandler(forName: Self.name, contentWorld: .defaultClient)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let origin = message.body as? String else { return }
        if origin == "peer" { attempted() }
        else if let url = URL(string: origin) { attempted(url) }
    }

    private static let listener = """
    (() => {
      const notify = origin => webkit.messageHandlers.\(name).postMessage(origin);
      window.addEventListener('securitypolicyviolation', event => {
        if (!event.isTrusted || event.disposition !== 'enforce') return;
        try { notify(new URL(event.blockedURI).origin); } catch {}
      }, true);
      window.addEventListener('noodlet-peer-request', () => notify('peer'), true);
    })();
    """

    // WKWebView has no public WebRTC switch. Disable ordinary use of the
    // page constructors as a precaution. This is not a network sandbox.
    private static let peerPolicy = """
    (() => {
      function unavailable() {
        window.dispatchEvent(new Event('noodlet-peer-request'));
        throw new DOMException('Internet is unavailable.', 'NotAllowedError');
      }
      for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
        if (name in window) Object.defineProperty(window, name, {value: unavailable, writable: false, configurable: false});
      }
    })();
    """
}
