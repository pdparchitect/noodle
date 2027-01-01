// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFoundation

enum KeyboardAudio {
    static func buffer(_ packet: String) -> AVAudioPCMBuffer? {
        let parts = packet.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let rate = Double(parts[0]), (8000...96000).contains(rate),
              parts[1].count < 24000, let bytes = Data(base64Encoded: String(parts[1])), bytes.count == 4096 * 4,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = 4096
        bytes.copyBytes(to: UnsafeMutableRawBufferPointer(start: channel, count: bytes.count))
        return buffer
    }

    // Local HTML, no network or files. Stop late-arriving permission grants even after dismissal.
    static let microphone = """
    <!doctype html>
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
    <style>
    body { margin:0 }
    button { width:100%; height:50px; border:0; border-radius:14px; font:600 18px system-ui; color:white; background:#1858b6 }
    button.busy { background:#ba2921 }
    </style>
    <button type="button">Speak</button>
    <script>
    const button = document.querySelector('button')
    const post = value => window.webkit.messageHandlers.speech.postMessage(value)
    let active
    function cancel() {
        const run = active
        active = null
        if (run) {
            clearTimeout(run.limit)
            clearTimeout(run.stall)
            run.stream?.getTracks().forEach(track => track.stop())
            if (run.node) run.node.onaudioprocess = null
            run.audio?.close()
        }
        button.textContent = 'Speak'
        button.className = ''
    }
    function stop(run, reason) {
        if (active !== run) return
        cancel()
        post(reason)
    }
    async function start() {
        const run = active = {}
        post('pending')
        button.textContent = 'Cancel'
        button.className = 'busy'
        const blocked = () => stop(run, 'blocked')
        run.limit = setTimeout(blocked, 10000)
        try {
            const audio = run.audio = new AudioContext()
            await audio.resume()
            if (run !== active) return
            const stream = await navigator.mediaDevices.getUserMedia({audio:true, video:false})
            if (run !== active || document.hidden) {
                stream.getTracks().forEach(track => track.stop())
                stop(run, 'cancel')
                return
            }
            run.stream = stream
            const track = stream.getAudioTracks()[0]
            if (!track || track.readyState === 'ended' || track.muted) return blocked()
            track.onended = track.onmute = blocked
            const node = run.node = audio.createScriptProcessor(4096, 1, 1)
            const source = run.source = audio.createMediaStreamSource(stream)
            const watchdog = () => {
                clearTimeout(run.stall)
                run.stall = setTimeout(blocked, 3000)
            }
            node.onaudioprocess = event => {
                if (active !== run) return
                const samples = event.inputBuffer.getChannelData(0)
                if (samples.some(x => x !== 0)) watchdog()
                post(audio.sampleRate + ':' + btoa(String.fromCharCode(...new Uint8Array(samples.buffer, samples.byteOffset, samples.byteLength))))
            }
            source.connect(node)
            node.connect(audio.destination)
            post('start')
            button.textContent = 'Stop listening'
            clearTimeout(run.limit)
            run.limit = setTimeout(() => stop(run, 'finish'), 20000)
            watchdog()
        } catch { blocked() }
    }
    button.onclick = () => active ? stop(active, active.stream ? 'finish' : 'cancel') : start()
    const leave = () => { if (active) stop(active, 'cancel') }
    document.addEventListener('visibilitychange', () => { if (document.hidden) leave() })
    window.addEventListener('pagehide', leave)
    </script>
    """
}
