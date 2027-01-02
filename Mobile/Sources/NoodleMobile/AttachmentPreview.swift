// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodleDocument
import NoodlePatch
import NoodleWallpaperCore
import PDFKit
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension EnvironmentValues {
    /// Opens a message's files in the preview that comments on them, presented by the conversation
    /// rather than the file tapped. Nil while the Hub would drop comments, when files open in Quick Look.
    @Entry var previewAttachments: (@MainActor (AttachmentPreviewRequest) -> Void)?
    /// A remote file opens even when the Hub does not support comments.
    @Entry var downloadAttachment: (@MainActor (AttachmentDownload) -> Void)?
}

/// The files of a message to preview, from the one tapped.
struct AttachmentPreviewRequest: Identifiable {
    struct Item {
        let attachment: LinkAttachment
        let url: URL
    }

    let id = UUID()
    let items: [Item]
    let start: Int
    /// Who sent the files and when, under their name.
    var subtitle: String?

    /// Keep the message order and the tapped file, including when it was shown outside its message.
    static func gallery(opening attachment: LinkAttachment, at url: URL, among group: [LinkAttachment],
                        subtitle: String?, comments: Bool, cached: (LinkAttachment) -> URL?) -> Self {
        let selected = Item(attachment: attachment, url: url)
        if comments && (attachment.annotation != nil || document(attachment) != nil) {
            return Self(items: [selected], start: 0, subtitle: subtitle)
        }
        let items = LinkAttachment.previewGallery(opening: attachment, among: group).compactMap { other -> Item? in
            if other.id == attachment.id { return selected }
            if comments && other.annotation != nil { return nil }
            return cached(other).map { Item(attachment: other, url: $0) }
        }
        guard let index = items.firstIndex(where: { $0.attachment.id == attachment.id }) else {
            return Self(items: [selected], start: 0, subtitle: subtitle)
        }
        return Self(items: items, start: index, subtitle: subtitle)
    }

    /// The note tapped, which opens as what it says rather than as its file. An old one kept as a PDF opens as one.
    var note: LinkAnnotation? {
        guard items.count == 1, let item = items.first, MarkUpStill.kind(of: item.attachment, at: item.url) != .pdf else { return nil }
        return item.attachment.annotation
    }

    enum Document { case markdown, shader }

    /// A Markdown or shader file, which shows rendered or as its source.
    static func document(_ attachment: LinkAttachment) -> Document? {
        guard attachment.annotation == nil else { return nil }
        if MarkdownDocument.isMarkdown(name: attachment.filename, mediaType: attachment.mediaType) { return .markdown }
        if ShaderSourceFile.isShader(URL(fileURLWithPath: attachment.filename)) { return .shader }
        return nil
    }

    /// A text file small enough to read whole shows as its own text, to select and comment on.
    static func isText(_ item: Item) -> Bool {
        guard item.attachment.annotation == nil else { return false }
        let type = UTType(mimeType: item.attachment.mediaType) ?? UTType(filenameExtension: item.url.pathExtension)
        let size = (try? item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        return type?.conforms(to: .text) == true && size <= 512 * 1024
    }
}

/// The card and its preview can share a transfer (a patch needs the file to draw its card).
/// Done cancels the task doing the actual reads. A late result cannot replace a newer attempt.
@MainActor @Observable final class AttachmentTransfer {
    enum Phase: Equatable { case idle, loading(Int), ready(URL), failed, cancelled }
    private(set) var phase = Phase.idle
    @ObservationIgnored private var task: Task<Void, Never>?

    var file: URL? {
        if case .ready(let url) = phase { return url }
        return nil
    }

    @discardableResult
    func start(_ read: @escaping @MainActor (@MainActor (Int) -> Void) async throws -> URL) -> Task<Void, Never> {
        if let task { return task }
        phase = .loading(0)
        let attempt = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                try Task.checkCancellation()
                let url = try await read { bytes in
                    if !Task.isCancelled { self.phase = .loading(bytes) }
                }
                try Task.checkCancellation()
                phase = .ready(url)
            } catch {
                if !Task.isCancelled { phase = .failed }
            }
        }
        task = attempt
        return attempt
    }

    func cancel() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        phase = .cancelled
    }
}

struct AttachmentDownload: Identifiable {
    let id = UUID()
    let attachment: LinkAttachment
    let group: [LinkAttachment]
    let thumbnail: UIImage?
    let subtitle: String?
    let transfer: AttachmentTransfer
}

/// Keep the same sheet from the tap through a retry or the completed preview.
struct AttachmentDownloadScreen: View {
    let request: AttachmentDownload
    let chats: HubChats
    let thread: HubThread
    let annotating: Annotating?
    @Environment(\.dismiss) private var dismiss
    @State private var preview: AttachmentPreviewRequest?
    @State private var patch: PatchReviewRequest?
    @State private var others: [Task<Void, Never>] = []

