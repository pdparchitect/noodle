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
    public let previewRevision: String?
    private static let imageLimit = 4 * 1_048_576
    private let accessing: Bool
    public init(response: AppletResponse, expectedID: UUID) throws {
        guard response.noodletID == expectedID, let bookmark = response.previewBookmark,
              bookmark.count <= 1_048_576 else { throw AppletError("Invalid \(AppletFormat.noun) preview response.") }
        var stale = false
        url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale)
        guard url.isFileURL, AppletBuildIdentity.document(url) == .current else { throw AppletError("Invalid \(AppletFormat.noun) package location.") }
        title = response.title ?? url.deletingPathExtension().lastPathComponent
        imageData = response.mediaType == "image/png" && (response.data?.count ?? 0) <= Self.imageLimit ? response.data : nil
        previewRevision = imageData == nil ? nil : response.previewRevision
        accessing = url.startAccessingSecurityScopedResource()
        guard FileManager.default.isReadableFile(atPath: url.appendingPathComponent(AppletFormat.manifestName(in: url)).path) else {
            if accessing { url.stopAccessingSecurityScopedResource() }
            throw AppletError("The \(AppletFormat.noun) is unavailable or cannot be accessed for preview.")
        }
    }
    /// When Applet has no still, read just the package's own picture while the bookmark is active.
    /// Open relative to the package and bound the read even if the file changes under us.
    public func packagePicture() -> Data? {
        do {
            let file = try NoodletPath.open("preview.png", in: url)
            defer { try? file.close() }
            guard let data = try file.read(upToCount: Self.imageLimit + 1), data.count <= Self.imageLimit else {
                NSLog("Noodlet preview.png is empty or exceeds 4 MiB")
                return nil
            }
            return data
        } catch {
            // A package without any preview is normal. Do not resolve a link even for this check.
            if (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent("preview.png").path)) != nil {
                NSLog("Cannot safely read the noodlet’s preview.png (%@ %ld)", (error as NSError).domain, (error as NSError).code)
            }
            return nil
        }
    }
    deinit { if accessing { url.stopAccessingSecurityScopedResource() } }
}
#endif
