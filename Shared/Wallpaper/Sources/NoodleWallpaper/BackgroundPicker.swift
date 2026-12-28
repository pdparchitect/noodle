// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleWallpaperCore
import PhotosUI
import SwiftUI

/// What a background editor currently shows. The editor owns an imported file
/// until it applies or discards the selection.
public struct BackgroundSelection: Equatable {
    public var background: ConversationBackground
    public var file: PreparedBackgroundFile?

    public init(background: ConversationBackground = ConversationBackground(), file: PreparedBackgroundFile? = nil) {
        self.background = background
        self.file = file
    }

    public static func imported(_ file: PreparedBackgroundFile) -> BackgroundSelection {
        BackgroundSelection(background: ConversationBackground(imageFilename: "preview", mediaKind: file.kind), file: file)
    }
}

/// The grid of preset swatches and the Choose Background and Create Image row shared by
/// every background editor. Its two rows join the enclosing stack, so the editor
/// keeps its own header, preview, extra controls and status lines.
public struct BackgroundPicker: View {
    @Binding private var selection: BackgroundSelection
    @Binding private var busy: Bool
    @Binding private var failure: String?
    @State private var choosingFile = false
    @State private var choosingPhoto = false
    @State private var photoSelection: PhotosPickerItem?
    @State private var importTask: Task<Void, Never>?
    @State private var sourceImageData: Data?
    /// The wallpapers on disk when the dialog was opened; nil while it is closed.
    @State private var wallpapers: [SystemWallpaper]?
    /// Default leads the first row; each row below is one family of ten.
    private static let rows = stride(from: 0, to: ConversationBackgroundPreset.allCases.count, by: 10).map {
        Array(ConversationBackgroundPreset.allCases[$0..<min($0 + 10, ConversationBackgroundPreset.allCases.count)])
    }

    public init(selection: Binding<BackgroundSelection>, busy: Binding<Bool>, failure: Binding<String?>) {
        _selection = selection
        _busy = busy
        _failure = failure
    }

    public var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(Array(Self.rows.enumerated()), id: \.offset) { index, row in
                GridRow {
                    if index == 0 {
                        choice("Default", background: ConversationBackground())
                    } else {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                    ForEach(row, id: \.self) { preset in
                        choice(preset.name, background: ConversationBackground(preset: preset))
                    }
                }
            }
        }
        HStack(spacing: 8) {
            ImageSourceMenu(title: "Choose Background…",
                chooseFile: { choosingFile = true },
                choosePhoto: { photoSelection = nil; choosingPhoto = true },
                chooseWallpaper: { wallpapers = SystemWallpaper.available() })
                .frame(minWidth: 0, maxWidth: .infinity)
            if #available(macOS 15.1, *) {
                NoodleImagePlaygroundButton(sourceImageData: sourceImageData, shape: NSScreen.main?.frame.size) { url in
                    load { try Self.generatedImage(at: url) }
                }
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .disabled(busy)
        .onDisappear { importTask?.cancel(); importTask = nil }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: BackgroundMedia.allowedContentTypes) { result in
            switch result {
            case .success(let url): load { try await PreparedBackgroundFile.prepare(url) }
            case .failure(let error): failure = error.localizedDescription
            }
        }
        .sheet(isPresented: Binding(get: { wallpapers != nil }, set: { if !$0 { wallpapers = nil } })) {
            SystemWallpaperSheet(wallpapers: wallpapers ?? []) { wallpaper in
                let url = wallpaper.url
                load { try await PreparedBackgroundFile.prepare(url) }
            }
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photoSelection,
            matching: .images, preferredItemEncoding: .current)
        .task(id: photoSelection) {
            guard let photoSelection else { return }
            busy = true; failure = nil
            defer { busy = false }
            do {
                guard let photo = try await photoSelection.loadTransferable(type: BackgroundPhoto.self) else {
                    throw ConversationBackgroundError.invalidImage
                }
                try Task.checkCancellation()
                let file = try await Task.detached { try PreparedBackgroundFile.prepare(imageData: photo.data) }.value
                try Task.checkCancellation()
                selection = .imported(file)
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? ConversationBackgroundError)?.localizedDescription
                    ?? "Photos couldn’t provide this image. If it’s in iCloud, open it in Photos and let it download, then try again. You can also use Choose Background → Choose File."
            }
        }
        // Image Playground starts from the still image being previewed, if any.
        .task(id: selection.file?.url) {
            sourceImageData = nil
            guard let file = selection.file, file.kind == .image else { return }
            let url = file.url
            sourceImageData = await Task.detached { try? Data(contentsOf: url) }.value
        }
    }

    private func load(_ prepare: @escaping @Sendable () async throws -> PreparedBackgroundFile) {
        busy = true; failure = nil
        importTask?.cancel()
        importTask = Task {
            defer { busy = false }
            do {
                let file = try await Task.detached(operation: prepare).value
                guard !Task.isCancelled else { return }
                selection = .imported(file)
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    private nonisolated static func generatedImage(at url: URL) throws -> PreparedBackgroundFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 50 * 1024 * 1024 else {
            throw ConversationBackgroundError.invalidImage
        }
        return try PreparedBackgroundFile.prepare(imageData: Data(contentsOf: url))
    }

    private func choice(_ title: String, background: ConversationBackground) -> some View {
        let selected = selection.background == background
        return Button {
            selection = BackgroundSelection(background: background); failure = nil
        } label: {
            ConversationBackgroundView(background: background)
                .overlay { if background.isDefault { Image(systemName: "nosign").foregroundStyle(.secondary) } }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                .padding(3)
                .overlay(Circle().stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
                // The wallpaper artwork intentionally ignores input. Give the
                // swatch its own hit area.
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .frame(minWidth: 0, maxWidth: .infinity)
        .disabled(busy)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "Selected" : "Not selected")
    }
}
