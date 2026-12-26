import Foundation
import ProductIdentity
import Testing
import WinSDK
@testable import NoodleWindowsApp

/// The app around the conversations: where its window comes back, its log, and what Help › About Noodle says.
struct AppShellTests {
    private func placement(_ left: Int32, _ top: Int32, _ right: Int32, _ bottom: Int32, show: Int32, flags: Int32 = 0) -> WINDOWPLACEMENT {
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        placement.showCmd = UINT(show)
        placement.flags = UINT(flags)
        placement.rcNormalPosition = RECT(left: left, top: top, right: right, bottom: bottom)
        return placement
    }

    /// The window comes back where it was and as big, maximized if it was, and one closed minimized as it was before.
    @Test func theWindowComesBackWhereItWas() throws {
        let normal = WindowPlacement.saved(placement(100, 80, 1300, 900, show: SW_SHOWNORMAL))
        #expect(normal == [100, 80, 1300, 900, 0])
        let restored = try #require(WindowPlacement.placement(normal))
        #expect(restored.showCmd == UINT(SW_SHOWNORMAL))
        #expect(restored.rcNormalPosition.left == 100 && restored.rcNormalPosition.bottom == 900)

        let maximized = WindowPlacement.saved(placement(100, 80, 1300, 900, show: SW_SHOWMAXIMIZED))
        #expect(try #require(WindowPlacement.placement(maximized)).showCmd == UINT(SW_SHOWMAXIMIZED))
        let minimizedFromMaximized = WindowPlacement.saved(placement(0, 0, 800, 600, show: SW_SHOWMINIMIZED, flags: WPF_RESTORETOMAXIMIZED))
        #expect(minimizedFromMaximized.last == 1)
        let minimized = WindowPlacement.saved(placement(0, 0, 800, 600, show: SW_SHOWMINIMIZED))
        #expect(try #require(WindowPlacement.placement(minimized)).showCmd == UINT(SW_SHOWNORMAL))

        // Anything else is not a saved place.
        #expect(WindowPlacement.placement([]) == nil)
        #expect(WindowPlacement.placement([100, 80, 50, 900, 0]) == nil)
        #expect(WindowPlacement.placement([0, 0, 800, 600]) == nil)
    }

    /// The log carries on in Noodle.log across launches and starts again past its limit, keeping the files before it,
    /// the oldest going.
    @Test func theLogRollsOverKeepingTheFilesBefore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let line = String(repeating: "x", count: 60)
        var log: LogFile? = LogFile(folder: folder, limit: 200, kept: 2)
        log?.write("first")
        log = nil
        // Another launch adds to what the last one wrote.
        log = LogFile(folder: folder, limit: 200, kept: 2)
        log?.write("second")
        let text = { (name: String) in (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        #expect(text("Noodle.log").contains("first") && text("Noodle.log").contains("second"))
        for index in 1...12 { log?.write("\(index) \(line)") }
        log = nil
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(names == ["Noodle.log", "Noodle.1.log", "Noodle.2.log"])
        #expect(text("Noodle.log").contains("12 \(line)"))
        #expect(!text("Noodle.log").contains("first") && !text("Noodle.1.log").contains("first") && !text("Noodle.2.log").contains("first"))
        for name in names { #expect(try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? Int ?? 0 <= 200) }
    }

}
