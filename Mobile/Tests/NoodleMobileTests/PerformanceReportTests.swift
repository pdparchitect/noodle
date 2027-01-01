// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleMobile
import Testing

@MainActor struct PerformanceReportTests {
    private final class Clock {
        var time = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private let clock = Clock()
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var file: URL { folder.appending(path: "report.jsonl") }
    private func report(enabled: Bool = true) -> PerformanceReport {
        let report = PerformanceReport(file: file, now: { clock.time })
        report.start(enabled: enabled)
        return report
    }

    @Test func disabledRecordingLeavesNoFileOrMeasurements() async {
        let log = report(enabled: false)
        let session = log.openNoodlet(title: "Quiet garden", streamed: false)
        log.frames(id: session, typicalFPS: 8, slowestFPS: 2, lateFrames: 45)
        log.scroll(list: true, seconds: 2, lateFrames: 20)
        log.freeze(at: clock.time, seconds: 5, activity: .chat)
        log.memoryWarning(Notification(name: .init("MemoryWarning")))
        log.closeNoodlet(session)
        log.background()
        #expect(await log.text() == PerformanceReport.emptyText)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func previewContainsMeasurementsAndOnlyTheNoodletName() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = report()
        let chat = (name: "Avery", bot: "Petal Bot", body: "Private meeting at four")
        let opening = (title: "Paper garden", address: "office.local", file: "meeting.txt")
        log.scroll(list: false, seconds: 2, lateFrames: 3)
        log.freeze(at: clock.time, seconds: 0.5, activity: .chat)
        log.freeze(at: clock.time, seconds: 0.5, activity: .chat)
        log.memoryWarning(Notification(name: .init("MemoryWarning")))
        let session = log.openNoodlet(title: opening.title, streamed: false)
        clock.time.addTimeInterval(4)
        log.frames(id: session, typicalFPS: 8, slowestFPS: 3, lateFrames: 37)
        let preview = await log.text()
        #expect(preview.contains("1.50 late frames/s"))
        #expect(preview.contains("8.00 fps · slowest 3.00 fps · 37 late frames"))
        #expect(preview.contains("Paper garden · on device · 4.00 s"))
        #expect(preview.contains("Memory warning"))
        #expect(preview.contains("Low Power Mode"))
        #expect(preview.components(separatedBy: "Freeze ·").count == 2)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        log.closeNoodlet(session)
        for unsafe in ["https://" + opening.address, "folder\\" + opening.file, "Name\n" + chat.body, "me@example.org"] {
            log.closeNoodlet(log.openNoodlet(title: unsafe, streamed: true))
        }
        let text = await log.text()
        let data = try String(contentsOf: file, encoding: .utf8)
        for value in [chat.name, chat.bot, chat.body, opening.address, opening.file] {
            #expect(!text.contains(value))
            #expect(!data.contains(value))
        }
        #expect(text.contains("Untitled · from Hub"))
        #expect(text.contains("no frame rate measured · 0 late frames"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
        #if os(iOS)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif
    }

    @Test func publishedNamesAndSharedFileMatchThePreview() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = report()
        let names = ["2048: Classic", "Dr. Jump", "Why? #1 · 100%"]
        let id = UUID().uuidString
        for title in names + [id, "a/b", "a@b", "a\\b", "a\nb"] {
            log.closeNoodlet(log.openNoodlet(title: title, streamed: false))
        }
        let text = await log.text()
        for name in names { #expect(text.contains(name)) }
        #expect(!text.contains(id))
        #expect(text.components(separatedBy: "Untitled · on device").count == 6)
        let shared = try SharedFile.performanceReport(text)
        defer { shared.delete() }
        #expect(shared.url.lastPathComponent == "Noodle Performance Report.txt")
        #expect(try Data(contentsOf: shared.url) == Data(text.utf8))
        shared.delete()
        #expect(!FileManager.default.fileExists(atPath: shared.url.path))
    }

    @Test func repeatedSystemBatchKeepsEachHangExactlyOnce() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = report()
        for _ in 0..<2 {
            for index in 0..<2 { log.freeze(at: clock.time, seconds: 2.5, activity: .hubNoodlet, index: index) }
            log.background()
        }
        let text = await log.text()
        #expect(text.components(separatedBy: "Freeze · 2.50 s · Hub noodlet").count == 3)
    }

    @Test func backgroundSnapshotsReplaceOneOpeningAndOmitSuspendedTime() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = report()
        let session = log.openNoodlet(title: "Windmill", streamed: true)
        log.onSnapshot(id: session) { [weak log] in
            log?.frames(id: session, typicalFPS: 24, slowestFPS: 15, lateFrames: 7)
        }
        clock.time.addTimeInterval(3)
        log.background()
        #expect(await log.text().contains("Windmill · from Hub · 3.00 s"))
        clock.time.addTimeInterval(40)
        log.foreground()
        clock.time.addTimeInterval(6)
        log.closeNoodlet(session)
        _ = await log.text()
        let restored = await report().text()
        #expect(restored.components(separatedBy: "Windmill").count == 2)
        #expect(restored.contains("Windmill · from Hub · 9.00 s"))
        #expect(restored.contains("15.00 fps · 7 late frames"))
        clock.time.addTimeInterval(7 * 86_400)
        #expect(await report().text() == PerformanceReport.emptyText)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func deleteAlsoClearsPendingWorkAndDelayedDiagnostics() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = report()
        let original = log.generation
        log.scroll(list: true, seconds: 10, lateFrames: 4)
        log.closeNoodlet(log.openNoodlet(title: "Paper garden", streamed: false))
        let open = log.openNoodlet(title: "Windmill", streamed: true)
        log.memoryWarning(Notification(name: .init("MemoryWarning")))
        #expect(await log.delete())
        #expect(log.generation != original)
        log.closeNoodlet(open)
        log.freeze(at: clock.time, seconds: 3, activity: .list)
        log.background()
        #expect(await log.text() == PerformanceReport.emptyText)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func onlyNewestCompleteEntriesFitInOneMegabyte() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = report()
        for index in 0..<8000 {
            clock.time.addTimeInterval(1)
            log.scroll(list: true, seconds: 1.012345678912345, lateFrames: index)
        }
        log.background()
        let text = await log.text()
        let data = try Data(contentsOf: file)
        #expect(data.count <= 1_000_000)
        let latestKept = text.contains(" · 7999 late frames · ")
        let oldestEvicted = !text.contains(" · 0 late frames · ")
        #expect(latestKept && oldestEvicted)
        #expect(data.last == 10)
    }
}