    private var attachment: LinkAttachment { request.attachment }

    var body: some View {
        Group {
            if let patch {
                PatchReviewScreen(request: patch, viewed: chats.viewedPatchFiles(attachment, in: thread), annotating: annotating,
                                  notes: { chats.annotations(on: attachment, in: thread) }) {
                    chats.saveViewedPatchFiles($0, for: attachment, in: thread)
                }
            } else if let preview {
                if let annotating {
                    if let note = preview.note {
                        AnnotationSheet(note: note, file: preview.items[0].url, subtitle: preview.subtitle)
                    } else {
                        AttachmentPreviewScreen(request: preview, annotating: annotating)
                    }
                } else {
                    NavigationStack {
                        QuickLookContent(urls: preview.items.map(\.url), start: preview.start, content: PreviewContent())
                            .toolbar { done }
                    }
                }
            } else {
                pending
            }
        }
        .onDisappear(perform: stop)
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Done") { stop(); dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    private var pending: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let image = request.thumbnail {
                    Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
                } else {
                    Image(systemName: AttachmentView.symbol(for: attachment.mediaType))
                        .font(.largeTitle).foregroundStyle(.secondary)
                }
                if request.transfer.phase == .failed {
                    Text("Couldn’t download this file.")
                    Button("Try Again", action: start).buttonStyle(.borderedProminent)
                } else if case .loading(let bytes) = request.transfer.phase, attachment.byteCount > 0 {
                    ProgressView(value: Double(bytes), total: Double(attachment.byteCount)) {
                        Text("Downloading")
                    } currentValueLabel: {
                        Text(Int64(bytes), format: .byteCount(style: .file))
                    }.frame(maxWidth: 360)
                } else {
                    ProgressView("Opening")
                }
            }
            .padding()
            .navigationTitle(attachment.filename)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { done }
        }
        .onAppear(perform: start)
        .task(id: request.transfer.file) {
            guard let url = request.transfer.file else { return }
            if attachment.isPatchFile, let parsed = await PatchCache.patch(at: url) {
                guard !Task.isCancelled else { return }
                patch = PatchReviewRequest(attachment: attachment, patch: parsed, file: url)
            } else {
                preview = .gallery(opening: attachment, at: url, among: request.group,
                                   subtitle: request.subtitle, comments: annotating != nil) {
                    chats.downloadedFile(for: $0, in: thread)
                }
            }
        }
    }

    private func start() {
        request.transfer.start { progress in
            try await chats.previewFile(attachment, in: thread, progress: progress)
        }
        // As before, let siblings that finish in time join the gallery without delaying the tapped file.
        if others.isEmpty, attachment.annotation == nil, AttachmentPreviewRequest.document(attachment) == nil,
           !attachment.isPatchFile {
            for other in LinkAttachment.previewGallery(opening: attachment, among: request.group)
                where other.id != attachment.id && other.annotation == nil && !other.isPatchFile &&
                    AttachmentPreviewRequest.document(other) != .shader && chats.downloadedFile(for: other, in: thread) == nil {
                others.append(Task { _ = try? await chats.previewFile(other, in: thread, progress: { _ in }) })
            }
        }
    }

    private func stop() {
        request.transfer.cancel()
        for task in others { task.cancel() }
        others.removeAll()
    }
}

/// A message's files in Quick Look, a text file as its own selectable text, or a Markdown or shader file rendered or
/// as its source, with Mark Up to comment on part of what shows and Comment… in Mark Up's menu for the whole file.
struct AttachmentPreviewScreen: View {
    let request: AttachmentPreviewRequest
    let annotating: Annotating
    @State private var content = PreviewContent()
    @State private var current: Int
    @State private var text: String?
    /// A document's source rather than the document rendered.
    @State private var showsSource = false
    @State private var markdown: MarkdownDocument?
    /// The still being marked, while Mark Up is on.
    @State private var snapshot: UIImage?
    @State private var selection: CGRect?
    @State private var commenting: AnnotationRequest?
    /// Whether the comment last open was saved, which ends Mark Up.
    @State private var saved = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    init(request: AttachmentPreviewRequest, annotating: Annotating) {
        self.request = request
        self.annotating = annotating
        _current = State(initialValue: request.start)
    }

