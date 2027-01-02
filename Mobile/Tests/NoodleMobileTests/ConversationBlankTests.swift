// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
@testable import NoodleMobile
import SwiftUI
import Testing
import UIKit

/// Opens long conversations whose newest messages grow once they showed, as pictures and cards do while they load, and looks
/// at what is really drawn (#951). Without `bringRowsBack` four of these were blank with this view run on a Mac with
/// macOS 27.3; a simulator may not show it, so a pass there does not say that it is gone.
@MainActor struct ConversationBlankTests {
    struct Growth: Sendable, CustomTestStringConvertible {
        var height: CGFloat, rows: Int, delay: Int, count: Int
        var testDescription: String { "\(rows) of \(count) to \(Int(height)) after \(delay) ms" }
    }

    nonisolated static let cases = [
        Growth(height: 460, rows: 3, delay: 150, count: 160), Growth(height: 800, rows: 3, delay: 150, count: 160),
        Growth(height: 460, rows: 3, delay: 150, count: 40), Growth(height: 460, rows: 6, delay: 150, count: 160),
        Growth(height: 460, rows: 1, delay: 150, count: 160), Growth(height: 300, rows: 3, delay: 150, count: 160),
        Growth(height: 460, rows: 3, delay: 0, count: 160), Growth(height: 460, rows: 12, delay: 150, count: 160),
        Growth(height: 460, rows: 3, delay: 150, count: 25), Growth(height: 460, rows: 3, delay: 150, count: 60),
        Growth(height: 800, rows: 2, delay: 400, count: 40), Growth(height: 460, rows: 3, delay: 600, count: 160),
    ]

    @Test(arguments: cases) func aConversationIsNeverBlankWhenItsNewestMessagesGrow(_ growth: Growth) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: GrowingConversation(growth: growth))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(growth.delay + 1_000))
        let end = ContinuousClock.now.advanced(by: .seconds(15))
        while !drawsMessages(window), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(100)) }
        #expect(drawsMessages(window), "Nothing is drawn")
    }

    /// Whether any of the rows' blue is in the window's own picture.
    private func drawsMessages(_ window: UIWindow) -> Bool {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let picture = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        guard let image = picture.cgImage, let data = image.dataProvider?.data as Data? else { return false }
        for y in stride(from: 0, to: image.height, by: 16) {
            for x in stride(from: 0, to: image.width, by: 30) {
                let pixel = y * image.bytesPerRow + x * image.bitsPerPixel / 8
                if pixel + 2 < data.count, abs(Int(data[pixel]) - Int(data[pixel + 2])) > 60 { return true }
            }
        }
        return false
    }
}

private struct GrowingConversation: View {
    let growth: ConversationBlankTests.Growth
    private let ids: [UUID]

    init(growth: ConversationBlankTests.Growth) {
        self.growth = growth
        ids = (0..<growth.count).map { _ in UUID() }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                    GrowingRow(index: index, growth: index >= ids.count - growth.rows ? growth : nil).padding(.horizontal, 12).id(id)
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, 8)
        }
        .modifier(ConversationScrolling(latest: LinkMessage(id: ids.last ?? UUID(), conversationID: UUID(), author: .system, body: "",
                                                                   createdAt: .now, delivered: true)))
        .background(.white)
    }
}

private struct GrowingRow: View {
    let index: Int
    let growth: ConversationBlankTests.Growth?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Message \(index)")
            Color(red: 0.2, green: 0.4, blue: 1)
                .frame(width: 260, height: growth.map { loaded ? $0.height : 200 } ?? CGFloat(30 + (index * 37) % 220))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            guard visible, let growth, !loaded else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(growth.delay))
                loaded = true
            }
        }
    }
}
