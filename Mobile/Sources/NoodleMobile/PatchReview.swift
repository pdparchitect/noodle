// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodlePatch
import SwiftUI
import UIKit

extension LinkAttachment {
    /// A `.patch` or `.diff` file. It opens in a review when it reads as a patch, and in Quick Look when it does not.
    var isPatchFile: Bool {
        voice == nil && url == nil && Patch.isPatchFile(name: filename, mediaType: mediaType)
    }
}

/// A patch to review, opened from its card.
struct PatchReviewRequest: Identifiable {
    let attachment: LinkAttachment
    let patch: Patch
    /// The patch on this phone, to share.
    let file: URL
    var id: UUID { attachment.id }
}

extension EnvironmentValues {
    /// Opens a patch's review, presented by the conversation rather than the card, which the
    /// conversation unloads as it scrolls. Without it a patch opens in Quick Look.
    @Entry var reviewPatch: (@MainActor (PatchReviewRequest) -> Void)?
}

// MARK: - Card

/// A patch in a conversation: its commits and who made them, the files that changed most, and its totals.
struct PatchCard: View {
    let patch: Patch
    let filename: String
    static let shown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch").font(.caption2.weight(.semibold))
                    Text(patch.headline(filename: filename)).font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if patch.commits.count > 1 {
                        Text("\(patch.commits.count) commits").font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(Color.accentColor, in: Capsule())
                    }
                }
                .foregroundStyle(.secondary).padding(.bottom, 2)
                ForEach(patch.largestFiles(Self.shown)) { file in
                    HStack(spacing: 6) {
                        Text(file.name).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        PatchCounts(added: file.added, removed: file.removed)
                    }
                }
                if patch.fileCount > Self.shown {
                    Text("+ \(patch.fileCount - Self.shown) more").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.branch").font(.title3).foregroundStyle(.secondary).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(filename).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(patch.totals).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .frame(width: 280)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens its review")
    }
}

/// "+148 −49", in green and red.
struct PatchCounts: View {
    let added: Int
    let removed: Int
    var dimmed = false

    var body: some View {
        HStack(spacing: 4) {
            Text("+\(added)").foregroundStyle(dimmed ? AnyShapeStyle(HierarchicalShapeStyle.secondary) : AnyShapeStyle(Color.green))
            if removed > 0 {
                Text("−\(removed)").foregroundStyle(dimmed ? AnyShapeStyle(HierarchicalShapeStyle.secondary) : AnyShapeStyle(Color.red))
            }
        }
        .font(.caption.monospaced()).monospacedDigit()
    }
}

// MARK: - Review

/// Where someone is in a review: what they ticked off, what they are looking for and the lines they picked.
@MainActor @Observable final class PatchReviewModel {
    /// Lines of one hunk, from where the picking started to where it ends, as on the Mac.
    struct Selection: Equatable {
        var path: String
        var hunk: Int
        var anchor: Int
        var head: Int
        var lines: ClosedRange<Int> { min(anchor, head)...max(anchor, head) }
    }

    struct Folder: Identifiable {
        var path: String
        /// The files shown, filtered.
        var files: [Patch.File]
        var viewed: Int
        var total: Int
        var id: String { path }
    }

    let patch: Patch
    private(set) var viewed: Set<String>
    var filter = ""
    var hidesViewed = false
    var showsWalkthrough = true
    /// The lines picked to comment on.
    var selection: Selection?
    /// The line a drag picks from, until the finger lifts.
    private(set) var dragStart: Selection?
    private let notes: () -> [LinkAnnotation]
    private let save: (Set<String>) -> Void

    init(patch: Patch, viewed: Set<String>, notes: @escaping () -> [LinkAnnotation] = { [] }, save: @escaping (Set<String>) -> Void) {
        self.patch = patch; self.viewed = viewed; self.notes = notes; self.save = save
    }

    /// Comments on this patch, sent or still waiting above the composer, by file, under the lines they quote.
    var comments: [String: [Patch.Comment]] {
        patch.placed(notes().map { ($0.quote, $0.comment) })
    }

    func isViewed(_ file: Patch.File) -> Bool { viewed.contains(file.path) }

    func setViewed(_ path: String, _ isViewed: Bool) {
        if isViewed { viewed.insert(path) } else { viewed.remove(path) }
        save(viewed)
    }

    var viewedCount: Int { patch.files.count { viewed.contains($0.path) } }

