// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Noodle Applet runs on a Mac, and hands previews over as security-scoped bookmarks.
#if os(macOS)
import Foundation
import AppletBridge

/// Holds the provider's temporary file access while the attachment thumbnail loads.
public final class NoodletPreviewAccess {
    public let url: URL
    public let title: String
    public let imageData: Data?
    private let accessing: Bool
    public init(response: AppletResponse, expectedID: UUID) throws {
        guard response.noodletID == expectedID, let bookmark = response.previewBookmark,
              bookmark.count <= 1_048_576 else { throw AppletError("Invalid \(AppletFormat.noun) preview response.") }
        var stale = false
        url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale)
        guard url.isFileURL, AppletBuildIdentity.document(url) == .current else { throw AppletError("Invalid \(AppletFormat.noun) package location.") }
        title = response.title ?? url.deletingPathExtension().lastPathComponent
        imageData = response.mediaType == "image/png" && (response.data?.count ?? 0) <= 4 * 1_048_576 ? response.data : nil
        accessing = url.startAccessingSecurityScopedResource()
        guard FileManager.default.isReadableFile(atPath: url.appendingPathComponent(AppletFormat.manifestName(in: url)).path) else {
            if accessing { url.stopAccessingSecurityScopedResource() }
            throw AppletError("The \(AppletFormat.noun) is unavailable or cannot be accessed for preview.")
        }
    }
    deinit { if accessing { url.stopAccessingSecurityScopedResource() } }
}
#endif
