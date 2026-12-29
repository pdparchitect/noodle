// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleLaunchChecks

// Opens Noodle Hub again when something other than quitting ended it, as macOS does to sandboxed apps when the disk runs
// low. launchd runs it while the Hub opens at login, and starts it again if it ends too. It is sandboxed because a
// sandboxed app may only register a sandboxed helper.
let hub = "com.pdparchitect.noodle.hub"
guard let note = AppRunningNote() else {
    NSLog("Noodle Hub's helper cannot reach the folder it shares with the Hub.")
    // launchd would start it again at once, to no better end.
    while true { sleep(3600) }
}
var last: Date?

func look() {
    let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: hub).isEmpty
    guard note.takesOver(isRunning: isRunning, last: last),
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: hub) else { return }
    last = Date()
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
        if let error { NSLog("Noodle Hub could not be opened again: \(error.localizedDescription)") }
    }
}

let changes = NSWorkspace.shared.observe(\.runningApplications, options: .initial) { _, _ in
    DispatchQueue.main.async { look() }
}
RunLoop.main.run()
