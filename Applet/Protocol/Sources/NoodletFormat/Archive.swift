// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CZlib)
import CZlib
#if canImport(Compression)
import Compression
#endif
import Foundation

/// A noodlet's files as one compressed file, as a Hub sends it to a device: a header, then each
/// file's name and bytes in turn, all compressed as one stream.
public enum NoodletArchive {
    /// How the stream is compressed. A device opens every format its system has, whichever the Hub sent.
    enum Format: CaseIterable {
        /// Raw DEFLATE, which every system's own zlib reads. All that Linux has.
        case deflate
        #if canImport(Compression)
        /// Apple's LZFSE.
        case lzfse
        #endif

        /// What this system sends. Apple's keep to LZFSE: apps up to Noodle 0.114 and Noodle for iPhone 0.68 open nothing
        /// else, and a person's iPhone and Mac are seldom updated on the same day.
        static var sent: Format {
            #if canImport(Compression)
            .lzfse
            #else
            .deflate
            #endif
        }

        /// The format of an archive, from its first bytes. LZFSE begins with "bvx"; DEFLATE never does here, as what an
        /// archive holds always begins with the same letters.
        static func of(_ start: Data) -> Format {
            #if canImport(Compression)
            if start.starts(with: Data("bvx".utf8)) { return .lzfse }
            #endif
            return .deflate
        }
    }

    static let magic = Data("NOODLET1".utf8)
    private static let piece = 1_048_576

    /// Archives `names`, relative to `root`, into a new file at `destination`. `root` is resolved
    /// already, as `NoodletPath.open` takes it.
    public static func write(_ names: [String], from root: URL, to destination: URL) throws {
        try write(to: destination, as: .sent) { add in
            for name in names {
                let handle = try NoodletPath.open(name, in: root)
                defer { try? handle.close() }
                let size = try handle.seekToEnd()
                try handle.seek(toOffset: 0)
                try add(name, size) { try handle.read(upToCount: piece) ?? Data() }
            }
        }
    }

    /// Archives files given in memory, for tests.
    static func write(entries: [(String, Data)], to destination: URL, as format: Format = .sent) throws {
        try write(to: destination, as: format) { add in
            for (name, data) in entries {
                var sent = false
                try add(name, UInt64(data.count)) { defer { sent = true }; return sent ? Data() : data }
            }
        }
    }

    private typealias Add = (String, UInt64, () throws -> Data) throws -> Void

    private static func write(to destination: URL, as format: Format, _ files: (Add) throws -> Void) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let filter = try compressor(format) { try output.write(contentsOf: $0) }
        try filter.write(magic)
        try files { name, size, read in
            let bytes = Data(name.utf8)
            try filter.write(number(UInt32(bytes.count)) + bytes + number(size))
            var left = size
            while left > 0 {
                let data = try read()
                guard !data.isEmpty, UInt64(data.count) <= left else { throw AppletError("\(name) changed while it was being sent.") }
                try filter.write(data)
                left -= UInt64(data.count)
            }
        }
        try filter.write(number(UInt32(0)))
        try filter.finish()
    }

    /// Unpacks an archive into a new folder at `destination`, replacing whatever is there once
    /// every file has come out.
    public static func extract(_ archive: URL, to destination: URL) throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        let input = try FileHandle(forReadingFrom: archive)
        defer { try? input.close() }
        let format = Format.of(try input.read(upToCount: 3) ?? Data())
        try input.seek(toOffset: 0)
        let unpacked = try decompressor(format) { count in try input.read(upToCount: count) }
        func read(_ count: Int) throws -> Data {
            var data = Data()
            while data.count < count {
                let more = try unpacked(count - data.count)
                guard !more.isEmpty else {
                    throw AppletError("The noodlet arrived incomplete.")
                }
                data.append(more)
            }
            return data
        }
        guard (try? read(magic.count)) == magic else { throw AppletError("This is not a noodlet sent from a Hub.") }
        while true {
            let length = Int(try read(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            if length == 0 { break }
            guard length < 2048, let name = String(data: try read(length), encoding: .utf8) else {
                throw AppletError("The noodlet arrived damaged.")
            }
            let file = try NoodletPath.child(name, in: stage)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: file.path, contents: nil)
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            var left = try read(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            while left > 0 {
                let data = try read(Int(min(left, UInt64(piece))))
                try output.write(contentsOf: data)
                left -= UInt64(data.count)
            }
        }
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: stage)
        } else {
            try fm.moveItem(at: stage, to: destination)
        }
    }

    private static func compressor(_ format: Format, to output: @escaping (Data) throws -> Void) throws
        -> (write: (Data) throws -> Void, finish: () throws -> Void) {
        switch format {
        case .deflate:
            let filter = try Deflater(output: output)
            return (filter.write, filter.finish)
        #if canImport(Compression)
        case .lzfse:
            let filter = try OutputFilter(.compress, using: .lzfse) { if let data = $0 { try output(data) } }
            return ({ try filter.write($0) }, { try filter.finalize() })
        #endif
        }
    }

    /// Reads up to as many bytes as it is asked for; none once the stream ends.
    private static func decompressor(_ format: Format, from input: @escaping (Int) throws -> Data?) throws -> (Int) throws -> Data {
        switch format {
        case .deflate:
            return try Inflater(more: input).read
        #if canImport(Compression)
        case .lzfse:
            let filter = try InputFilter(.decompress, using: .lzfse) { (count: Int) in try input(count) }
            return { try filter.readData(ofLength: $0) ?? Data() }
        #endif
        }
    }

    private static func number<N: FixedWidthInteger>(_ value: N) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}

