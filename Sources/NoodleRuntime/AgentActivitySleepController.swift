// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity
#if os(Windows)
import WinSDK
#endif

@MainActor
public final class AgentActivitySleepController {
    #if os(Windows)
    private var request: PowerRequest?
    var isPreventingIdleSleep: Bool { request != nil }
    #else
    private var activity: NSObjectProtocol?
    #endif

    /// Only a Mac or a PC sleeps while bots work; a server stays up on its own.
    func update(shouldPreventIdleSleep: Bool) {
        #if canImport(Darwin)
        if shouldPreventIdleSleep, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled],
                reason: Self.reason
            )
        } else if !shouldPreventIdleSleep, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        #elseif os(Windows)
        if !shouldPreventIdleSleep { request = nil } else if request == nil { request = PowerRequest(reason: Self.reason) }
        #endif
    }

    private static var reason: String { "\(ProductIdentity.current.name) agents are working" }

    deinit {
        #if canImport(Darwin)
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
        }
        #endif
    }
}

#if os(Windows)
/// Keeps Windows from sleeping when idle until it is let go; `powercfg /requests` lists it with its reason. Nil when
/// Windows refuses.
private final class PowerRequest {
    private let handle: HANDLE

    init?(reason: String) {
        var words = Array(reason.utf16) + [0]
        let made = words.withUnsafeMutableBufferPointer { words -> HANDLE? in
            var context = REASON_CONTEXT()
            context.Version = ULONG(POWER_REQUEST_CONTEXT_VERSION)
            context.Flags = DWORD(POWER_REQUEST_CONTEXT_SIMPLE_STRING)
            context.Reason.SimpleReasonString = words.baseAddress
            return PowerCreateRequest(&context)
        }
        guard let made, made != INVALID_HANDLE_VALUE else { return nil }
        guard PowerSetRequest(made, PowerRequestSystemRequired) else {
            CloseHandle(made)
            return nil
        }
        handle = made
    }

    deinit {
        PowerClearRequest(handle, PowerRequestSystemRequired)
        CloseHandle(handle)
    }
}
#endif
