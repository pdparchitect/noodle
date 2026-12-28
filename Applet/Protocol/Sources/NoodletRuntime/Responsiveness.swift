// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletWeb
import WebKit

/// Hears that the page drew, from a script world of the app's own that the page cannot reach.
@MainActor final class NoodletDrawnHandler: NSObject, WKScriptMessageHandler {
    static let name = "noodleDrawn"
    /// Two frames after the document is parsed, so the first frame with the page's content is on screen.
    static let script = """
        (() => {
          const drawn = () => requestAnimationFrame(() => requestAnimationFrame(() =>
            webkit.messageHandlers.\(name).postMessage(0)));
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', drawn, { once: true });
          else drawn();
        })();
        """
    weak var page: NoodletPage?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        page?.drew()
    }
}
