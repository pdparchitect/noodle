// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

extension Process {
    /// Waits for the process to end on a thread of its own, never on the main thread. Swift 6.4's Foundation on Windows
    /// creates its pipes inheritable and starts every process inheriting what is, so a process another test starts
    /// meanwhile, such as a stand-in harness that runs for a while, can keep this one's pipe and its notice of ending
    /// open after it ended. Waiting on the main thread would then hold every main-actor test until that other process
    /// ends too, and fail their own timing.
    func ended() async {
        nonisolated(unsafe) let process = self
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Thread {
                process.waitUntilExit()
                done.resume()
            }.start()
        }
    }
}
