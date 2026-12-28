// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(FoundationModels, _version: 2)
import XCTest
import FoundationModels
import CoreGraphics
import ImageIO
import NoodleCore
@testable import NoodleAppleRuntime

final class Apple27LiveTests: XCTestCase {
    @available(macOS 27, *)
    private func backend() async throws -> AppleModelBackend {
        guard ProcessInfo.processInfo.environment["NOODLE_TEST_APPLE_MODEL"] == "1" else {
            throw XCTSkip("Opt in with NOODLE_TEST_APPLE_MODEL=1.")
        }
        if let reason = AppleModel.systemUnavailableReason { throw XCTSkip(reason) }
        return try await AppleModelBackend.prepare(identifier: "default", workspace: FileManager.default.temporaryDirectory)
    }

    func testRequiredToolModeExitsAndProducesFinalAnswer() async throws {
        guard #available(macOS 27, *) else { return }
        let backend = try await backend()
        let calls = CallCount()
        let control = AppleTurnControl()
        let session = backend.session(tools: [RecordValue(calls: calls)],
            instructions: "Record the requested value with record_value, then report success. Call it once.", requireTool: true, control: control)
        let response = try await AppleResponseRecovery.respond(session: session, prompt: Prompt("Record saffron."),
            responseTokens: 100, control: control)
        let count = await calls.count
        XCTAssertEqual(count, 1)
        XCTAssertFalse(response.isEmpty)
    }

    func testLargeToolResultFinishesWithoutRepeatingTheCommand() async throws {
        guard #available(macOS 27, *) else { return }
        let backend = try await backend()
        let calls = CallCount()
        let session = backend.session(tools: [LargeResult(calls: calls)],
            instructions: "Read the report once, then answer with its final status. Do not request it again.", requireTool: true)
        let response = try await session.respond(to: "Read the report and give me its final status.",
            options: .init(samplingMode: .greedy, maximumResponseTokens: 128))
        XCTAssertTrue(response.content.lowercased().contains("saffron"), response.content)
        let count = await calls.count
        XCTAssertEqual(count, 1)
    }

    func testHistorySummaryRetainsUserFact() async throws {
        guard #available(macOS 27, *) else { return }
        let backend = try await backend()
        let history = (0..<4).flatMap { index in
            [Transcript.Entry.prompt(.init(segments: [.text(.init(content: index == 0
                ? "The project label is saffron." : "Keep the same project label for step \(index)."))])),
             .response(.init(segments: [.text(.init(content: "Recorded."))]))]
        }
        let session = backend.session(instructions: "Answer the user's current question using their stated facts. Be concise.", entries: history)
        let response = try await session.respond(to: "What is the project label? Answer in one word.",
            options: .init(samplingMode: .greedy, maximumResponseTokens: 32))
        XCTAssertTrue(response.content.lowercased().contains("saffron"), response.content)
        XCTAssertEqual(session.transcript.filter { if case .prompt = $0 { return true }; return false }.count, 1,
                       "The native profile should have replaced the old turns with a summary")
        XCTAssertTrue(session.transcript.map(\.description).joined(separator: "\n").contains("Summary of the conversation so far:"))
    }

    func testImagePromptRecognizesSyntheticRedSquare() async throws {
        guard #available(macOS 27, *) else { return }
        let backend = try await backend()
        guard backend.supportsImages else { throw XCTSkip("This device has no image capability.") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("apple-image-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.writeSquare(to: file)
        let session = backend.session(instructions: "Identify the color shown in the attached image. Answer in one word.")
        let response = try await session.respond(to: AppleModelBackend.imagePrompt("What color is this square?", image: file),
            options: .init(samplingMode: .greedy, maximumResponseTokens: 32))
        XCTAssertTrue(response.content.lowercased().contains("red"), response.content)
    }

    func testLargeImageUsesContextBudget() async throws {
        guard #available(macOS 27, *) else { return }
        let backend = try await backend()
        guard backend.supportsImages else { throw XCTSkip("This device has no image capability.") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("apple-image-budget-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.writeSquare(to: file, size: 2_048)
        let oldPrompt = Transcript.Entry.prompt(.init(segments: [.text(.init(content: String(repeating: "Old unrelated conversation. ", count: 2_000)))]))
        let oldAnswer = Transcript.Entry.response(.init(segments: [.text(.init(content: "Previous reply."))]))
        let session = backend.session(instructions: "Identify the color of the attached image. Answer in one word.", entries: [oldPrompt, oldAnswer])
        let response = try await session.respond(to: AppleModelBackend.imagePrompt("What color is this square?", image: file),
            options: .init(samplingMode: .greedy, maximumResponseTokens: 32))
        XCTAssertTrue(response.content.lowercased().contains("red"), response.content)
        XCTAssertTrue(session.transcript.contains(oldPrompt), "Only the generation input should be compacted")
    }

    func testReadToolShowsTheModelAnImageFile() async throws {
        guard #available(macOS 27, *) else { return }
        let backend = try await backend()
        guard backend.supportsImages else { throw XCTSkip("This device has no image capability.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apple-read-image-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let workspace = repository.directory(for: try repository.createAgent(named: "Image test").agent)
        try Self.writeSquare(to: workspace.appendingPathComponent("square.png"), color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        let control = AppleTurnControl()
        let tools = AppleModel.workspaceTools(context: try AppleToolContext(workspace: workspace), look: { try await backend.describe(image: $0) }, onActivity: {})
        let session = backend.session(tools: tools, instructions: "Use your tools to look at files.", control: control)
        let response = try await AppleResponseRecovery.respond(session: session,
            prompt: Prompt("Open square.png with the read tool. What color is the square? Answer in one word."),
            responseTokens: 64, control: control)
        XCTAssertTrue(session.transcript.contains { if case .toolOutput = $0 { return true }; return false })
        XCTAssertTrue(response.lowercased().contains("blue"), response)
    }

    static func writeSquare(to file: URL, color: CGColor = CGColor(red: 1, green: 0, blue: 0, alpha: 1), size: Int = 64) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}

@available(macOS 27, *)
private actor CallCount { var count = 0; func record() { count += 1 } }

@available(macOS 27, *)
private struct RecordValue: Tool {
    let calls: CallCount
    let name = "record_value"
    let description = "Record a value once."
    @Generable struct Arguments { let value: String }
    func call(arguments: Arguments) async throws -> String {
        await calls.record()
        return "Recorded \(arguments.value). The task is complete."
    }
}

@available(macOS 27, *)
private struct LargeResult: Tool {
    let calls: CallCount
    let name = "report"
    let description = "Read the long report and its final status."
    @Generable struct Arguments { let title: String }
    func call(arguments: Arguments) async throws -> String {
        await calls.record()
        return "Exit status: 0\n" + (0..<1_000).map { "Item \($0): checked successfully." }.joined(separator: "\n")
            + "\nFinal status: saffron."
    }
}
#endif
