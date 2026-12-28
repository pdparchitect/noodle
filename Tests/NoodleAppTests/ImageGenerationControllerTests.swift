// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Observation
import XCTest
import NoodleCore
@testable import NoodleRuntime

@MainActor final class ImageGenerationControllerTests: XCTestCase {
    private func repository() throws -> WorkspaceRepository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return WorkspaceRepository(rootURL: root)
    }

    func testAssignmentsTrackBrokerGrantsAcrossCorruptionAndRecovery() throws {
        let repository = try repository()
        let bot = AgentRecord(displayName: "Artist")
        let controller = ImageGenerationController(repository: repository)
        var updates: [[UUID: Set<String>]] = []
        controller.onAssignmentsChange = { updates.append($0) }
        try controller.assign(true, to: bot)
        try controller.assign(true, to: bot.id)
        XCTAssertEqual(updates, [[:], [bot.id: ["default"]]])
        XCTAssertTrue(controller.isAssigned(bot))
        let file = repository.rootURL.appendingPathComponent(ImageGenerationSettings.file)
        let saved = try Data(contentsOf: file)
        let corrupt = Data("unreadable".utf8)
        try corrupt.write(to: file)
        XCTAssertThrowsError(try controller.reloadAssignments())
        XCTAssertEqual(updates.last, [:])
        XCTAssertFalse(controller.isAssigned(bot))
        XCTAssertFalse(controller.isAssigned(bot.id))
        XCTAssertThrowsError(try controller.assign(false, to: bot))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
        let reopened = ImageGenerationController(repository: repository)
        XCTAssertNotNil(reopened.failure)
        try saved.write(to: file)
        try controller.reloadAssignments()
        XCTAssertTrue(controller.isAssigned(bot))
        XCTAssertEqual(updates.last, [bot.id: ["default"]])
        try controller.assign(false, to: bot)
        XCTAssertEqual(updates.last, [:])
        XCTAssertFalse(try ImageGenerationSettings.load(root: repository.rootURL).assigned(to: bot.id))
    }

    func testDefaultModelPersistsAndFallsBackAfterRemoval() throws {
        let repository = try repository()
        let store = ImageModelStore(repository: repository.rootURL)
        let models = try ImageDownloadableModel.available.prefix(2).map { item in
            let model = ImageModel(id: item.id, name: item.id, summary: "", repository: "", steps: 1, guidance: 0, size: 1, byteCount: 1)
            let folder = store.directory.appendingPathComponent(model.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(model).write(to: folder.appendingPathComponent("model.json"))
            return model
        }
        let controller = ImageGenerationController(repository: repository)
        let first = try XCTUnwrap(models.first), second = try XCTUnwrap(models.dropFirst().first)
        XCTAssertEqual(controller.currentModel, first)
        XCTAssertFalse(controller.available.contains { $0.id == second.id })
        controller.makeDefault(second)
        XCTAssertEqual(ImageGenerationController(repository: repository).currentModel, second)
        controller.remove(second)
        XCTAssertNil(controller.failure)
        XCTAssertEqual(controller.currentModel, first)
        XCTAssertTrue(controller.available.contains { $0.id == second.id })
        controller.remove(second)
        XCTAssertNotNil(controller.failure)
    }

    func testDownloadReusesCachedModelAndClearsBusyStateOnFilesystemFailure() async throws {
        let repository = try repository()
        let controller = ImageGenerationController(repository: repository)
        let item = try XCTUnwrap(controller.available.first)
        let other = try XCTUnwrap(controller.available.dropFirst().first)
        let model = ImageModel(id: item.id, name: item.id, summary: "", repository: "", steps: 1, guidance: 0, size: 1, byteCount: 1)
        let folder = controller.store.directory.appendingPathComponent(item.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(model).write(to: folder.appendingPathComponent("model.json"))

        func download() async {
            controller.download(item)
            controller.download(other)
            XCTAssertEqual(controller.downloadingID, item.id)
            let finished = expectation(description: "Download finished")
            withObservationTracking { _ = controller.downloadingID } onChange: { finished.fulfill() }
            await fulfillment(of: [finished], timeout: 5)
            XCTAssertNil(controller.downloadingID)
            XCTAssertNil(controller.downloadProgress)
            XCTAssertFalse(controller.cancelling)
        }

        await download()
        XCTAssertNil(controller.failure)
        XCTAssertEqual(controller.currentModel, model)
        XCTAssertEqual(try ImageGenerationSettings.load(root: repository.rootURL).defaultModel, model.id)
        try FileManager.default.removeItem(at: controller.store.directory)
        try Data().write(to: controller.store.directory)
        await download()
        XCTAssertNotNil(controller.failure)
    }

    func testCancellingAHelperDuringOutputDiscardsItsPartialImageAndReleasesTheQueue() async throws {
        let root = try repository().rootURL
        let executable = root.appendingPathComponent("helper")
        try Data("""
        #!/bin/sh
        /bin/cat >/dev/null
        if [ -e "$0.ready" ]; then
            read -r prior < "$0.ready"
            if kill -0 "$prior" 2>/dev/null; then exit 1; fi
            printf complete
            exit 0
        fi
        printf partial
        echo "$$" > "$0.ready"
        exec /bin/sleep 10
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let helper = ImageGenerationHelper(executable: executable)
        let request = ImageGenerationRequest(weights: root, prompt: "fixture", negativePrompt: "", steps: 1,
            guidance: 0, width: 1, height: 1, seed: 5)
        let first = Task { try await helper.png(request) }
        defer { first.cancel() }
        try await RuntimeClockFixture().waitUntil { FileManager.default.fileExists(atPath: executable.path + ".ready") }
        let next = Task { try await helper.png(request) }
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled generation returned a partial image") }
        catch { XCTAssertTrue(error is CancellationError, "Expected cancellation, got \(error)") }
        let image = try await next.value
        XCTAssertEqual(image, Data("complete".utf8))
    }

    func testHelperPassesRequestAndReportsProcessErrors() async throws {
        let repository = try repository()
        let executable = repository.rootURL.appendingPathComponent("helper")
        let helper = ImageGenerationHelper(executable: executable)
        let request = ImageGenerationRequest(weights: repository.rootURL, prompt: "fixture", negativePrompt: "", steps: 1,
            guidance: 0, width: 1, height: 1, seed: 5)
        do { _ = try await helper.png(request); XCTFail("Missing helper succeeded") }
        catch { XCTAssertTrue(error.localizedDescription.contains("no image generation helper")) }
        func script(_ body: String) throws {
            try Data(("#!/bin/sh\n" + body).utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        try script("test \"$1\" = --generate-image && /bin/cat")
        let output = try await helper.png(request)
        XCTAssertEqual(try JSONDecoder().decode(ImageGenerationRequest.self, from: output), request)
        for message in ["fixture model failed", ""] {
            try script("/bin/cat >/dev/null\necho '\(message)' >&2\nexit 1")
            do { _ = try await helper.png(request); XCTFail("Failed process returned an image") }
            catch {
                if message.isEmpty { XCTAssertTrue(error.localizedDescription.contains("stopped unexpectedly")) }
                else { XCTAssertEqual(error.localizedDescription, message) }
            }
        }
        try script("echo 'model could not open' >&2\nexit 1")
        let large = ImageGenerationRequest(weights: repository.rootURL, prompt: String(repeating: "x", count: 2_000_000),
            negativePrompt: "", steps: 1, guidance: 0, width: 1, height: 1, seed: 5)
        do { _ = try await helper.png(large); XCTFail("Failed process returned an image") }
        catch { XCTAssertEqual(error.localizedDescription, "model could not open") }
    }
}