    /// A tap on a line picks it, or lets go of it when it is all that is picked.
    func select(path: String, hunk: Int, line: Int) {
        let picked = Selection(path: path, hunk: hunk, anchor: line, head: line)
        selection = selection == picked ? nil : picked
    }

    /// A drag from `start` picks every line to `line`, in the hunk it started in.
    func drag(path: String, hunk: Int, from start: Int, to line: Int) {
        let dragged = Selection(path: path, hunk: hunk, anchor: start, head: line)
        if selection != dragged { selection = dragged }
    }

    /// Picks the line a drag starts on, and with `drag(to:in:)` every line to the finger.
    func beginDrag(path: String, hunk: Int, line: Int) {
        drag(path: path, hunk: hunk, from: line, to: line)
        dragStart = selection
    }

    /// Picks to the line nearest height `y`, given where the lines of each hunk are.
    func drag(to y: CGFloat, in frames: [Int: [Int: CGRect]]) {
        guard let dragStart, let line = Self.line(at: y, in: frames[dragStart.hunk] ?? [:]) else { return }
        drag(path: dragStart.path, hunk: dragStart.hunk, from: dragStart.anchor, to: line)
    }

    func endDrag() { dragStart = nil }

    /// Whether the hunk being dragged in has more lines below or above those reached, for the list to scroll to.
    func canDragOn(down: Bool) -> Bool {
        guard dragStart != nil, let selection, let file = patch.files.first(where: { $0.path == selection.path }),
              file.hunks.indices.contains(selection.hunk) else { return false }
        return down ? selection.head < file.hunks[selection.hunk].lines.count - 1 : selection.head > 0
    }

    /// How many lines of a file are picked.
    func selectedCount(in path: String) -> Int {
        selection.map { $0.path == path ? $0.lines.count : 0 } ?? 0
    }

    func isSelected(path: String, hunk: Int, line: Int) -> Bool {
        guard let selection, selection.path == path, selection.hunk == hunk else { return false }
        return selection.lines.contains(line)
    }

    /// The line of a hunk at height `y`, given where its lines are. Past its first or last line, a
    /// drag stays on the line nearest the finger.
    static func line(at y: CGFloat, in frames: [Int: CGRect]) -> Int? {
        func distance(_ frame: CGRect) -> CGFloat { frame.minY > y ? frame.minY - y : max(0, y - frame.maxY) }
        return frames.min { (distance($0.value), $0.key) < (distance($1.value), $1.key) }?.key
    }

    /// The line at a point of the list, of whichever hunk; nil off the lines, as on a hunk's header or a comment.
    static func line(at point: CGPoint, in frames: [Int: [Int: CGRect]]) -> (hunk: Int, line: Int)? {
        for (hunk, lines) in frames {
            if let line = lines.first(where: { $0.value.contains(point) })?.key { return (hunk, line) }
        }
        return nil
    }

    /// How close to an edge the finger scrolls the list, and how fast at most, in points a second.
    static let edge: CGFloat = 72
    static let topSpeed: CGFloat = 900