    private var item: AttachmentPreviewRequest.Item { request.items[min(current, request.items.count - 1)] }
    /// A Markdown or shader file on its own; a Markdown file over 2 MB opens in Quick Look, as it would take too long
    /// to lay out.
    private var document: AttachmentPreviewRequest.Document? {
        guard request.items.count == 1, let document = AttachmentPreviewRequest.document(item.attachment) else { return nil }
        let size = (try? item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        return document == .shader || size <= 2 << 20 ? document : nil
    }
    private var showsText: Bool {
        request.items.count == 1 && (document == nil ? AttachmentPreviewRequest.isText(item) : showsSource)
    }
    /// A PDF on its own shows in PDFKit, which tells the page showing for Mark Up, as Quick Look does not.
    private var showsPDF: Bool { request.items.count == 1 && MarkUpStill.kind(of: item.attachment, at: item.url) == .pdf }

    var body: some View {
        NavigationStack {
            ZStack {
                if showsText {
                    if let text {
                        SelectableTextPreview(text: text, content: content) { quote, range in
                            commenting = AnnotationRequest(sourceAttachmentID: item.attachment.id, sourceFilename: item.attachment.filename,
                                                           quote: quote,
                                                           caption: AnnotationNotes.linesCaption(item.attachment.filename,
                                                                                                 new: AnnotationNotes.lines(of: range, in: text)),
                                                           monospaced: true)
                        }
                    } else {
                        ProgressView()
                    }
                } else if document == .markdown {
                    if let markdown { HostedContent(content: content) { MarkdownDocumentView(markdown) } }
                    else { ProgressView() }
                } else if document == .shader {
                    ShaderPreview(url: item.url)
                } else if showsPDF {
                    PDFContent(url: item.url, content: content)
                } else {
                    QuickLookContent(urls: request.items.map(\.url), start: request.start, content: content)
                }
                if let snapshot {
                    RegionMarkingCanvas(snapshot: snapshot, selection: $selection) { region in
                        guard let image = snapshot.cgImage else { return }
                        saved = false
                        commenting = AnnotationRequest(sourceAttachmentID: item.attachment.id, sourceFilename: item.attachment.filename,
                                                       region: region, markedPNG: AnnotationNotes.markedPNG(image, region: region))
                    }
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .safeAreaInset(edge: .top) {
                if document != nil, snapshot == nil {
                    Picker("Show", selection: $showsSource) {
                        Text("Preview").tag(false)
                        Text("Source").tag(true)
                    }
                    .pickerStyle(.segmented).fixedSize().padding(.vertical, 6)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(item.attachment.filename).font(.headline).lineLimit(1).truncationMode(.middle)
                        if let subtitle = request.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if item.attachment.annotation == nil { markUp }
                    ShareLink(item: item.url)
                }
            }
        }
        // Quick Look tells nothing of a swipe to another file; the title follows it within moments.
        .task {
            guard request.items.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                if snapshot == nil, let index = content.currentIndex, index != current { current = index }
            }
        }
        .task(id: showsText || document != nil) {
            guard showsText || document != nil, text == nil else { return }
            let url = item.url, renders = document == .markdown
            let (read, parsed) = await Task.detached {
                let read = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                return (read, renders ? MarkdownDocument(read) : nil)
            }.value
            text = read
            markdown = parsed
        }
        .sheet(item: $commenting, onDismiss: {
            if saved { snapshot = nil }
            selection = nil
        }) { comment in
            AnnotationCommentSheet(request: comment) { words in
                try annotating.save(comment, words)
                saved = true
            }
        }
    }

    private var markUp: some View {
        MarkUpMenu(isOn: snapshot != nil) {
            snapshot = nil
            saved = false
            commenting = .attachment(item.attachment)
        } toggle: {
            if snapshot != nil {
                snapshot = nil
                selection = nil
            } else {
                current = content.currentIndex ?? current
                Task { snapshot = await still() }
            }
        }
    }

    /// A picture is marked on itself, as it shows before zooming, and a PDF on the page showing. Quick Look draws
    /// in another process, so a snapshot of it is black: any other file is marked on the page Quick Look renders of it.
    private func still() async -> UIImage? {
        let item = item
        if document == .shader, !showsText {
            // Metal draws outside the view hierarchy, so a snapshot of it is black.
            let size = content.view?.bounds.size ?? CGSize(width: 1024, height: 640)
            return (try? await ShaderPipeline.still(of: item.url, width: Int(size.width * displayScale),
                                                    height: Int(size.height * displayScale), scale: Float(displayScale)))
                .map { UIImage(cgImage: $0, scale: displayScale, orientation: .up) }
        }
        if showsText || document != nil { return content.snapshot() }
        switch MarkUpStill.kind(of: item.attachment, at: item.url) {
        case .image:
            return DecodedImages.downsampled(item.url, to: 2400)
        case .pdf:
            // Among other files Quick Look shows the PDF and tells no page, so its first.
            guard let page = content.pdf?.currentPage ?? PDFDocument(url: item.url)?.page(at: 0) else { return nil }
            return MarkUpStill.page(page)
        case .document:
            let size = content.view?.bounds.size ?? .zero
            return await MarkUpStill.document(item.url, fitting: size.width > 0 ? size : CGSize(width: 1024, height: 1024),
                                              scale: displayScale)
        }
    }
}

/// Mark Up freezes what shows to drag a box on; its menu comments on the whole file. The one
/// annotation button in the apps: on the Mac annotating stays by keyboard shortcut only, which a
/// phone has no keyboard for.
struct MarkUpMenu: View {
    let isOn: Bool
    let comment: () -> Void
    let toggle: () -> Void

    var body: some View {
        Menu {
            Button("Comment…", systemImage: "text.bubble", action: comment)
        } label: {
            Label("Mark Up", systemImage: isOn ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
        } primaryAction: {
            toggle()
        }
        .tint(isOn ? Color.accentColor : nil)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// What Mark Up freezes of a file to drag a box on.
enum MarkUpStill {
    enum Kind { case image, pdf, document }

    static func kind(of attachment: LinkAttachment, at url: URL) -> Kind {
        let type = UTType(mimeType: attachment.mediaType).flatMap { $0 == .data ? nil : $0 }
            ?? UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true { return .image }
        if type?.conforms(to: .pdf) == true { return .pdf }
        return .document
    }

    /// A PDF page as it prints, on white, at most `longest` pixels on its longer side.
    static func page(_ page: PDFPage, longest: CGFloat = 2400) -> UIImage {
        var bounds = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 { bounds = CGSize(width: bounds.height, height: bounds.width) }
        let scale = longest / max(bounds.width, bounds.height, 1)
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            guard let pdf = page.pageRef else { return }
            // PDF space runs up from the bottom left; the drawing transform turns and moves the box into place.
            let cg = context.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: scale, y: -scale)
            let box = CGRect(origin: .zero, size: bounds)
            cg.clip(to: box)
            cg.concatenate(pdf.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true))
            cg.drawPDFPage(pdf)
        }
    }

    /// The page Quick Look renders of a document, as large as the preview shows it.
    static func document(_ url: URL, fitting size: CGSize, scale: CGFloat) async -> UIImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
    }
}

/// What the preview shows, kept to freeze it for Mark Up and to know which of the files is showing.
@MainActor final class PreviewContent {
    weak var view: UIView?
    weak var quickLook: QLPreviewController?
    weak var pdf: PDFView?

