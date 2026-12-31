// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import NoodletRuntime
import SwiftUI

extension AppletRuntime {
  func showPlay() {
    PlayWindow.show(local: true) { [library] in
      await library.refresh()
      return library.playEntries.map { entry in
        PlayTitle(id: entry.id, name: entry.title, game: entry.package.manifest.isGame, opened: library.openedAt[entry.id],
          picture: {
            if let picture = await CardPicture(library.thumbnail(of: entry))?.load() {
              return Image(decorative: picture, scale: 1)
            }
            return nil
          }, clip: {
            let file = library.clip(of: entry.id)
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
          })
      }
    } launch: { window, title, id in
      guard let entry = self.library.playEntries.first(where: { $0.id == title.id }) else {
        throw AppletError("This noodlet is no longer in the Library.")
      }
      let display = window.display
      let response = await self.openAsking(entry.package)
      if response.errorCode == "test-session-open" { return window.finish(id) }
      try self.beginPlay(response.checked(), display: display) { [weak window] in window?.finish(id) }
    }
  }

  /// A local launch and a request from Noodle use the very same game window.
  func beginPlay(_ response: AppletResponse, display: UInt32, ended: @escaping () -> Void) throws {
    guard let id = response.sessionID, let runner = sessions[id]?.web else {
      throw AppletError("The game closed before it could start.")
    }
    let screen = NSScreen.screens.first { ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == display }
    guard let screen = screen ?? NSScreen.main else { throw AppletError("There is no screen to play on.") }
    try runner.startPlay(on: screen, ended: ended)
  }
}

extension AppletLibrary {
  var playEntries: [LibraryEntry] {
    entries.filter { !hidden.contains($0.id) && !hub.contains($0.id) }
  }
}