    /// How fast the list scrolls while lines are dragged across it: down with the finger near `bottom`, up near `top`,
    /// faster the nearer. A drag that starts there scrolls only once it moves on towards the edge.
    static func scrollSpeed(at y: CGFloat, from start: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat {
        let zone = min(edge, (bottom - top) / 4)
        guard zone > 0, abs(y - start) > 8 else { return 0 }
        if y > start, y > bottom - zone { return topSpeed * min(1, (y - bottom + zone) / zone) }
        if y < start, y < top + zone { return -topSpeed * min(1, (top + zone - y) / zone) }
        return 0
    }

    /// The picked line its menu goes by, given where the hunk's lines are and the part of the list in view: the first
    /// while it is in view, as the edit menu goes over selected text, or else the one the drag reached. It goes over the
    /// line, or under it when there is no room for `height` above.
    static func menuPlace(for selection: Selection, in frames: [Int: CGRect], visible: CGRect, height: CGFloat) -> (line: Int, above: Bool) {
        let first = selection.lines.lowerBound
        let shows = frames[first].map { $0.maxY > visible.minY && $0.minY < visible.maxY } ?? false
        let line = shows ? first : selection.head
        return (line, frames[line].map { $0.minY - height >= visible.minY } ?? true)
    }

    private var selectedLines: (file: Patch.File, lines: [Patch.Line])? {
        guard let selection, let file = patch.files.first(where: { $0.path == selection.path }),
              file.hunks.indices.contains(selection.hunk) else { return nil }
        let lines = file.hunks[selection.hunk].lines
        guard lines.indices.contains(selection.lines.lowerBound), lines.indices.contains(selection.lines.upperBound) else { return nil }
        return (file, Array(lines[selection.lines]))
    }

    /// What a comment on the picked lines quotes, as the Mac's does: where they are, then each line with its marker.
    var selectedQuote: String? {
        selectedLines.map { Patch.quote($0.lines, in: $0.file.path) }
    }

    /// The picked lines as they read, to copy or to show over a comment.
    var selectedText: String? {
        selectedLines.map { $0.lines.map(\.text).joined(separator: "\n") }
    }

    /// "Recording.swift · lines 12–15".
    var selectedCaption: String? {
        selectedLines.map { AnnotationNotes.linesCaption($0.file.name, new: $0.lines.compactMap(\.newNumber), old: $0.lines.compactMap(\.oldNumber)) }
    }

    /// Files by folder, in order, as the filter and Hide Viewed leave them.
    var folders: [Folder] {
        let shown = patch.files.filter { file in
            (filter.isEmpty || file.path.localizedCaseInsensitiveContains(filter)) && !(hidesViewed && viewed.contains(file.path))
        }
        let every = Dictionary(grouping: patch.files, by: \.folder)
        return Dictionary(grouping: shown, by: \.folder)
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { folder, files in
                let all = every[folder] ?? []
                return Folder(path: folder, files: files, viewed: all.count { viewed.contains($0.path) }, total: all.count)
            }
    }
}

/// A patch: what it changes, the walkthrough of its commits, and every file to tick off and open.
/// While the Hub keeps what comments refer to, the whole patch takes a comment here, and lines picked in a file take
/// one there, as on the Mac.
struct PatchReviewScreen: View {
    let request: PatchReviewRequest
    let annotating: Annotating?
    @State private var model: PatchReviewModel
    @State private var commenting: AnnotationRequest?
    @Environment(\.dismiss) private var dismiss

    init(request: PatchReviewRequest, viewed: Set<String>, annotating: Annotating? = nil,
         notes: @escaping () -> [LinkAnnotation] = { [] }, save: @escaping (Set<String>) -> Void) {
        self.request = request
        self.annotating = annotating
        _model = State(initialValue: PatchReviewModel(patch: request.patch, viewed: viewed, notes: notes, save: save))
    }

    var body: some View {
        let comments = model.comments
        NavigationStack {
            List {
                Section {
                    Text(model.patch.summary).font(.subheadline).foregroundStyle(.secondary)
                    progress
                }
                if !model.patch.commits.isEmpty { walkthrough }
                let folders = model.folders
                ForEach(folders) { folder in
                    Section {
                        ForEach(folder.files) { file in
                            NavigationLink(value: file.path) {
                                PatchFileRow(file: file, model: model, comments: comments[file.path]?.count ?? 0)
                            }
                                .swipeActions(edge: .leading) { viewedAction(file) }
                                .swipeActions(edge: .trailing) { viewedAction(file) }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                            Text(folder.path.isEmpty ? "Top Level" : folder.path).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Text("\(folder.viewed)/\(folder.total)").monospacedDigit()
                        }
                        .textCase(nil)
                    }
                }
                if folders.isEmpty {
                    Text(model.filter.isEmpty ? "Every file is viewed." : "No file matches “\(model.filter)”.")
                        .foregroundStyle(.secondary)
                }
            }
            .searchField(text: $model.filter, prompt: "Filter Files")
            .navigationTitle(model.patch.title(filename: request.attachment.filename))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { path in
                if let file = model.patch.files.first(where: { $0.path == path }) {
                    PatchFileScreen(file: file, model: model, source: request.attachment)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItemGroup(placement: .primaryAction) {
                    if annotating != nil {
                        Button("Comment…", systemImage: "text.bubble") { commenting = .attachment(request.attachment) }
                    }
                    Button {
                        withAnimation { model.hidesViewed.toggle() }
                    } label: {
                        Label(model.hidesViewed ? "Show Viewed" : "Hide Viewed",
                              systemImage: model.hidesViewed ? "eye.slash" : "eye")
                    }
                    ShareLink(item: request.file)
                }
            }
            .environment(\.annotating, annotating)
            .sheet(item: $commenting) { request in
                AnnotationCommentSheet(request: request) { comment in try annotating?.save(request, comment) }
            }
        }
    }

    private var progress: some View {
        let total = model.patch.files.count, viewed = model.viewedCount
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(viewed) of \(total) viewed").font(.subheadline.weight(.semibold)).monospacedDigit()
            ProgressView(value: Double(viewed), total: Double(max(total, 1)))
        }
        .padding(.vertical, 2)
    }

