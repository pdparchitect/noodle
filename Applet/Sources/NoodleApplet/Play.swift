// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import NoodletRuntime
import SwiftUI

extension AppletRuntime {
  func showPlay() {
    PlayWindow.show(local: true, refresh: { [library] in [{ await library.refresh() }] }) { [library] in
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
      let existing = Set(self.sessions.keys)
      let response = await PlayAlert.$display.withValue(display) {
        await self.openAsking(entry.package)
      }
      guard !Task.isCancelled, window.playing == id else {
        self.discardPlay(response, existing: existing)
        return
      }
      if response.errorCode == "test-session-open" { return window.finish(id) }
      try self.beginPlay(response.checked(), display: display) { [weak window] in window?.finish(id) }
    }
  }

  /// A slow launch must not take focus after cancellation. Never stop an older
  /// session or a game another launch has since taken over.
  func discardPlay(_ response: AppletResponse, existing: Set<UUID>) {
    guard let id = response.sessionID, !existing.contains(id), let session = sessions[id],
          session.web?.isPlaying != true else { return }
    session.web?.window.close()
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
