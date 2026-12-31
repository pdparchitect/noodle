// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleLaunchChecks

// Opens its app, Noodle Hub or Pion, again when something other than quitting ended it, as macOS does to sandboxed apps
// when the disk runs low. launchd runs it while the app opens at login, and starts it again if it ends too. It is
// sandboxed because a sandboxed app may only register a sandboxed helper. Its Info.plist names the app; see AppKeeper.
guard let app = Bundle.main.object(forInfoDictionaryKey: "NoodleKeptApp") as? String, let note = AppRunningNote() else {
    NSLog("The helper has no app to keep running, or cannot reach the folder it shares with it.")
    // launchd would start it again at once, to no better end.
    while true { sleep(3600) }
}
var last: Date?

func look() {
    let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: app).isEmpty
    guard note.takesOver(isRunning: isRunning, last: last),
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return }
    last = Date()
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
        if let error { NSLog("\(app) could not be opened again: \(error.localizedDescription)") }
    }
}

let changes = NSWorkspace.shared.observe(\.runningApplications, options: .initial) { _, _ in
    DispatchQueue.main.async { look() }
}
RunLoop.main.run()
