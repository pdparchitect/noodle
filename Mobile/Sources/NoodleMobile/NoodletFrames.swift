// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import WebKit

/// Bounded histogram for one opening. Only the median, minimum rate and late count leave it.
struct NoodletFrameRates {
    private var bins = [Int](repeating: 0, count: 121)
    private var count = 0
    private var longest = 0.0
    private(set) var late = 0
    private var previous: (sequence: UInt64, time: Double)?
    private var longGap: Double?

    var typical: Double? {
        guard count > 0 else { return nil }
        var middle = (count - 1) / 2
        for (fps, n) in bins.enumerated() {
            if middle < n { return fps == 0 ? slowest : Double(fps) }
            middle -= n
        }
        return nil
    }

    var slowest: Double? { longest > 0 ? 1000 / longest : nil }

    private mutating func sample(_ ms: Double, lateAfter limit: Double) {
        guard ms.isFinite, (4...60_000).contains(ms) else { return }
        bins[min(120, Int((1000 / ms).rounded()))] += 1
        count += 1
        longest = max(longest, ms)
        if ms > limit { late += 1 }
    }

    mutating func page(_ body: Any) {
        guard let values = body as? NSArray, values.count <= 64 else { return }
        for case let value as NSNumber in values where CFGetTypeID(value) != CFBooleanGetTypeID() {
            sample(value.doubleValue, lateAfter: 25)
        }
    }

    mutating func pause() {
        previous = nil
        longGap = nil
    }

    /// The Hub sends changed pictures only. Ignore isolated long gaps on a still surface,
    /// but keep consecutive slow frames. The Hub targets 30 fps.
    mutating func displayed(sequence: UInt64, time: Double) {
        guard let previous else {
            self.previous = (sequence, time)
            return
        }
        guard sequence > previous.sequence else { return }
        self.previous = (sequence, time)
        let ms = (time - previous.time) * 1000
        if ms > 1000 {
            guard let longGap else {
                self.longGap = ms
                return
            }
            if longGap > 0 { sample(longGap, lateAfter: 50) }
            self.longGap = 0
        } else {
            longGap = nil
        }
        sample(ms, lateAfter: 50)
    }
}

/// No display link or polling. Only a measured opening registers for timing batches.
@MainActor final class NoodletFrames: NSObject, WKScriptMessageHandler {
    private var id: UUID?
    private var activity: PerformanceActivity?
    private var rates: NoodletFrameRates?
    private weak var web: WKWebView?
    private var active = true

    var recording: Bool { id != nil }

    func open(title: String, streamed: Bool) {
        let report = PerformanceReport.shared
        guard report.enabled, id == nil else { return }
        let id = report.openNoodlet(title: title, streamed: streamed)
        self.id = id
        activity = PerformanceActivity.begin(streamed ? .hubNoodlet : .noodlet)
        rates = NoodletFrameRates()
        report.onSnapshot(id: id) { [weak self] in
            guard let self, let typical = rates?.typical, let slowest = rates?.slowest else { return }
            PerformanceReport.shared.frames(id: id, typicalFPS: typical, slowestFPS: slowest, lateFrames: rates?.late ?? 0)
        }
    }

    func close() {
        guard let id else { return }
        PerformanceReport.shared.closeNoodlet(id)
        activity?.end()
        activity = nil
        self.id = nil
        rates = nil
        detach()
    }

    func setActive(_ active: Bool) {
        self.active = active
        rates?.pause()
    }

    func displayed(_ sequence: UInt64) {
        guard active else { return }
        rates?.displayed(sequence: sequence, time: ProcessInfo.processInfo.systemUptime)
    }

    private func detach() {
        guard let web else { return }
        web.configuration.userContentController.removeScriptMessageHandler(forName: "noodleFrameTimes")
        web.evaluateJavaScript("window.__noodleStopFrameTimes?.()", completionHandler: nil)
        self.web = nil
    }

    func install(on web: WKWebView, loaded: Bool) {
        guard recording, self.web !== web else { return }
        detach()
        self.web = web
        let controller = web.configuration.userContentController
        controller.add(self, name: "noodleFrameTimes")
        controller.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if loaded { web.evaluateJavaScript(Self.script, completionHandler: nil) }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard active, let web, message.webView === web, message.frameInfo.isMainFrame else { return }
        rates?.page(message.body)
    }

    // Observe the page's own animation callbacks. Multiple callbacks in one frame share a timestamp.
    // A callback requesting its successor is continuous even when a slow page takes over a second.
    static let script = """
    (() => {
      const sink = window.webkit?.messageHandlers?.noodleFrameTimes;
      if (!sink || window.__noodleStopFrameTimes) return;
      const request = window.requestAnimationFrame;
      const post = sink.postMessage.bind(sink);
      let last = null, inside = false, stopped = false, paused = false, first = true;
      let batch = [], timer = null;
      function flush() {
        if (timer !== null) clearTimeout(timer);
        timer = null;
        if (batch.length) {
          try { post(batch); } catch {}
          batch = [];
        }
      }
      function reset() { flush(); last = null; }
      function minimize(e) { paused = !!e.detail?.paused; reset(); }
      function observe(callback) {
        if (stopped || typeof callback !== 'function') return request.call(window, callback);
        const chained = inside;
        return request.call(window, function(time) {
          if (stopped || paused || document.hidden) return callback.call(this, time);
          if (time !== last) {
            const elapsed = time - last;
            if (last !== null && elapsed > 0 && (chained || elapsed <= 1000)) {
              batch.push(elapsed);
              if (first || batch.length >= 64) { first = false; flush(); }
              else if (timer === null) timer = setTimeout(flush, 500);
            }
            last = time;
          }
          inside = true;
          try { return callback.call(this, time); } finally { inside = false; }
        });
      }
      window.requestAnimationFrame = observe;
      document.addEventListener('visibilitychange', reset);
      window.addEventListener('pagehide', reset);
      window.addEventListener('noodleminimizechange', minimize);
      window.__noodleStopFrameTimes = () => {
        stopped = true;
        if (window.requestAnimationFrame === observe) window.requestAnimationFrame = request;
        document.removeEventListener('visibilitychange', reset);
        window.removeEventListener('pagehide', reset);
        window.removeEventListener('noodleminimizechange', minimize);
        reset();
        delete window.__noodleStopFrameTimes;
      };
    })();
    """
}