    var currentIndex: Int? { quickLook?.currentPreviewItemIndex }

    /// The view as it shows, or `part` of its bounds, on the screen's background where it has none of its own.
    func snapshot(of part: CGRect? = nil) -> UIImage? {
        guard let view else { return nil }
        let part = part ?? view.bounds
        guard part.width > 0, part.height > 0 else { return nil }
        return UIGraphicsImageRenderer(bounds: part).image { context in
            UIColor.systemBackground.resolvedColor(with: view.traitCollection).setFill()
            context.fill(part)
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
    }
}

/// Quick Look inside the preview's own bars, swiping through the message's files as before.
private struct QuickLookContent: UIViewControllerRepresentable {
    let urls: [URL]
    let start: Int
    let content: PreviewContent

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        controller.currentPreviewItemIndex = start
        content.view = controller.view
        content.quickLook = controller
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(urls: urls) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let urls: [URL]

        init(urls: [URL]) { self.urls = urls }

        nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { urls.count }

        nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            urls[index] as NSURL
        }
    }
}

/// SwiftUI content kept as the view Mark Up freezes.
private struct HostedContent<Content: View>: UIViewControllerRepresentable {
    let content: PreviewContent
    @ViewBuilder let view: () -> Content

    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        let controller = UIHostingController(rootView: view())
        content.view = controller.view
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<Content>, context: Context) {
        controller.rootView = view()
        content.view = controller.view
    }
}

/// A PDF on its own, scrolled through as in Quick Look.
private struct PDFContent: UIViewRepresentable {
    let url: URL
    let content: PreviewContent

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(url: url)
        content.view = view
        content.pdf = view
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

/// A text or code file as its text, selectable, with Comment… beside Copy for what is selected.
private struct SelectableTextPreview: UIViewRepresentable {
    let text: String
    let content: PreviewContent
    let comment: (String, NSRange) -> Void

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 24, right: 10)
        view.text = text
        view.delegate = context.coordinator
        content.view = view
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.comment = comment
    }

    func makeCoordinator() -> Coordinator { Coordinator(comment: comment) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var comment: (String, NSRange) -> Void

        init(comment: @escaping (String, NSRange) -> Void) { self.comment = comment }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let text = (textView.text as NSString)
            guard range.length > 0, NSMaxRange(range) <= text.length else { return nil }
            let quote = text.substring(with: range)
            guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let action = UIAction(title: "Comment…", image: UIImage(systemName: "text.bubble")) { [weak self] _ in
                self?.comment(quote, range)
            }
            return UIMenu(children: [action] + suggestedActions)
        }
    }
}
