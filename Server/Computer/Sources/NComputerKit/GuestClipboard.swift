// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import ComputerService
import Foundation
import SurfaceEncoding
import SurfaceWire

/// macOS and Ubuntu already run commands in the signed-in session. Use a fresh pipe, never a terminal,
/// a file, an argument containing clipboard text, or a replayable shell.
enum GuestClipboard {
    static let mac = """
        test -x /usr/bin/pbcopy || exit 1
        export LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8
        printf '+'
        exec /usr/bin/pbcopy >/dev/null 2>&1
        """
    // These tools fork a clipboard owner which outlives the command. Inheriting the agent's
    // process descriptors keeps its completion signal open, so isolate the tool's descriptors.
    static let ubuntu = """
        if [ -n "$WAYLAND_DISPLAY" ] && [ -x /usr/bin/wl-copy ]; then
            set -- /usr/bin/wl-copy --type 'text/plain;charset=utf-8'
        elif [ -n "$DISPLAY" ] && [ -x /usr/bin/xclip ]; then
            set -- /usr/bin/xclip -selection clipboard -in
        else
            exit 127
        fi
        test -x /usr/bin/python3 || exit 127
        printf '+'
        exec /usr/bin/python3 -I -S -c 'import subprocess,sys; sys.exit(subprocess.call(sys.argv[1:], close_fds=True))' "$@" >/dev/null 2>&1
        """

    static func write(_ text: String, to agent: WindowsAgent, macOS: Bool) async throws {
        let failed = ComputerError("The clipboard is unavailable.")
        guard agent.hello != nil, SurfacePaste.rejection(for: text) == nil else { throw failed }
        let request = try JSONSerialization.data(withJSONObject: ["cmd": macOS ? mac : ubuntu, "pty": false])
        let (frames, replies) = AsyncStream<WindowsAgentFrame>.makeStream(bufferingPolicy: .bufferingOldest(2))
        let channel = agent.open { frame in
            // Termination, disconnect or a fresh hello invalidates this request.
            if frame.type == 101 || frame.type == 102 { replies.yield(frame) }
            if frame.type == 102 || frame.type == 111 { replies.finish() }
        }
        let timer = Task {
            try await Task.sleep(for: .seconds(10))
            replies.finish()
        }
        var exited = false
        defer {
            timer.cancel()
            if !exited && agent.isOpen(channel) { agent.send(5, channel: channel) }
            agent.close(channel)
        }
        try Task.checkCancellation()
        agent.send(1, channel: channel, payload: request)
        var sent = false
        for await reply in frames {
            try Task.checkCancellation()
            if reply.type == 101 {
                guard !sent, reply.payload == Data("+".utf8), agent.isOpen(channel) else { break }
                sent = true
                agent.send(2, channel: channel, payload: Data(text.utf8))
                agent.send(4, channel: channel)
            } else if reply.payload.count == 4 {
                exited = true
                guard agent.isOpen(channel) else { throw failed }
                let code = reply.payload.withUnsafeBytes { $0.loadUnaligned(as: Int32.self).littleEndian }
                if !macOS && !sent && code == 127 { throw SurfacePasteFailure.clipboardTool }
                guard sent && code == 0 else { throw failed }
                return
            }
        }
        throw failed
    }
}