    private var walkthrough: some View {
        let commits = model.patch.commits
        return Section {
            if model.showsWalkthrough {
                ForEach(Array(commits.enumerated()), id: \.offset) { index, commit in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(commit.subject).font(.subheadline.weight(.medium))
                            if let sha = commit.shortSHA {
                                Text(sha).font(.caption.monospaced()).foregroundStyle(.tertiary)
                            }
                            if let note = commit.flowingNote {
                                Text(note).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Button {
                withAnimation { model.showsWalkthrough.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Walkthrough · \(commits.count) \(commits.count == 1 ? "step" : "steps")")
                    Spacer()
                    Image(systemName: "chevron.right").rotationEffect(.degrees(model.showsWalkthrough ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .textCase(nil)
            .accessibilityValue(model.showsWalkthrough ? "Shown" : "Hidden")
        }
    }

    private func viewedAction(_ file: Patch.File) -> some View {
        let viewed = model.isViewed(file)
        return Button(viewed ? "Not Viewed" : "Viewed", systemImage: viewed ? "circle" : "checkmark.circle") {
            withAnimation { model.setViewed(file.path, !viewed) }
        }
        .tint(viewed ? .gray : .green)
    }
}

/// A file in the review, with its Viewed tick and how many comments its lines have.
private struct PatchFileRow: View {
    let file: Patch.File
    let model: PatchReviewModel
    let comments: Int

    var body: some View {
        let viewed = model.isViewed(file)
        HStack(spacing: 10) {
            Button {
                withAnimation { model.setViewed(file.path, !viewed) }
            } label: {
                Image(systemName: viewed ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(viewed ? AnyShapeStyle(Color.green) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Viewed")
            .accessibilityValue(viewed ? "Yes" : "No")
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).font(.subheadline.monospaced().weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(viewed ? .secondary : .primary)
                PatchFileBadges(file: file)
            }
            Spacer(minLength: 6)
            if comments > 0 {
                Label("\(comments)", systemImage: "text.bubble.fill").font(.caption).foregroundStyle(.orange)
                    .labelStyle(.titleAndIcon)
                    .accessibilityLabel(comments == 1 ? "1 comment" : "\(comments) comments")
            }
            PatchCounts(added: file.added, removed: file.removed, dimmed: viewed)
        }
        .opacity(viewed ? 0.7 : 1)
    }
}

/// Added, deleted, renamed, binary or a mode change: what the lines alone do not say.
private struct PatchFileBadges: View {
    let file: Patch.File

    var body: some View {
        let badges = [file.status == .modified ? nil : file.status.rawValue, file.isBinary ? "binary" : nil, file.modeChange]
            .compactMap { $0 }
        if !badges.isEmpty {
            HStack(spacing: 4) {
                ForEach(badges, id: \.self) { badge in
                    Text(badge).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(.quaternary, in: Capsule())
                }
            }
        }
    }
}

/// One file's changes: its hunks with line numbers before and after, lines wrapped to the screen, and the comments made
/// on them. While comments can be written, a tap on a line picks it to comment on or copy, and dragging down the
/// numbers, or from anywhere after a short hold, picks more.
struct PatchFileScreen: View {
    let file: Patch.File
    let model: PatchReviewModel
    /// The patch's file in the conversation, which comments refer to.
    var source: LinkAttachment?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.annotating) private var annotating
    @State private var commenting: AnnotationRequest?
    @State private var layout = PatchLineLayout()
    /// Holds that took effect, for a light tap each.
    @State private var holds = 0
    /// The still being marked, while Mark Up is on, and the box dragged on it.
    @State private var still: UIImage?
    @State private var marked: CGRect?
    private static let lines = "lines"
    /// The room the picked lines' menu takes over them.
    private static let menuHeight: CGFloat = 50

    private enum Row: Identifiable {
        case hunk(Int)
        case line(hunk: Int, line: Int)
        case comment(String, id: String)

        var id: String {
            switch self {
            case .hunk(let hunk): "hunk:\(hunk)"
            case .line(let hunk, let line): "line:\(hunk):\(line)"
            case .comment(_, let id): id
            }
        }
    }

    var body: some View {
        let viewed = model.isViewed(file)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header.padding(.horizontal, 16).padding(.vertical, 12)
                if let note {
                    Text(note).font(.subheadline).foregroundStyle(.secondary).padding(16)
                }
                let width = numberWidth
                ForEach(rows(comments: model.comments[file.path] ?? [])) { row in
                    switch row {
                    case .hunk(let index): hunkHeader(file.hunks[index])
                    case .line(let hunk, let line): lineRow(hunk: hunk, line: line, numberWidth: width)
                    case .comment(let text, _): commentRow(text)
                    }
                }
                if !viewed {
                    Button {
                        model.setViewed(file.path, true)
                        dismiss()
                    } label: {
                        Label("Mark as Viewed", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).controlSize(.large).padding(16)
                }
            }
            .coordinateSpace(.named(Self.lines))
            .background {
                if annotating != nil {
                    PatchLineGestures(path: file.path, model: model, layout: layout, numbers: numberWidth * 2 + 16) { holds += 1 }
                }
            }
        }
        .overlay {
            if let still {
                RegionMarkingCanvas(snapshot: still, selection: $marked) { region in
                    guard let source, let image = still.cgImage else { return }
                    commenting = AnnotationRequest(sourceAttachmentID: source.id, sourceFilename: source.filename,
                                                   region: region, markedPNG: AnnotationNotes.markedPNG(image, region: region))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if annotating != nil, !file.hunks.isEmpty {
                PatchPickingFooter(path: file.path, model: model).opacity(still == nil ? 1 : 0)
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: holds)
        // Dragging down picks lines or marks a region rather than closing the review.
        .interactiveDismissDisabled(model.dragStart != nil || still != nil)
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $commenting, onDismiss: { marked = nil }) { request in
            AnnotationCommentSheet(request: request) { comment in
                try annotating?.save(request, comment)
                model.selection = nil
                still = nil
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if annotating != nil, let source, !file.hunks.isEmpty {
                    MarkUpMenu(isOn: still != nil) {
                        still = nil
                        commenting = .attachment(source)
                    } toggle: {
                        markUp()
                    }
                }
                Button {
                    model.setViewed(file.path, !viewed)
                } label: {
                    Label("Viewed", systemImage: viewed ? "checkmark.circle.fill" : "circle")
                }
                .tint(viewed ? Color.green : nil)
                .accessibilityValue(viewed ? "Yes" : "No")
            }
        }
    }

    /// Freezes the lines in view to mark a region of, without the menu of those picked, or lets go of the still.
    private func markUp() {
        marked = nil
        guard still == nil else { still = nil; return }
        let picked = model.selection != nil
        model.selection = nil
        Task {
            if picked { try? await Task.sleep(for: .milliseconds(80)) }
            still = layout.content.snapshot(of: layout.shown)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(file.path).font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            if file.status == .renamed || file.status == .copied, let old = file.oldPath {
                Text("From \(old)").font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
            HStack(spacing: 8) {
                PatchCounts(added: file.added, removed: file.removed)
                PatchFileBadges(file: file)
            }
        }
    }

    private var note: String? {
        if file.isTooLarge { return "Too large to show here: +\(file.added) −\(file.removed)" }
        guard file.hunks.isEmpty else { return nil }
        return file.isBinary ? "Binary file" : file.modeChange.map { "Mode changed: \($0)" } ?? "No lines changed"
    }

    private func rows(comments: [Patch.Comment]) -> [Row] {
        var rows: [Row] = []
        for (index, hunk) in file.hunks.enumerated() {
            rows.append(.hunk(index))
            for line in hunk.lines.indices {
                rows.append(.line(hunk: index, line: line))
                for (number, comment) in comments.enumerated() where comment.hunk == index && comment.line == line {
                    rows.append(.comment(comment.text, id: "comment:\(index):\(line):\(number)"))
                }
            }
        }
        return rows
    }

    /// Room for the longest line number of the file.
    private var numberWidth: CGFloat {
        let largest = file.hunks.map { max($0.oldStart + $0.oldCount, $0.newStart + $0.newCount) }.max() ?? 0
        return CGFloat(String(largest).count) * 6.5 + 6
    }

    /// A line, which while comments can be written a tap picks, with Comment… and Copy by the lines picked.
    @ViewBuilder private func lineRow(hunk: Int, line: Int, numberWidth: CGFloat) -> some View {
        let row = PatchLineRow(line: file.hunks[hunk].lines[line], numberWidth: numberWidth,
                               selected: model.isSelected(path: file.path, hunk: hunk, line: line))
        if annotating == nil {
            row
        } else {
            let menu = menuPlace(hunk: hunk, line: line)
            row
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.lines)) } action: { layout.frames[hunk, default: [:]][line] = $0 }
                .onDisappear { layout.frames[hunk]?[line] = nil }
                .contentShape(Rectangle())
                .onTapGesture {
                    // Lifting the finger that dragged is not a tap.
                    guard !layout.isDragging else { return }
                    layout.placed = nil
                    model.select(path: file.path, hunk: hunk, line: line)
                }
                .accessibilityAction { model.select(path: file.path, hunk: hunk, line: line) }
                .accessibilityAction(named: "Comment") {
                    if !model.isSelected(path: file.path, hunk: hunk, line: line) { model.select(path: file.path, hunk: hunk, line: line) }
                    comment()
                }
                .overlay(alignment: menu == .below ? .bottomLeading : .topLeading) {
                    if let menu {
                        selectionMenu.offset(x: numberWidth * 2 + 24, y: menu == .below ? Self.menuHeight : -Self.menuHeight)
                    }
                }
                .zIndex(menu == nil ? 0 : 1)
        }
    }

    private enum MenuSide { case above, below }

    /// Which side of a line the picked lines' menu goes; nil for the other lines, and until a drag ends.
    private func menuPlace(hunk: Int, line: Int) -> MenuSide? {
        guard model.dragStart == nil, let selection = model.selection, selection.path == file.path, selection.hunk == hunk,
              selection.lines.contains(line) else { return nil }
        if layout.placed?.selection != selection {
            let place = PatchReviewModel.menuPlace(for: selection, in: layout.frames[hunk] ?? [:], visible: layout.visible, height: Self.menuHeight)
            layout.placed = (selection, place.line, place.above)
        }
        guard let placed = layout.placed, placed.line == line else { return nil }
        return placed.above ? .above : .below
    }

    /// As the edit menu over selected text.
    private var selectionMenu: some View {
        HStack(spacing: 0) {
            menuButton("Comment…", action: comment)
            Divider().frame(height: 20)
            menuButton("Copy") {
                UIPasteboard.general.string = model.selectedText
                model.selection = nil
            }
        }
        .font(.body)
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: Capsule())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.lines)) } action: { layout.menu = $0 }
    }

    /// Tappable to its edges, so a near miss does not pick the line under it.
    private func menuButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).padding(.horizontal, 16).padding(.vertical, 10).contentShape(Rectangle())
        }
    }

