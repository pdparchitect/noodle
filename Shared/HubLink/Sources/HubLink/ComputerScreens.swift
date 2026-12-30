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

    private static func file(_ id: UUID, in folder: URL) -> URL { folder.appendingPathComponent(id.uuidString + ".jpg") }
}

extension HubPairing {
    /// What was last on a computer's screen: at once the copy this device kept, then what the Hub has now. A Hub from
    /// before it kept them has none.
    public func screen(ofComputer id: UUID, show: (Data) -> Void) async {
        let folder = ComputerScreens.folder.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        let kept = ComputerScreens.kept(id, in: folder)
        if let kept { show(kept) }
        guard case .picture(let picture?) = try? await request(.picture(.computerScreen(id))), picture != kept, !Task.isCancelled else { return }
        ComputerScreens.keep(picture, of: id, in: folder)
        show(picture)
    }
}
