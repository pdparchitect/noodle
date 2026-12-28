// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import ComputerEngine
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum GuestFileIcon {
    static func image(_ file: GuestFile) -> NSImage {
        // Ask macOS for its native artwork using type metadata only. This does
        // not read guest bytes or start document thumbnail generators.
        if file.directory { return NSWorkspace.shared.icon(for: .folder) }
        if file.kind == "symlink" { return NSImage(systemSymbolName: "link", accessibilityDescription: "Symbolic link")! }
        let type = UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

private final class FileIconItem: NSCollectionViewItem {
    private let icon = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    override func loadView() {
        view = NSView(); view.wantsLayer = true; view.layer?.cornerRadius = 8
        icon.imageScaling = .scaleProportionallyUpOrDown
        caption.alignment = .center; caption.maximumNumberOfLines = 1; caption.usesSingleLineMode = true
        caption.lineBreakMode = .byTruncatingMiddle; caption.font = .systemFont(ofSize: 12)
        for child in [icon, caption] { child.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(child) }
        NSLayoutConstraint.activate([
            icon.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            icon.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 64), icon.heightAnchor.constraint(equalToConstant: 64),
            caption.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 6),
            caption.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            caption.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3)
        ])
    }
    func configure(_ file: GuestFile) {
        _ = view
        icon.image = GuestFileIcon.image(file); caption.stringValue = file.displayName; view.toolTip = file.name
        view.setAccessibilityElement(true); view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(file.name); view.setAccessibilityHelp(file.directory ? "Folder" : "File")
        updateSelection()
    }
    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }
    private func updateSelection() {
        let dropTarget = highlightState == .asDropTarget
        view.layer?.backgroundColor = isSelected || dropTarget ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor : NSColor.clear.cgColor
        view.layer?.borderWidth = dropTarget ? 2 : 0
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        caption.textColor = .labelColor
    }
}

enum FileGridNavigation {
    static func target(from selected: Set<Int>, keyCode: UInt16, columns: Int, count: Int) -> Int {
        let delta = keyCode == 123 ? -1 : keyCode == 124 ? 1 : keyCode == 125 ? columns : -columns
        // Like Finder, move on from the last chosen item and back from the first.
        return (delta > 0 ? selected.max() : selected.min()).map { min(count - 1, max(0, $0 + delta)) } ?? 0
    }
}

private final class FileIconCollection: NSCollectionView {
    var quickLook: (() -> Void)?
    var keyAction: ((NSEvent) -> Bool)?
    var selectIndex: ((Int) -> Void)?
    var names: [String] = []
    private var typed = ""
    private var typedAt = Date.distantPast
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    var doubleClick: ((IndexPath) -> Void)?
    var contextClick: ((IndexPath?) -> Void)?
    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        contextClick?(indexPathForItem(at: convert(event.locationInWindow, from: nil)))
        super.rightMouseDown(with: event)
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.control) { contextClick?(indexPathForItem(at: convert(event.locationInWindow, from: nil))) }
        super.mouseDown(with: event)
        if event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) { doubleClick?(path) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, keyAction?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if keyAction?(event) == true { return }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty, !names.isEmpty else { super.keyDown(with: event); return }
        var target: Int?
        if (123...126).contains(event.keyCode) {
            let layout = collectionViewLayout as? NSCollectionViewFlowLayout
            let width = layout?.itemSize.width ?? 112
            let gap = layout?.minimumInteritemSpacing ?? 12
            let inset = (layout?.sectionInset.left ?? 18) + (layout?.sectionInset.right ?? 18)
            let columns = max(1, Int((bounds.width - inset + gap) / (width + gap)))
            target = FileGridNavigation.target(from: Set(selectionIndexPaths.map(\.item)), keyCode: event.keyCode, columns: columns, count: names.count)
            typed = ""
        } else if let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            if Date().timeIntervalSince(typedAt) > 1 { typed = "" }
            typed += characters; typedAt = Date()
            target = names.firstIndex { $0.lowercased().hasPrefix(typed.lowercased()) }
        }
        if let target {
            let paths: Set<IndexPath> = [IndexPath(item: target, section: 0)]
            selectionIndexPaths = paths; selectIndex?(target)
            scrollToItems(at: paths, scrollPosition: .nearestVerticalEdge)
        } else { super.keyDown(with: event) }
    }

}