    private func comment() {
        guard let source, let quote = model.selectedQuote else { return }
        commenting = AnnotationRequest(sourceAttachmentID: source.id, sourceFilename: source.filename, quote: quote,
                                       shownQuote: model.selectedText.map { AttributedString($0) }, caption: model.selectedCaption, monospaced: true)
    }

    /// A comment under the lines it quotes, as on the Mac.
    private func commentRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "text.bubble.fill").foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .padding(.vertical, 8).padding(.leading, 16).padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Comment: \(text)")
    }

    private func hunkHeader(_ hunk: Patch.Hunk) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(hunk.header).font(.caption.monospaced()).foregroundStyle(Color.blue).lineLimit(1).truncationMode(.tail)
            // In a series, which commit made the change.
            if model.patch.commits.count > 1, let index = hunk.commit, model.patch.commits.indices.contains(index) {
                let commit = model.patch.commits[index]
                Text([commit.shortSHA, commit.subject].compactMap { $0 }.joined(separator: " "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.1))
    }
}

/// How to comment, in view as on the Mac, and how many lines are picked once some are.
private struct PatchPickingFooter: View {
    let path: String
    let model: PatchReviewModel

    var body: some View {
        let count = model.selectedCount(in: path)
        Text(count == 0 ? "Tap a line to comment. Hold and drag for more." : "\(count) \(count == 1 ? "line" : "lines") selected")
            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }
}

