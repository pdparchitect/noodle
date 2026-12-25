import Foundation
import NoodleCore
import Testing

/// Files Noodle replaces are never held by the programs it starts meanwhile, such as bots or their tools.
struct AtomicFileTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-atomic-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Programs started while a file is written inherit none of its handles, so none can keep it from being put in
    /// place, and no temporary file is left behind.
    @Test func filesWrittenWhileProgramsStartAreNotHeldByThem() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let stop = Date().addingTimeInterval(3)
        let started = Thread {
            while Date() < stop {
                let program = Process()
                program.executableURL = URL(fileURLWithPath: system + #"\System32\PING.EXE"#)
                // About a second, so whatever it inherits stays held while the writes go on.
                program.arguments = ["-n", "2", "127.0.0.1"]
                program.standardOutput = FileHandle.nullDevice
                program.standardError = FileHandle.nullDevice
                try? program.run()
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        started.start()
        var writes = 0
        var held: [String] = []
        while Date() < stop {
            do {
                try AtomicFile.write(Data("\(writes)".utf8), to: folder.appendingPathComponent("file\(writes % 10).json"))
            } catch {
                // Windows error 32: a program has the file open. Rarely, with the whole suite running, a write instead
                // finds its handle closed under it (EBADF), which is not this.
                let text = "\(error)"
                if text.contains("code: 32") || text.contains("Code=32") { held.append(text) }
            }
            writes += 1
        }
        #expect(writes > 100)
        #expect(held.isEmpty, "\(held.count) of \(writes) writes failed, first: \(held.first ?? "")")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix("file") }
        #expect(left.isEmpty)
    }

    /// A write that cannot be put in place says what Windows said and leaves nothing behind.
    @Test func aFailedWriteKeepsWindowsCodeAndLeavesNothing() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A folder with something in it cannot be replaced by a file.
        let taken = folder.appendingPathComponent("taken", isDirectory: true)
        try FileManager.default.createDirectory(at: taken.appendingPathComponent("inside"), withIntermediateDirectories: true)
        let error = try #require(throws: (any Error).self) { try AtomicFile.write(Data("x".utf8), to: taken) } as NSError
        #expect(error.domain == "Windows")
        #expect(error.code == 5)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["taken"])
    }
}
