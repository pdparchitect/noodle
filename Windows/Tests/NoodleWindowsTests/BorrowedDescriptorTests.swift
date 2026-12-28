// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
import Testing
import WinSDK
import WindowsPOSIX

/// Code lent a descriptor leaves it open for its owner to close: closing it as well would close, when the owner did,
/// whatever Windows had given its number to meanwhile.
struct BorrowedDescriptorTests {
    /// The file a descriptor's handle is open on, if it is open.
    private func path(of descriptor: Int32) -> String? {
        var buffer = [WCHAR](repeating: 0, count: 1024)
        let length = GetFinalPathNameByHandleW(HANDLE(bitPattern: _get_osfhandle(descriptor)), &buffer, DWORD(buffer.count), 0)
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF16.self) : nil
    }

    @Test func aCopyLeavesBothDescriptorsOpen() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-lent-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source"), destination = folder.appendingPathComponent("destination")
        try Data("payload".utf8).write(to: source)
        let input = open(source.path, O_RDONLY), output = open(destination.path, O_WRONLY | O_CREAT, 0o600)
        #expect(try ComputerTransferFiles.copy(source: input, destination: output) == 7)
        for (descriptor, file) in [(input, source), (output, destination)] {
            #expect(path(of: descriptor)?.hasSuffix(file.lastPathComponent) == true)
            #expect(close(descriptor) == 0)
        }
        #expect(try Data(contentsOf: destination) == Data("payload".utf8))
    }
}
