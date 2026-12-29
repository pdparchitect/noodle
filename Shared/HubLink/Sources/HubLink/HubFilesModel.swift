// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation

/// What a computer's panel shows, one at a time.
public enum HubComputerPart: CaseIterable, Sendable {
    case live, files, terminal

    /// What the live view is called. On a computer without a screen a card shows the terminal its bot opened, which is not
    /// the person's own.
    public static func liveTitle(hasDesktop: Bool?) -> String { hasDesktop == false ? "Bot’s Terminal" : "Desktop" }

    /// What can be shown of a computer: live from a `card` a bot shared, or from the person's own list when it has a desktop
    /// and the Hub opens it without a card; its files and a terminal only when it is the person's (`kept`), since a shared
    /// bot's card may show someone else's.
    public static func offered(card: Bool, kept: LinkComputer?, status: LinkStatus?) -> [Self] {
        var parts: [Self] = []
        if card || (kept.map { $0.hasDesktop != false } == true && status?.opensComputerSurfaces == true) { parts.append(.live) }
        guard kept != nil else { return parts }
        if status?.browsesComputerFiles == true { parts.append(.files) }
        if status?.opensComputerTerminals == true { parts.append(.terminal) }
        return parts
    }
}

/// Where a computer's Files have been, what is chosen in them and what they leave out.
@MainActor @Observable public final class HubFilesModel {
    public let files: HubComputerFiles
    public var selection: Set<String> = []
    public var showsHidden = false
    public private(set) var history: [String] = []
    public private(set) var forwardHistory: [String] = []

    public init(files: HubComputerFiles) { self.files = files }

    public var visible: [LinkComputerFile] { files.files.filter { showsHidden || !$0.name.hasPrefix(".") } }

    public func files(named names: Set<String>) -> [LinkComputerFile] { visible.filter { names.contains($0.name) } }

    public func go(to folder: String) async {
        let left = files.isLoaded ? files.path : nil
        guard await files.open(folder) else { return }
        selection = []
        guard let left, left != files.path else { return }
        history.append(left)
        forwardHistory = []
    }

    public func goBack() async {
        let left = files.path
        guard let last = history.last, await files.open(last) else { return }
        history.removeLast()
        forwardHistory.append(left)
        selection = []
    }

    public func goForward() async {
        let left = files.path
        guard let next = forwardHistory.last, await files.open(next) else { return }
        forwardHistory.removeLast()
        history.append(left)
        selection = []
    }

    /// Uploads files in turn, stopping at the first that is refused.
    public func upload(_ urls: [URL]) async {
        for url in urls { guard !Task.isCancelled, await files.upload(url) else { return } }
    }
}

public extension LinkComputerFile {
    /// A file with contents of its own, rather than a folder or a link.
    var isPlainFile: Bool { kind == "file" }
}