/// Compresses what it is given as one raw DEFLATE stream (no zlib header), handing each piece out as it fills.
private final class Deflater {
    private var stream = z_stream()
    private var buffer = [UInt8](repeating: 0, count: 65_536)
    private let output: (Data) throws -> Void

    init(output: @escaping (Data) throws -> Void) throws {
        self.output = output
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, zlibVersion(),
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw AppletError("The \(AppletFormat.noun) could not be compressed.")
        }
    }

    deinit { deflateEnd(&stream) }

    func write(_ data: Data) throws { try run(data, flush: Z_NO_FLUSH) }
    func finish() throws { try run(Data(), flush: Z_FINISH) }

    private func run(_ data: Data, flush: Int32) throws {
        var data = data
        try data.withUnsafeMutableBytes { (input: UnsafeMutableRawBufferPointer) in
            stream.next_in = input.baseAddress?.assumingMemoryBound(to: Bytef.self)
            stream.avail_in = uInt(input.count)
            while true {
                let capacity = buffer.count
                let status = buffer.withUnsafeMutableBufferPointer { out -> Int32 in
                    stream.next_out = out.baseAddress
                    stream.avail_out = uInt(capacity)
                    return deflate(&stream, flush)
                }
                guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                    throw AppletError("The \(AppletFormat.noun) could not be compressed.")
                }
                let produced = capacity - Int(stream.avail_out)
                if produced > 0 { try output(Data(buffer[..<produced])) }
                // Without finishing, done once everything given went in and the output had room to spare.
                if flush == Z_FINISH ? status == Z_STREAM_END : stream.avail_out != 0 { break }
            }
        }
    }
}

/// Reads a raw DEFLATE stream back, as much as is asked for at a time.
private final class Inflater {
    private var stream = z_stream()
    private var input: [UInt8] = []
    private var offset = 0
    private var ended = false
    private let more: (Int) throws -> Data?

    init(more: @escaping (Int) throws -> Data?) throws {
        self.more = more
        guard inflateInit2_(&stream, -15, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw AppletError("The \(AppletFormat.noun) could not be read.")
        }
    }

    deinit { inflateEnd(&stream) }

    /// Up to `count` bytes; fewer only where the stream, or what it is read from, ends.
    func read(_ count: Int) throws -> Data {
        var output = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count, !ended {
            var last = false
            if offset == input.count {
                if let data = try more(65_536), !data.isEmpty {
                    input = [UInt8](data)
                    offset = 0
                } else {
                    // The last bytes may still be inside the decompressor.
                    last = true
                }
            }
            let start = offset, room = count - filled
            let status = input.withUnsafeMutableBufferPointer { source in
                output.withUnsafeMutableBufferPointer { destination -> Int32 in
                    stream.next_in = source.baseAddress.map { $0 + start }
                    stream.avail_in = uInt(source.count - start)
                    stream.next_out = destination.baseAddress! + filled
                    stream.avail_out = uInt(room)
                    return inflate(&stream, Z_NO_FLUSH)
                }
            }
            offset = input.count - Int(stream.avail_in)
            filled += room - Int(stream.avail_out)
            switch status {
            case Z_STREAM_END: ended = true
            case Z_OK, Z_BUF_ERROR: break
            default: throw AppletError("The noodlet arrived damaged.")
            }
            if last, room == Int(stream.avail_out) { break }
        }
        return Data(output[..<filled])
    }
}
#endif