/// Where a file's lines are, for dragging across them and for placing the menu of those picked. Not observed: it
/// changes whenever lines are laid out, and nothing is drawn from it.
@MainActor private final class PatchLineLayout {
    /// The lines in the lazy stack, by hunk, and the menu as last shown, in the stack's space.
    var frames: [Int: [Int: CGRect]] = [:]
    var menu: CGRect?
    /// Where the menu went for the lines picked, so it stays there as the list scrolls.
    var placed: (selection: PatchReviewModel.Selection, line: Int, above: Bool)?
    /// The scroll view, which Mark Up freezes, and the stack in it.
    let content = PreviewContent()
    weak var stack: UIView?
    /// When a drag last ended; nil while one goes on, and before the first.
    var dragEnded: ContinuousClock.Instant?
    var dragging = false

    var scrollView: UIScrollView? { content.view as? UIScrollView }

    /// Whether lines are being dragged across, or were until just now.
    var isDragging: Bool {
        dragging || dragEnded.map { $0.duration(to: .now) < .milliseconds(300) } ?? false
    }

    /// The part of the scroll view between the bars, in its bounds.
    var shown: CGRect? { scrollView.map { $0.bounds.inset(by: $0.adjustedContentInset) } }

    /// The same, in the stack's space.
    var visible: CGRect {
        guard let scrollView, let stack, let shown else { return .infinite }
        return stack.convert(shown, from: scrollView)
    }
}

