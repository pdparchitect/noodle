// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// Pictures of what was last on computers' screens, for their cards.
public enum ComputerScreens {
    public static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Computer Screens", isDirectory: true)

    public static func kept(_ id: UUID, in folder: URL) -> Data? { try? Data(contentsOf: file(id, in: folder)) }

    public static func keep(_ picture: Data, of id: UUID, in folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? picture.write(to: file(id, in: folder), options: .atomic)
    }

    /// Show a kept screen first. The user or their computers may change while the Hub answers.
    @MainActor public static func load(_ id: UUID, in folder: URL, allowed: () -> Bool,
                                      request: (LinkRequest) async throws -> LinkResponse,
                                      write: ((Data, URL) throws -> Void)? = nil, show: (Data?) -> Void) async {
        guard !Task.isCancelled, allowed() else { return }
        let kept = kept(id, in: folder)
        if let kept { show(kept) }
        guard case .picture(let picture) = try? await request(.picture(.computerScreen(id))),
              !Task.isCancelled, allowed(), picture != kept else { return }
        // The Hub's bytes are ready to display even if this device cannot save a copy.
        if let picture {
            if let write {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? write(picture, file(id, in: folder))
            } else {
                keep(picture, of: id, in: folder)
            }
        }
        show(picture)
    }

    public static func file(_ id: UUID, in folder: URL) -> URL { folder.appendingPathComponent(id.uuidString + ".jpg") }
}

extension HubPairing {
    /// What was last on a computer's screen: at once the copy this device kept, then what the Hub has now. A Hub from
    /// before it kept them has none.
    public func screen(ofComputer id: UUID, show: (Data) -> Void) async {
        let folder = ComputerScreens.folder.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        await ComputerScreens.load(id, in: folder, allowed: { true }, request: request) { data in
            if let data { show(data) }
        }
    }
}
