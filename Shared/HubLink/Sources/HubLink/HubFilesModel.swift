// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation

/// What a computer's panel shows, one at a time, in the order Noodle Computer's own window has them. The first opens.
public enum HubComputerPart: CaseIterable, Sendable {
    case live, terminal, files

    public var title: String {
        switch self {
        case .live: "Desktop"
        case .files: "Files"
        case .terminal: "Terminal"
        }
    }

    /// What can be shown of a computer: its desktop live, from a `card` a bot shared or from the person's own list when the
    /// Hub opens it without a card; a terminal and its files only when it is the person's (`kept`), since a shared bot's card
    /// may show someone else's. That one is always live, as nothing here says whether it has a screen.
    public static func offered(card: Bool, kept: LinkComputer?, status: LinkStatus?) -> [Self] {
        var parts: [Self] = []
        if kept?.hasDesktop != false, card || (kept != nil && status?.opensComputerSurfaces == true) { parts.append(.live) }
        guard kept != nil else { return parts }
        if status?.opensComputerTerminals == true { parts.append(.terminal) }
        if status?.browsesComputerFiles == true { parts.append(.files) }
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
