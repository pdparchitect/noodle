// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation

/// The guest's end of the agent's port in tests: says hello and answers frames as `answer` decides, as NoodleAgent.cs
/// does in Windows and NoodleAgent.swift in macOS. Never shipped.
public final class StandInGuest: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private var decoder = WindowsAgentFrame.Decoder()

    public init(_ handle: FileHandle, answer: @escaping (WindowsAgentFrame, StandInGuest) -> Void) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty, let frames = try? self.lock.withLock({ try self.decoder.append(data) }) else { return }
            for frame in frames { answer(frame, self) }
        }
    }

    deinit { handle.readabilityHandler = nil }

    /// Its hello, from the home Windows' agent has, or another's, as macOS's `/Users/agent`.
    public func hello(home: String = "C:\\Users\\agent") {
        let said: [String: String] = ["agent": "test", "computer": "NOODLE", "user": "agent", "home": home]
        send(100, channel: 0, payload: (try? JSONSerialization.data(withJSONObject: said)) ?? Data())
    }

    public func send(_ type: UInt8, channel: UInt32, payload: Data = Data()) {
        lock.withLock { handle.write(WindowsAgentFrame(type: type, channel: channel, payload: payload).encoded) }
    }
}
