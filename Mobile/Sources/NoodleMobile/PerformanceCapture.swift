// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import MarketplaceKit
import MetricKit
import os
import SwiftUI
import UIKit

/// Check the actual installation on every launch. Release is the same binary on TestFlight and the App Store.
enum PerformanceCapture {
    private static let release = "com.pdparchitect.noodle.mobile"
    private static let development = release + ".local"

    static func enabled(bundle: String?, debug: Bool, distributor: AppDistributor?) -> Bool {
        if debug && bundle == development { return true }
        guard bundle == release, case .testFlight = distributor else { return false }
        return true
    }

    static func acceptsDiagnostic(bundle: String, testFlight: Bool, current: String?) -> Bool {
        bundle == current && (testFlight || bundle == development)
    }

    private static func testFlight(_ bundle: String?) async -> Bool {
        enabled(bundle: bundle, debug: false, distributor: try? await AppDistributor.current)
    }

    @MainActor static func start() {
        let bundle = Bundle.main.bundleIdentifier
        #if DEBUG
        if enabled(bundle: bundle, debug: true, distributor: nil) {
            begin()
            return
        }
        #endif
        guard bundle == release else { return }
        Task {
            if await testFlight(bundle) { begin() }
        }
    }

    @MainActor private static func begin() {
        let report = PerformanceReport.shared
        guard !report.enabled else { return }
        report.start(enabled: true)
        if #available(iOS 27, *) {
            Task {
                let manager = MetricManager()
                for await diagnostic in manager.diagnosticReports {
                    guard case .hang(let hang) = diagnostic.result,
                          acceptsDiagnostic(bundle: diagnostic.environment.bundleIdentifier,
                                            testFlight: diagnostic.environment.isTestFlightApp,
                                            current: Bundle.main.bundleIdentifier) else { continue }
                    let labels = diagnostic.environment.signpostData
                        .filter { $0.interval.intersects(diagnostic.timeRange) }
                        .sorted { $0.interval.start > $1.interval.start }
                    let activity = labels.lazy.compactMap { PerformanceActivity.label(category: $0.category, name: $0.name) }.first
                    report.freeze(at: diagnostic.timeRange.start, seconds: hang.hangDuration.converted(to: .seconds).value,
                                  activity: activity ?? .other)
                }
            }
        } else {
            MXMetricManager.shared.add(legacy)
        }
    }

    @MainActor private static let legacy = LegacyHangs()

    /// Older systems deliver a batch, without an individual timestamp for each hang.
    private final class LegacyHangs: NSObject, MXMetricManagerSubscriber {
        func didReceive(_ payloads: [MXDiagnosticPayload]) {
            for payload in payloads {
                let time = payload.timeStampEnd
                for (index, hang) in (payload.hangDiagnostics ?? []).enumerated() {
                    guard acceptsDiagnostic(bundle: hang.metaData.bundleIdentifier, testFlight: hang.metaData.isTestFlightApp,
                                            current: Bundle.main.bundleIdentifier) else { continue }
                    let labels = (hang.signpostData ?? []).sorted { $0.beginTimeStamp > $1.beginTimeStamp }
                    let activity = labels.lazy.compactMap { PerformanceActivity.label(category: $0.category, name: $0.name) }.first
                    let seconds = hang.hangDuration.converted(to: .seconds).value
                    Task { @MainActor in
                        PerformanceReport.shared.freeze(at: time, seconds: seconds, activity: activity ?? .other, index: index)
                    }
                }
            }
        }
    }
}

/// Correlate a hang with the activity the system captured when it happened. Never copy a
/// diagnostic payload, stack trace, arbitrary signpost label or user-supplied name into the report.
@MainActor final class PerformanceActivity {
    private static let log: OSLog = {
        if #available(iOS 27, *) { return MetricManager.logHandle(category: "NoodlePerformance") }
        return MXMetricManager.makeLogHandle(category: "NoodlePerformance")
    }()
    private let id = OSSignpostID(log: log)
    private let name: StaticString
    private var ended = false

    nonisolated static func label(category: String, name: String) -> PerformanceReport.Activity? {
        guard category == "NoodlePerformance" else { return nil }
        switch name {
        case "Chat": return .chat
        case "List": return .list
        case "Noodlet": return .noodlet
        case "HubNoodlet": return .hubNoodlet
        default: return nil
        }
    }