struct GuestFileGrid: NSViewRepresentable {
    @ObservedObject var model: ComputerFilesModel
    let quickLook: () -> Void
    let keyAction: (NSEvent) -> Bool
    let focusRequest: Int
    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    func makeNSView(context: Context) -> NSScrollView {
        let collection = FileIconCollection()
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 112, height: 112)
        layout.minimumInteritemSpacing = 12; layout.minimumLineSpacing = 12
        layout.sectionInset = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        collection.collectionViewLayout = layout
        collection.register(FileIconItem.self, forItemWithIdentifier: .init("file"))
        collection.isSelectable = true; collection.allowsMultipleSelection = true
        collection.backgroundColors = [.clear]
        collection.dataSource = context.coordinator; collection.delegate = context.coordinator
        collection.quickLook = quickLook
        collection.keyAction = keyAction
        collection.setAccessibilityLabel("Computer files")
        let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType(rawValue: $0) }
        collection.registerForDraggedTypes([.fileURL, .init("com.pdparchitect.noodle.guest-file")] + promiseTypes)
        collection.setDraggingSourceOperationMask(.copy, forLocal: false)
        collection.setDraggingSourceOperationMask(.move, forLocal: true)
        let coordinator = context.coordinator
        collection.selectIndex = { index in
            guard coordinator.items.indices.contains(index) else { return }
            coordinator.model.choose(coordinator.items[index])
        }
        collection.contextClick = { path in
            coordinator.model.prepareContextMenu(for: path.flatMap { coordinator.items.indices.contains($0.item) ? coordinator.items[$0.item] : nil })
        }
        collection.doubleClick = { [weak collection] path in
            guard coordinator.items.indices.contains(path.item) else { return }
            let file = coordinator.items[path.item]
            coordinator.model.choose(file)
            if file.directory { coordinator.model.open(file) } else { collection?.quickLook?() }
        }
        let scroll = NSScrollView(); scroll.documentView = collection; scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let collection = scroll.documentView as? FileIconCollection else { return }
        collection.quickLook = quickLook
        collection.keyAction = keyAction
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak collection] in if let collection { collection.window?.makeFirstResponder(collection) } }
        }
        let items = model.visible
        collection.names = items.map(\.name)
        if context.coordinator.items != items { context.coordinator.items = items; collection.reloadData() }
        let selection = Set(items.indices.filter { model.selection.contains(items[$0].name) }.map { IndexPath(item: $0, section: 0) })
        if collection.selectionIndexPaths != selection { collection.selectionIndexPaths = selection }
    }
    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let model: ComputerFilesModel
        var items: [GuestFile] = []
        var focusRequest = 0
        private var dragged: [GuestFile] = []
        private var draggedFolder: String?
        private var dropFolder: String?
        init(model: ComputerFilesModel) { self.model = model }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: .init("file"), for: indexPath) as! FileIconItem
            item.configure(items[indexPath.item]); return item
        }
        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { syncSelection(collectionView) }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { syncSelection(collectionView) }
        private func syncSelection(_ collectionView: NSCollectionView) {
            let names = Set(collectionView.selectionIndexPaths.compactMap { items.indices.contains($0.item) ? items[$0.item].name : nil })
            if model.selection != names { model.select(names) }
        }
        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
            guard !model.busy else { return nil }
            return FileExportPromise.provider(model: model, file: items[indexPath.item])
        }
        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
            dragged = indexPaths.sorted().compactMap { items.indices.contains($0.item) ? items[$0.item] : nil }; draggedFolder = model.folder
        }
        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
            dragged = []
        }
        func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: any NSDraggingInfo,
                            proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            dropFolder = nil
            guard !model.busy, !model.loading else { return [] }
            let local = (draggingInfo.draggingSource as? NSCollectionView) === collectionView
            if local { guard !dragged.isEmpty, draggedFolder == model.folder else { return [] } }
            else if !draggingInfo.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return [] }
            let operation: NSDragOperation = local ? .move : .copy
            guard draggingInfo.draggingSourceOperationMask.contains(operation) else { return [] }
            let hit = collectionView.indexPathForItem(at: collectionView.convert(draggingInfo.draggingLocation, from: nil))
            let hovered = hit.flatMap { items.indices.contains($0.item) ? items[$0.item] : nil }
            guard let folder = FileDropDestination.folder(model.folder, hovered: hovered, moving: local ? dragged : []) else { return [] }
            dropFolder = folder
            proposedIndexPath.pointee = (hit ?? IndexPath(item: items.count, section: 0)) as NSIndexPath
            dropOperation.pointee = hit == nil ? .before : .on
            return operation
        }
        func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            guard !model.busy, !model.loading, let folder = dropFolder else { return false }
            defer { dropFolder = nil }
            if (draggingInfo.draggingSource as? NSCollectionView) === collectionView {
                guard !dragged.isEmpty, draggedFolder == model.folder else { return false }
                model.move(dragged, intoFolder: folder); return true
            }
            guard let urls = draggingInfo.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
            model.importFiles(urls, into: folder); return true
        }
    }
}
