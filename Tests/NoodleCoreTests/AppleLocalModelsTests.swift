// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class AppleLocalModelsTests: XCTestCase {
    private func fixture(_ body: (URL, AppleLocalModelStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("local-model-test-\(UUID())").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Qwen-test")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(#"{"model_type":"qwen3","max_position_embeddings":32768}"#.utf8).write(to: source.appendingPathComponent("config.json"))
        try Data(#"{"chat_template":"{{ messages }}"}"#.utf8).write(to: source.appendingPathComponent("tokenizer_config.json"))
        try Data("{}".utf8).write(to: source.appendingPathComponent("tokenizer.json"))
        try Data("synthetic weights".utf8).write(to: source.appendingPathComponent("model.safetensors"))
        try body(source, AppleLocalModelStore(repository: root.appendingPathComponent("Noodle")))
    }

    func testImportPublishesPrivateCopyAndRemovalLeavesSource() throws {
        try fixture { source, store in
            let imported = try store.importModel(from: source)
            XCTAssertEqual(try store.models(), [imported])
            XCTAssertEqual(imported.contextSize, 32_768)
            XCTAssertNil(imported.sourceRepository)
            XCTAssertTrue(AppleLocalModelStore.validIdentifier(imported.id))
            XCTAssertEqual(imported.harnessModel.displayName, imported.name)
            XCTAssertEqual(imported.harnessModel.tag, "MLX")
            let copied = try store.folder(id: imported.id).appendingPathComponent("model.safetensors")
            try Data("changed source".utf8).write(to: source.appendingPathComponent("model.safetensors"))
            XCTAssertEqual(try String(contentsOf: copied), "synthetic weights")
            try store.remove(id: imported.id)
            XCTAssertTrue(try store.models().isEmpty)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        }
    }

    func testGemma4ImportsWithItsTextContextWhileOtherMultimodalModelsAreRejected() throws {
        try fixture { source, store in
            let config = source.appendingPathComponent("config.json")
            try Data(#"{"model_type":"gemma4","vision_config":{},"audio_config":{},"text_config":{"max_position_embeddings":131072}}"#.utf8).write(to: config)
            let imported = try store.importModel(from: source)
            XCTAssertEqual(imported.modelType, "gemma4")
            XCTAssertEqual(imported.contextSize, 131_072)
            // Gemma 4 keeps its context under text_config; a top-level value is not its own.
            try Data(#"{"model_type":"gemma4","max_position_embeddings":4096}"#.utf8).write(to: config)
            XCTAssertThrowsError(try store.importModel(from: source))
            try Data(#"{"model_type":"qwen3","max_position_embeddings":32768,"vision_config":{}}"#.utf8).write(to: config)
            XCTAssertThrowsError(try store.importModel(from: source))
            XCTAssertEqual(try store.models(), [imported])
        }
    }

    func testUnreadableModelIsListedOnlyForRemovalAndDeletesItsWeights() throws {
        try fixture { source, store in
            let imported = try store.importModel(from: source)
            let folder = try store.folder(id: imported.id)
            try Data("damaged".utf8).write(to: folder.appendingPathComponent(".noodle-model.json"))
            XCTAssertTrue(try store.models().isEmpty)
            let unreadable = try store.unreadableModels()
            XCTAssertEqual(unreadable.map(\.id), [imported.id])
            XCTAssertGreaterThanOrEqual(unreadable[0].byteCount, Int64("synthetic weights".utf8.count))
            try store.remove(id: imported.id)
            XCTAssertTrue(try store.unreadableModels().isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
            XCTAssertThrowsError(try store.remove(id: "../" + imported.id))
        }
    }

    func testAbandonedStagingIsReclaimedWithoutTouchingRunningTransfersOrModels() throws {
        try fixture { source, store in
            let imported = try store.importModel(from: source)
            let abandoned = [".download-", ".import-"].map { store.directory.appendingPathComponent($0 + UUID().uuidString.lowercased()) }
            for folder in abandoned {
                try FileManager.default.createDirectory(at: folder.appendingPathComponent("partial"), withIntermediateDirectories: true)
                try Data("partial weights".utf8).write(to: folder.appendingPathComponent("partial/model.safetensors"))
            }
            let running = try store.beginStaging(AppleLocalModelStore.downloadStaging)
            store.removeAbandonedStaging()
            for folder in abandoned { XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path)) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: running.path))
            XCTAssertEqual(try store.models(), [imported])
            store.endStaging(running)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.path), [imported.id])
            // The next transfer reclaims what an earlier run left behind.
            try FileManager.default.createDirectory(at: abandoned[0], withIntermediateDirectories: true)
            let second = try store.importModel(from: source)
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: store.directory.path)), [imported.id, second.id])
        }
    }

    func testQwen4MoETextModels() throws {
        XCTAssertFalse(AppleDownloadableModel.offered(forPhysicalMemory: 32 << 30).contains { $0.name.hasPrefix("Qwen4 ") })
        let offered = AppleDownloadableModel.offered(forPhysicalMemory: 48 << 30)
        let models = offered.filter { $0.name.hasPrefix("Qwen4 ") }
        XCTAssertEqual(models.map(\.name), ["Qwen4 35B-A3B OBLITERATED", "Qwen4 35B-A3B", "Qwen4 35B-A3B Uncensored"])
        XCTAssertEqual(models.first?.repository, "alexcovo/Qwen4-35B-A3B-OBLITERATED-MLX-4bit-text")
        try fixture { source, store in
            let config = #"{"model_type":"qwen4_moe","text_config":{"max_position_embeddings":1048576}}"#
            try Data(config.utf8).write(to: source.appendingPathComponent("config.json"))
            let model = try store.importModel(from: source)
            XCTAssertEqual(model.contextSize, 1_048_576)
            XCTAssertEqual(model.modelType, "qwen4_moe")
        }
    }

    func testQwen35FamilyGptOssAndQwen3NextImport() throws {
        try fixture { source, store in
            let config = source.appendingPathComponent("config.json")
            for (json, type, context) in [
                (#"{"model_type":"qwen3_5","vision_config":{},"text_config":{"max_position_embeddings":262144}}"#, "qwen3_5", 262_144),
                (#"{"model_type":"qwen3_5_moe","vision_config":{},"text_config":{"max_position_embeddings":262144}}"#, "qwen3_5_moe", 262_144),
                (#"{"model_type":"gpt_oss","max_position_embeddings":131072}"#, "gpt_oss", 131_072),
                (#"{"model_type":"qwen3_next","max_position_embeddings":262144}"#, "qwen3_next", 262_144),
            ] {
                try Data(json.utf8).write(to: config)
                let imported = try store.importModel(from: source)
                XCTAssertEqual(imported.modelType, type)
                XCTAssertEqual(imported.contextSize, context)
            }
            try Data(#"{"model_type":"gpt_oss","max_position_embeddings":131072,"vision_config":{}}"#.utf8).write(to: config)
            XCTAssertThrowsError(try store.importModel(from: source))
        }
    }

    func testMissingWeightsUnsupportedModelsAndLinksAreRejectedWithoutPublishing() throws {
        try fixture { source, store in
            let weights = source.appendingPathComponent("model.safetensors")
            try FileManager.default.removeItem(at: weights)
            XCTAssertThrowsError(try store.importModel(from: source))
            let outside = source.deletingLastPathComponent().appendingPathComponent("outside")
            try Data("secret".utf8).write(to: outside)
            try FileManager.default.createSymbolicLink(at: weights, withDestinationURL: outside)
            XCTAssertThrowsError(try store.importModel(from: source))
            try FileManager.default.removeItem(at: weights)
            try Data("weights".utf8).write(to: weights)
            try Data(#"{"model_type":"arbitrary","max_position_embeddings":4096}"#.utf8).write(to: source.appendingPathComponent("config.json"))
            XCTAssertThrowsError(try store.importModel(from: source))
            XCTAssertTrue(try store.models().isEmpty)
        }
    }

    func testCatalogueRejectsLinkedModelsAndTraversalIdentifiers() throws {
        try fixture { source, store in
            let model = try store.importModel(from: source)
            for id in ["../other", "mlx-../../outside", "default", model.id.uppercased()] {
                XCTAssertThrowsError(try store.folder(id: id))
            }
            let path = try store.folder(id: model.id)
            let moved = source.deletingLastPathComponent().appendingPathComponent("moved")
            try FileManager.default.moveItem(at: path, to: moved)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: moved)
            XCTAssertThrowsError(try store.model(id: model.id))
            XCTAssertTrue(try store.models().isEmpty)
        }
    }

    func testMissingAndEscapingWeightShardsAreRejected() throws {
        try fixture { source, store in
            for shard in ["missing.safetensors", "../model.safetensors"] {
                let index = ["weight_map": ["layer.weight": shard]]
                try JSONSerialization.data(withJSONObject: index).write(to: source.appendingPathComponent("model.safetensors.index.json"))
                XCTAssertThrowsError(try store.importModel(from: source))
                XCTAssertTrue(try store.models().isEmpty)
            }
        }
    }

    func testLegacyInspectionDecodesWithoutLocalModelFlag() throws {
        let inspection = try JSONDecoder().decode(AppleHarnessInspection.self, from: Data(#"{"models":[],"version":"old"}"#.utf8))
        XCTAssertNil(inspection.localModelsSupported)
    }
}