    static func begin(_ activity: PerformanceReport.Activity) -> PerformanceActivity? {
        guard PerformanceReport.shared.enabled else { return nil }
        switch activity {
        case .chat: return PerformanceActivity("Chat")
        case .list: return PerformanceActivity("List")
        case .noodlet: return PerformanceActivity("Noodlet")
        case .hubNoodlet: return PerformanceActivity("HubNoodlet")
        case .other: return nil
        }
    }

    private init(_ name: StaticString) {
        self.name = name
        mxSignpost(.begin, log: Self.log, name: name, signpostID: id)
    }

    func end() {
        guard !ended else { return }
        ended = true
        mxSignpost(.end, log: Self.log, name: name, signpostID: id)
    }
}

/// Estimate missed refreshes from the system's scheduled deadlines. A ProMotion display can
/// change cadence while moving. Use the slower of the two adjacent schedules for that transition.
struct ScrollFrames {
    private var previous: (timestamp: Double, interval: Double)?
    private(set) var seconds = 0.0
    private(set) var lateFrames = 0

    mutating func tick(timestamp: Double, target: Double) {
        let interval = target - timestamp
        guard interval > 0 else { return }
        defer { previous = (timestamp, interval) }
        guard let previous, timestamp > previous.timestamp else { return }
        let elapsed = timestamp - previous.timestamp
        seconds += elapsed
        lateFrames += max(0, Int((elapsed / max(interval, previous.interval)).rounded()) - 1)
    }
}

/// No display link while a finger rests on the screen or the scroll view is stationary.
/// Only this object's private counters change on each frame.
@MainActor private final class ScrollSample: NSObject {
    private var link: CADisplayLink?
    private var frames = ScrollFrames()
    private let list: Bool
    private let generation = PerformanceReport.shared.generation
    private let activity: PerformanceActivity?

    init(list: Bool) {
        self.list = list
        activity = PerformanceActivity.begin(list ? .list : .chat)
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        frames.tick(timestamp: link.timestamp, target: link.targetTimestamp)
    }

    func finish() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        activity?.end()
        let report = PerformanceReport.shared
        if generation == report.generation && frames.seconds > 0 {
            report.scroll(list: list, seconds: frames.seconds, lateFrames: frames.lateFrames)
        }
    }
}

struct MeasureScrolling: ViewModifier {
    let list: Bool
    @State private var sample: ScrollSample?
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .decelerating || phase == .animating {
                    if sample == nil, scene == .active, PerformanceReport.shared.enabled { sample = ScrollSample(list: list) }
                } else {
                    finish()
                }
            }
            .onChange(of: scene) { if scene != .active { finish() } }
            .onDisappear(perform: finish)
    }

    private func finish() {
        guard let sample else { return }
        sample.finish()
        self.sample = nil
    }
}

extension SharedFile {
    /// Export exactly the preview, only after the person taps Share.
    static func performanceReport(_ text: String) throws -> SharedFile {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = SharedFile(url: folder.appending(path: "Noodle Performance Report.txt"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            try Data(text.utf8).write(to: file.url, options: [.atomic, .completeFileProtection])
            return file
        } catch {
            file.delete()
            throw error
        }
    }
}

struct PerformanceReportPage: View {
    @State private var text: String?
    @State private var lines: [Substring] = []
    @State private var sharing: SharedFile?
    @State private var exportFailed = false
    @State private var confirming = false
    @State private var failed = false
    private let report = PerformanceReport.shared

    var body: some View {
        Group {
            if let text {
                if text == PerformanceReport.emptyText {
                    Text(verbatim: text).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(lines.indices, id: \.self) { index in
                                Text(verbatim: String(lines[index])).textSelection(.enabled)
                            }
                        }
                        .font(.callout.monospacedDigit())
                        .padding()
                    }
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Share", systemImage: "square.and.arrow.up") {
                                do { sharing = try .performanceReport(text) }
                                catch { exportFailed = true }
                            }
                        }
                        ToolbarItem(placement: .bottomBar) {
                            Button("Delete Report", role: .destructive) { confirming = true }
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Performance Report")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .sheet(item: $sharing) { shared in
            ShareSheet(file: shared.url) { sharing = nil }
                .ignoresSafeArea()
                .onDisappear { shared.delete() }
        }
        .alert("Couldn’t prepare the report. Try again.", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog("Delete Report?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete Report", role: .destructive) {
                text = nil
                lines = []
                Task {
                    failed = !(await report.delete())
                    await reload()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn’t delete the saved report. Try again.", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func reload() async {
        let snapshot = await report.text()
        guard !Task.isCancelled else { return }
        lines = snapshot.split(separator: "\n", omittingEmptySubsequences: false)
        text = snapshot
    }
}
