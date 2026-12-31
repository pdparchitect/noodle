// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import WinSDK
import WinSDK.WIC

/// The Windows clipboard, through its own calls: text a message copies, files Explorer copied for pasting, and what a
/// paste into the composer attaches.
enum Clipboard {
    /// Puts text on the clipboard, replacing what was there.
    static func copy(_ text: String) {
        guard OpenClipboard(nil) else { return }
        defer { CloseClipboard() }
        EmptyClipboard()
        let wide = text.wide
        guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(wide.count * MemoryLayout<UInt16>.size)) else { return }
        guard let pointer = GlobalLock(memory) else {
            GlobalFree(memory)
            return
        }
        wide.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        GlobalUnlock(memory)
        // The clipboard owns the memory once it takes it.
        if SetClipboardData(UINT(CF_UNICODETEXT), memory) == nil { GlobalFree(memory) }
    }

    /// Give Explorer a disposable copy. A paste destination may move or edit it long after Copy returns.
    static func exportFile(_ source: URL, named name: String) throws -> URL {
        let manager = FileManager.default
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileWriteInvalidFileName) }
        removeOldExports()
        let folder = manager.temporaryDirectory.appendingPathComponent("\(exportPrefix)\(UUID())", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent(windowsFileName(name))
        do {
            try manager.copyItem(at: source, to: file)
            // Mark the exported attachment as downloaded so Windows can warn before opening it. The copy is still
            // useful without the mark, on a volume without alternate streams such as FAT32, so a failure is not fatal.
            if let path = file.withUnsafeFileSystemRepresentation({ $0.map { String(cString: $0) } }) {
                try? "[ZoneTransfer]\r\nZoneId=3\r\n".write(toFile: path + ":Zone.Identifier", atomically: false, encoding: .utf8)
            }
            return file
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    /// `name` as Windows takes it in a folder of its own: what Windows refuses in a file name (`\ / : * ? " < > |`,
    /// control characters, dots and spaces at the end) becomes an underscore, a device name such as CON or com1 takes
    /// one in front, and nothing at all is "Attachment". A name a Mac or a Hub allows, such as "Q4: plan?.txt", still
    /// copies, as "Q4_ plan_.txt".
    static func windowsFileName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        var scalars = name.unicodeScalars.map { forbidden.contains($0) ? "_" : $0 }
        for index in scalars.indices.reversed() {
            guard scalars[index] == "." || scalars[index] == " " else { break }
            scalars[index] = "_"
        }
        var cleaned = ""
        cleaned.unicodeScalars.append(contentsOf: scalars)
        guard !cleaned.isEmpty else { return "Attachment" }
        let stem = cleaned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? cleaned
        let devices = Set(["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] })
        return devices.contains(stem.trimmingCharacters(in: .whitespaces).uppercased()) ? "_" + cleaned : cleaned
    }

    private static let exportPrefix = "NoodleCopy-"
    private static let pastePrefix = "NoodlePaste-"

    /// Copies, and pictures and text pasted, from earlier days: a day is long enough for any paste or message, and the
    /// clipboard has moved on since.
    private static func removeOldExports(_ prefix: String = exportPrefix) {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory
        guard let names = try? manager.contentsOfDirectory(atPath: temporary.path) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for name in names where name.hasPrefix(prefix) {
            let folder = temporary.appendingPathComponent(name, isDirectory: true)
            guard let created = (try? manager.attributesOfItem(atPath: folder.path))?[.creationDate] as? Date,
                  created < cutoff else { continue }
            try? manager.removeItem(at: folder)
        }
    }

    /// Explorer expects a DROPFILES header and a double-null-terminated list of UTF-16 paths.
    static func copy(file: URL, owner: HWND?) throws {
        guard let owner, let path = file.withUnsafeFileSystemRepresentation({ $0.map { String(cString: $0) } }),
              FileManager.default.fileExists(atPath: path) else { throw CocoaError(.fileNoSuchFile) }
        var header = DROPFILES()
        header.pFiles = DWORD(MemoryLayout<DROPFILES>.size)
        header.fWide = true
        var data = withUnsafeBytes(of: &header) { Data($0) }
        (path.wide + [0]).withUnsafeBytes { data.append(contentsOf: $0) }
        guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(data.count)) else { throw CocoaError(.fileWriteUnknown) }
        var transferred = false
        defer { if !transferred { GlobalFree(memory) } }
        guard let pointer = GlobalLock(memory) else { throw CocoaError(.fileWriteUnknown) }
        data.copyBytes(to: pointer.assumingMemoryBound(to: UInt8.self), count: data.count)
        GlobalUnlock(memory)
        guard OpenClipboard(owner) else { throw CocoaError(.fileWriteUnknown) }
        defer { CloseClipboard() }
        guard EmptyClipboard(), SetClipboardData(UINT(CF_HDROP), memory) != nil else { throw CocoaError(.fileWriteUnknown) }
        transferred = true
    }

    /// The files on the clipboard, as Explorer's Copy puts them there; nil when it holds none.
    static func files() -> [URL]? {
        guard IsClipboardFormatAvailable(UINT(CF_HDROP)), OpenClipboard(nil) else { return nil }
        defer { CloseClipboard() }
        guard let data = GetClipboardData(UINT(CF_HDROP)) else { return nil }
        let drop = HDROP(OpaquePointer(data))
        let count = DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)
        return (0..<count).compactMap { index in
            let length = DragQueryFileW(drop, index, nil, 0)
            var buffer = [UInt16](repeating: 0, count: Int(length) + 1)
            guard DragQueryFileW(drop, index, &buffer, UINT(buffer.count)) > 0 else { return nil }
            return URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)), as: UTF16.self))
        }
    }

    // MARK: Pasting into the composer

    /// What a paste into the composer attaches, as on the Mac: the files copied, else a picture, else text long enough
    /// to take over the conversation, or any text with Paste as Attachment. Nil leaves the paste to the text box.
    static func pastedPayloads(textAsAttachment: Bool) -> [AttachmentTransferPayload]? {
        let files = self.files() ?? []
        let text = self.text()
        // Office and other apps put a picture of what was copied beside its words, which a paste of them means; only a
        // clipboard without words, as a screenshot or a picture copied from a browser, gives its picture.
        let png = files.isEmpty && text == nil ? picture() : nil
        return AttachmentTransfer.pastedPayloads(fileURLs: files, png: png, tiff: nil, text: text, textAsAttachment: textAsAttachment)
    }

    /// A pasted file as it is, or pasted data as a file of its own, under its name, to go with the next message.
    static func file(for payload: AttachmentTransferPayload) throws -> URL {
        switch payload {
        case .file(let url): return url
        case .data(let data, let name, _):
            removeOldExports(pastePrefix)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(pastePrefix)\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file = folder.appendingPathComponent(windowsFileName(name))
            try AtomicFile.write(data, to: file)
            return file
        }
    }

    /// Publish PNG for modern apps and a device-independent bitmap for older Windows programs.
    static func copyIcon(png: Data, dib: Data, owner: UInt64) throws {
        let format = RegisterClipboardFormatW("PNG".wide)
        guard format != 0, let handle = HWND(bitPattern: UInt(owner)) else { throw CocoaError(.fileWriteUnknown) }
        func block(_ data: Data) throws -> HGLOBAL {
            guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(data.count)) else { throw CocoaError(.fileWriteUnknown) }
            guard let bytes = GlobalLock(memory) else {
                GlobalFree(memory)
                throw CocoaError(.fileWriteUnknown)
            }
            data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
            GlobalUnlock(memory)
            return memory
        }
        // Allocate before emptying the clipboard. Windows owns each successful transfer.
        var picture: HGLOBAL? = try block(png)
        defer { if let picture { GlobalFree(picture) } }
        var bitmap: HGLOBAL? = try block(dib)
        defer { if let bitmap { GlobalFree(bitmap) } }
        guard OpenClipboard(handle) else { throw CocoaError(.fileWriteUnknown) }
        defer { CloseClipboard() }
        guard EmptyClipboard(), SetClipboardData(format, picture) != nil else { throw CocoaError(.fileWriteUnknown) }
        picture = nil
        if SetClipboardData(UINT(CF_DIB), bitmap) != nil { bitmap = nil }
    }

    /// Invoked only by Paste on the icon. Explorer files take precedence over bitmap representations.
    static func iconPicture() -> Data? {
        let images = ["png", "jpg", "jpeg", "gif", "heic", "webp", "bmp", "tif", "tiff"]
        if let url = files()?.first(where: { images.contains($0.pathExtension.lowercased()) }) {
            guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  info.isRegularFile == true, let size = info.fileSize, size <= BackgroundPicture.limit else { return nil }
            return try? Data(contentsOf: url)
        }
        return picture()
    }

    /// The text on the clipboard, if any.
    static func text() -> String? {
        guard IsClipboardFormatAvailable(UINT(CF_UNICODETEXT)), OpenClipboard(nil) else { return nil }
        defer { CloseClipboard() }
        guard let memory = GetClipboardData(UINT(CF_UNICODETEXT)), let pointer = GlobalLock(memory) else { return nil }
        defer { GlobalUnlock(memory) }
        let text = String(decodingCString: pointer.assumingMemoryBound(to: UInt16.self), as: UTF16.self)
        return text.isEmpty ? nil : text
    }

    /// The picture on the clipboard as PNG: as copied, from apps that put a PNG there, or from the bitmap that
    /// screenshots and other apps put there, encoded with Windows Imaging Component.
    static func picture() -> Data? {
        let pngFormat = RegisterClipboardFormatW("PNG".wide)
        let hasPNG = pngFormat != 0 && IsClipboardFormatAvailable(pngFormat)
        guard hasPNG || IsClipboardFormatAvailable(UINT(CF_BITMAP)), OpenClipboard(nil) else { return nil }
        defer { CloseClipboard() }
        if hasPNG, let memory = GetClipboardData(pngFormat), let pointer = GlobalLock(memory) {
            defer { GlobalUnlock(memory) }
            return Data(bytes: pointer, count: Int(GlobalSize(memory)))
        }
        guard let bitmap = GetClipboardData(UINT(CF_BITMAP)) else { return nil }
        return png(from: HBITMAP(OpaquePointer(bitmap)))
    }

    /// A bitmap as PNG, through Windows Imaging Component, its alpha ignored, as a screenshot's is often left empty.
    private static func png(from bitmap: HBITMAP) -> Data? {
        var clsid = CLSID_WICImagingFactory, iid = IID_IWICImagingFactory
        var object: UnsafeMutableRawPointer?
        guard CoCreateInstance(&clsid, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &iid, &object) >= 0,
              let factory = object?.assumingMemoryBound(to: IWICImagingFactory.self) else { return nil }
        defer { _ = factory.pointee.lpVtbl.pointee.Release(factory) }
        var source: UnsafeMutablePointer<IWICBitmap>?
        guard factory.pointee.lpVtbl.pointee.CreateBitmapFromHBITMAP(factory, bitmap, nil, WICBitmapIgnoreAlpha, &source) >= 0,
              let source else { return nil }
        defer { _ = source.pointee.lpVtbl.pointee.Release(source) }
        var stream: UnsafeMutablePointer<IStream>?
        guard CreateStreamOnHGlobal(nil, true, &stream) >= 0, let stream else { return nil }
        defer { _ = stream.pointee.lpVtbl.pointee.Release(stream) }
        var format = GUID_ContainerFormatPng
        var encoder: UnsafeMutablePointer<IWICBitmapEncoder>?
        guard factory.pointee.lpVtbl.pointee.CreateEncoder(factory, &format, nil, &encoder) >= 0, let encoder else { return nil }
        defer { _ = encoder.pointee.lpVtbl.pointee.Release(encoder) }
        var frame: UnsafeMutablePointer<IWICBitmapFrameEncode>?
        guard encoder.pointee.lpVtbl.pointee.Initialize(encoder, stream, WICBitmapEncoderNoCache) >= 0,
              encoder.pointee.lpVtbl.pointee.CreateNewFrame(encoder, &frame, nil) >= 0, let frame else { return nil }
        defer { _ = frame.pointee.lpVtbl.pointee.Release(frame) }
        let picture = UnsafeMutablePointer<IWICBitmapSource>(OpaquePointer(source))
        guard frame.pointee.lpVtbl.pointee.Initialize(frame, nil) >= 0,
              frame.pointee.lpVtbl.pointee.WriteSource(frame, picture, nil) >= 0,
              frame.pointee.lpVtbl.pointee.Commit(frame) >= 0,
              encoder.pointee.lpVtbl.pointee.Commit(encoder) >= 0 else { return nil }
        // The stream's own length: the memory under it may be larger.
        var length = STATSTG()
        var memory: HGLOBAL?
        guard stream.pointee.lpVtbl.pointee.Stat(stream, &length, DWORD(STATFLAG_NONAME.rawValue)) >= 0,
              GetHGlobalFromStream(stream, &memory) >= 0, let memory, let bytes = GlobalLock(memory) else { return nil }
        defer { GlobalUnlock(memory) }
        return Data(bytes: bytes, count: Int(length.cbSize.QuadPart))
    }
}
