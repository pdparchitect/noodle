// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import WebKit

/// Run with KeyboardAudio.swift on a Mac. No real audio input or microphone permission.
@MainActor private final class Probe: NSObject, WKScriptMessageHandler {
    var events: [String] = []
    var packets = 0

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        precondition(message.frameInfo.securityOrigin.host == "localhost")
        precondition(message.frameInfo.securityOrigin.protocol == "https")
        guard let text = message.body as? String else { fatalError("Expected an event") }
        guard text.hasPrefix("48000:") else {
            events.append(text)
            return
        }
        guard let buffer = KeyboardAudio.buffer(text), buffer.frameLength == 4096,
              buffer.floatChannelData?[0][3] == 0.125 else { fatalError("Invalid audio packet") }
        packets += 1
    }
}

@main struct Check {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let probe = Probe()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(probe, name: "speech")
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 340, height: 50), configuration: configuration)
        let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = web
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        web.loadHTMLString(KeyboardAudio.microphone, baseURL: URL(string: "https://localhost/"))
        for _ in 0..<100 where web.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        precondition(!web.isLoading)

        func run(_ command: String, expecting events: [String]) async throws {
            probe.events = []
            _ = try await web.evaluateJavaScript(command + "; void 0")
            for _ in 0..<100 where probe.events.count < events.count { try await Task.sleep(for: .milliseconds(50)) }
            precondition(probe.events == events, "Unexpected events \(probe.events)")
        }

        // A headless VM may consider the entire test window hidden. Simulate the panel lifecycle.
        try await run("""
        let stops=0, node, track, pending, hidden=false
        Object.defineProperty(document, 'hidden', {get: () => hidden})
        const getStream = () => {
            track = {stop(){stops++}}
            return {getAudioTracks:()=>[track], getTracks:()=>[track]}
        }
        Object.defineProperty(navigator, 'mediaDevices', {value:{getUserMedia:async()=>getStream()}})
        window.AudioContext = class {
            sampleRate=48000
            resume(){} close(){}
            createMediaStreamSource(){return {connect(){}}}
            createScriptProcessor(){return node={connect(){}}}
        }
        const frame=()=>node.onaudioprocess({inputBuffer:{getChannelData:()=>new Float32Array(4096).fill(0.125)}})
        button.click()
        """, expecting: ["pending", "start"])
        try await run("frame(); button.click()", expecting: ["finish"])
        try await run("button.click()", expecting: ["pending", "start"])
        try await run("window.dispatchEvent(new Event('pagehide'))", expecting: ["cancel"])
        try await run("button.click()", expecting: ["pending", "start"])
        try await run("track.onmute()", expecting: ["blocked"])
        try await run("button.click()", expecting: ["pending", "start"])
        try await run("hidden=true; document.dispatchEvent(new Event('visibilitychange'))", expecting: ["cancel"])
        try await run("hidden=false; navigator.mediaDevices.getUserMedia=()=>new Promise(ok=>pending=ok); button.click()",
                      expecting: ["pending"])
        try await run("button.click(); pending(getStream())", expecting: ["cancel"])
        try await run("navigator.mediaDevices.getUserMedia=()=>Promise.reject(new Error()); button.click()",
                      expecting: ["pending", "blocked"])
        let stops = try await web.evaluateJavaScript("stops")
        precondition(stops as? Int == 5 && probe.packets == 1)
        precondition(KeyboardAudio.buffer("44100:bad") == nil && KeyboardAudio.buffer("xyz") == nil)
        print("Keyboard capture checks passed")
    }
}