/// Picks lines by dragging: down their numbers at once, or anywhere on them after a short hold, so a swipe over the code
/// still scrolls. UIKit's gestures rather than SwiftUI's, on the scroll view rather than each line: a line scrolled away
/// leaves the lazy stack, and a gesture of its own would end with it.
private struct PatchLineGestures: UIViewRepresentable {
    let path: String
    let model: PatchReviewModel
    let layout: PatchLineLayout
    /// How wide the numbers are, from the leading edge.
    let numbers: CGFloat
    /// A hold took effect.
    let held: () -> Void

    /// As large as the stack behind which it lies, so points in it are points in the stack.
    final class Stack: UIView {
        var moved: ((UIScrollView?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var ancestor = window == nil ? nil : superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            moved?(ancestor as? UIScrollView)
        }
    }

    func makeUIView(context: Context) -> Stack {
        let stack = Stack(), coordinator = context.coordinator
        stack.isUserInteractionEnabled = false
        layout.stack = stack
        stack.moved = { [weak coordinator] in coordinator?.attach(to: $0) }
        return stack
    }

    func updateUIView(_ stack: Stack, context: Context) { context.coordinator.gestures = self }

    static func dismantleUIView(_ stack: Stack, coordinator: Coordinator) { coordinator.attach(to: nil) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var gestures: PatchLineGestures
        private let hold = UILongPressGestureRecognizer()
        private let drag = UIPanGestureRecognizer()
        /// The gesture picking lines while it goes on, and how far down the scroll view its finger was at first.
        private var picking: UIGestureRecognizer?
        private var start: CGFloat = 0
        private var scrolling: CADisplayLink?

        private var layout: PatchLineLayout { gestures.layout }

        init(_ gestures: PatchLineGestures) {
            self.gestures = gestures
            super.init()
            hold.minimumPressDuration = 0.3
            drag.maximumNumberOfTouches = 1
            for recognizer in [hold, drag] as [UIGestureRecognizer] {
                recognizer.addTarget(self, action: #selector(follow(_:)))
                recognizer.delegate = self
            }
        }

        func attach(to scrollView: UIScrollView?) {
            end()
            for recognizer in [hold, drag] as [UIGestureRecognizer] {
                recognizer.view?.removeGestureRecognizer(recognizer)
                scrollView?.addGestureRecognizer(recognizer)
            }
            layout.content.view = scrollView
        }

        /// The line a gesture's finger went down on; nil off the lines, and on the menu over them.
        private func line(under recognizer: UIGestureRecognizer) -> (hunk: Int, line: Int)? {
            guard let stack = layout.stack else { return nil }
            var point = recognizer.location(in: stack)
            // A drag is one only once its finger has moved.
            if recognizer === drag { point.y -= drag.translation(in: stack).y }
            let picked = gestures.model.selectedCount(in: gestures.path) > 0
            guard !(picked && layout.menu?.contains(point) == true) else { return nil }
            return PatchReviewModel.line(at: point, in: layout.frames)
        }

        @objc private func follow(_ recognizer: UIGestureRecognizer) {
            switch recognizer.state {
            case .began:
                guard picking == nil, let scrollView = layout.scrollView, let place = line(under: recognizer) else { return }
                picking = recognizer
                start = recognizer.location(in: scrollView).y - scrollView.bounds.minY
                layout.dragging = true
                layout.placed = nil
                gestures.model.beginDrag(path: gestures.path, hunk: place.hunk, line: place.line)
                if recognizer === hold { gestures.held() }
                // The list stays under the finger, but for its edges.
                scrollView.panGestureRecognizer.isEnabled = false
                let link = CADisplayLink(target: self, selector: #selector(scroll(_:)))
                link.add(to: .main, forMode: .common)
                scrolling = link
                reach()
            case .changed:
                if picking === recognizer { reach() }
            case .ended, .cancelled, .failed:
                if picking === recognizer { end() }
            default:
                break
            }
        }

        /// Picks to the line under the finger.
        private func reach() {
            guard let picking, let stack = layout.stack else { return }
            gestures.model.drag(to: picking.location(in: stack).y, in: layout.frames)
        }

        /// Scrolls while the finger stays near the top or bottom, for as long as the hunk goes on.
        @objc private func scroll(_ link: CADisplayLink) {
            guard let picking, let scrollView = layout.scrollView else { return }
            let inset = scrollView.adjustedContentInset, bounds = scrollView.bounds
            let speed = PatchReviewModel.scrollSpeed(at: picking.location(in: scrollView).y - bounds.minY, from: start,
                                                     top: inset.top, bottom: bounds.height - inset.bottom)
            guard speed != 0, gestures.model.canDragOn(down: speed > 0) else { return }
            let lowest = -inset.top, highest = max(lowest, scrollView.contentSize.height + inset.bottom - bounds.height)
            let y = min(max(bounds.minY + speed * CGFloat(link.targetTimestamp - link.timestamp), lowest), highest)
            guard y != bounds.minY else { return }
            scrollView.contentOffset.y = y
            reach()
        }

        private func end() {
            guard picking != nil else { return }
            picking = nil
            scrolling?.invalidate()
            scrolling = nil
            layout.scrollView?.panGestureRecognizer.isEnabled = true
            layout.dragging = false
            layout.dragEnded = .now
            gestures.model.endDrag()
        }

        // MARK: UIGestureRecognizerDelegate

        /// Only touches on the numbers drag at once; elsewhere the finger holds first.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            gestureRecognizer !== drag || touch.location(in: layout.stack).x < gestures.numbers
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === drag {
                // Across is a swipe back.
                let velocity = drag.velocity(in: layout.stack)
                guard abs(velocity.y) >= abs(velocity.x) else { return false }
            }
            return line(under: gestureRecognizer) != nil
        }

        /// Scrolling, and pulling the sheet down, wait to see whether a finger on the numbers drags.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === drag && otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}

/// One line of a hunk: its numbers before and after, and the code, wrapped.
private struct PatchLineRow: View {
    let line: Patch.Line
    let numberWidth: CGFloat
    var selected = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(line.oldNumber.map(String.init) ?? "").frame(width: numberWidth, alignment: .trailing)
            Text(line.newNumber.map(String.init) ?? "").frame(width: numberWidth, alignment: .trailing)
            Text(marker).foregroundStyle(line.kind == .added ? Color.green : Color.red).frame(width: 16)
            Text("\(code)\(Text(line.noNewlineAtEnd ? "  ⊘ no newline at end of file" : "").foregroundStyle(Color.secondary))")
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.tertiary)
        .padding(.vertical, 1.5).padding(.trailing, 8)
        .background(selected ? Color.accentColor.opacity(0.25) : background)
        .overlay(alignment: .leading) { if selected { Rectangle().fill(Color.accentColor).frame(width: 3) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var code: Text {
        Text(line.text.replacingOccurrences(of: "\t", with: "    "))
            .foregroundStyle(line.kind == .removed ? Color.red.opacity(0.9) : Color.primary)
    }

    private var marker: String {
        switch line.kind {
        case .added: "+"
        case .removed: "−"
        case .context: ""
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: Color.green.opacity(0.14)
        case .removed: Color.red.opacity(0.14)
        case .context: .clear
        }
    }
}
