import Foundation
import WinSDK

/// The Windows clipboard, through its own calls: text a message copies, and files Explorer copied for pasting.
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

    /// Copies from earlier days: a day is long enough for any paste, and the clipboard has moved on since.
    private static func removeOldExports() {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory
        guard let names = try? manager.contentsOfDirectory(atPath: temporary.path) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for name in names where name.hasPrefix(exportPrefix) {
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
}
