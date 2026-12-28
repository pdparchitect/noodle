// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(FoundationModels, _version: 2)
import XCTest
import Foundation
import MLX
import MLXNN
import MLXLLM
import MLXLMCommon
@testable import NoodleCore
@testable import NoodleAppleRuntime

/// Checks each offered model against this build without downloading its
/// weights: the model is built lazily from its config and matched against the
/// safetensors headers, and its chat template is rendered with a tool.
final class ModelCheckpointProbeTests: XCTestCase {
    func testQwen4TextModelUsesNativeToolCalls() async throws {
        guard #available(macOS 27, *) else { throw XCTSkip("Requires the MLX Apple runtime.") }
        let config = Data("""
            {"model_type":"qwen4_moe","text_config":{
              "hidden_size":64,"num_hidden_layers":4,"num_attention_heads":4,"num_key_value_heads":2,
              "head_dim":32,"vocab_size":1024,"rms_norm_eps":0.000001,"num_experts":8,"num_experts_per_tok":2,
              "moe_intermediate_size":32,"shared_expert_intermediate_size":32,"linear_num_key_heads":2,
              "linear_num_value_heads":4,"linear_key_head_dim":16,"linear_value_head_dim":16,"linear_conv_kernel_dim":4,
              "hc_count":4,"hc_lowrank":16,"indexer_n_heads":2,"indexer_kv_heads":1,"indexer_head_dim":16,
              "indexer_budget":8,"indexer_compress_ratio":4,"ngram_size":3,"heads_per_ngram":2,
              "ngram_vocab_size_base":101,"ple_embed_dim":128,"ple_layer_ids":[2],"eos_token_id":1,
              "layer_types":["linear_attention","linear_attention","linear_attention","indexed_attention"],
              "output_gate_type":"sigmoid","rope_parameters":{"rope_theta":10000000,"partial_rotary_factor":0.25}}}
            """.utf8)
        try await Device.withDefaultDevice(.cpu) {
            let factory = AppleModelBackend.localModelFactory(for: "qwen4_moe")
            let language = try await factory.typeRegistry.createModel(configuration: config, modelType: "qwen4_moe")
            XCTAssertEqual(language.toolCallFormat, .xmlFunction)
            let cache = try language.newCache(parameters: nil)
            let logits = language(MLXArray([Int32(1), 2, 3], [1, 3]), cache: cache)
            XCTAssertEqual(logits.shape, [1, 3, 1024])
            XCTAssertTrue(isFinite(logits).all().item(Bool.self))
            let next = language(MLXArray([Int32(4)], [1, 1]), cache: cache)
            XCTAssertTrue(isFinite(next).all().item(Bool.self))
        }
    }

    func testAvailableModelsLoadInThisBuild() async throws {
        guard ProcessInfo.processInfo.environment["NOODLE_TEST_MODEL_CHECKPOINTS"] == "1" else {
            throw XCTSkip("Set NOODLE_TEST_MODEL_CHECKPOINTS=1 to check the offered models against Hugging Face.")
        }
        var failures: [String] = []
        guard #available(macOS 27, *) else { throw XCTSkip("Requires the MLX Apple runtime.") }
        let prefix = ProcessInfo.processInfo.environment["NOODLE_TEST_MODEL_PREFIX"] ?? ""
        let models = AppleDownloadableModel.available.filter { $0.name.hasPrefix(prefix) }
        XCTAssertFalse(models.isEmpty)
        for model in models {
            do { try await probe(model) } catch { failures.append("\(model.repository): \(error)") }
        }
        XCTAssertEqual(failures, [])
    }

    @available(macOS 27, *)
    private func probe(_ model: AppleDownloadableModel) async throws {
        let names = model.files.map(\.name)
        let base = model.sourceURL.appendingPathComponent("resolve").appendingPathComponent(model.revision)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in model.files where !file.name.hasSuffix(".safetensors") {
            let name = file.name
            let (data, _) = try await URLSession.shared.data(from: file.url(relativeTo: base))
            try data.write(to: folder.appendingPathComponent(name))
        }

        var weights: [String: MLXArray] = [:]
        var metadata: [String: String] = [:]
        for name in names where name.hasSuffix(".safetensors") {
            let url = base.appendingPathComponent(name)
            let (header, dataStart) = try await safetensorsHeader(url)
            for (key, value) in header {
                if key == "__metadata__" { metadata.merge(value as? [String: String] ?? [:]) { $1 }; continue }
                let entry = try XCTUnwrap(value as? [String: Any])
                let shape = try XCTUnwrap(entry["shape"] as? [Int])
                let type = try dtype(XCTUnwrap(entry["dtype"] as? String))
                if ["layer_multipliers", "ngram_heads_offsets", "ngram_heads_vocab_sizes"].contains(key.components(separatedBy: ".").last ?? "") {
                    // Qwen verifies these small hash constants against its config at load time.
                    let offsets = try XCTUnwrap(entry["data_offsets"] as? [Int])
                    guard offsets.count == 2, (1...4096).contains(offsets[1] - offsets[0]) else { throw ProbeError("invalid constant") }
                    let data = try await range(url, dataStart + offsets[0], dataStart + offsets[1] - 1)
                    weights[key] = MLXArray(data, shape, dtype: type)
                } else {
                    weights[key] = MLXArray.zeros(shape, dtype: type)
                }
            }
        }

        let configData = try Data(contentsOf: folder.appendingPathComponent("config.json"))
        let configuration = try JSONDecoder.json5().decode(BaseConfiguration.self, from: configData)
        let language = try await AppleModelBackend.localModelFactory(for: configuration.modelType).typeRegistry.createModel(configuration: configData, modelType: configuration.modelType)
        let checkpoint = try language.prepareCheckpoint(.init(weights: weights, metadata: metadata, perLayerQuantization: configuration.perLayerQuantization))
        weights = checkpoint.weights
        if let quantization = checkpoint.perLayerQuantization {
            quantize(model: language) { path, _ in
                weights["\(path).scales"] != nil ? quantization.quantization(layer: path)?.asTuple : nil
            }
        }
        try language.update(parameters: ModuleParameters.unflattened(weights), verify: [.all])

        let tokenizer = try await AppleTokenizerLoader(modelType: configuration.modelType).load(from: folder)
        let tool: [String: any Sendable] = ["type": "function", "function": [
            "name": "get_weather", "description": "Current weather for a city.",
            "parameters": ["type": "object", "properties": ["city": ["type": "string"]], "required": ["city"]] as [String: any Sendable],
        ] as [String: any Sendable]]
        let first = try tokenizer.applyChatTemplate(messages: [["role": "system", "content": "Be brief."],
                                                              ["role": "user", "content": "Weather in Sofia?"]], tools: [tool])
        let call: [String: any Sendable] = ["type": "function", "function": ["name": "get_weather", "arguments": ["city": "Sofia"]] as [String: any Sendable]]
        let second = try tokenizer.applyChatTemplate(messages: [
            ["role": "user", "content": "Weather in Sofia?"],
            ["role": "assistant", "content": "", "tool_calls": [call]],
            ["role": "tool", "content": "{\"temperature\": 21}"],
        ], tools: [tool])
        let tail = tokenizer.decode(tokenIds: Array(second.suffix(40)))
        if configuration.modelType == "qwen4_moe" {
            XCTAssertTrue(tokenizer.decode(tokenIds: first).contains("get_weather"))
            let replay = tokenizer.decode(tokenIds: second)
            XCTAssertTrue(replay.contains("<function=get_weather>"))
            XCTAssertTrue(replay.contains("temperature"))
        }
        print("PROBE \(model.repository) type=\(configuration.modelType) tensors=\(weights.count)",
              "format=\(language.toolCallFormat.map { "\($0)" } ?? "default") prompt=\(first.count)/\(second.count)",
              "footprint=\(footprint() >> 20)MB tail=\(tail.debugDescription)")
    }

    private func range(_ url: URL, _ lower: Int, _ upper: Int) async throws -> Data {
        // Distinguish signed range redirects in HTTP caches.
        var request = URLRequest(url: url.appending(queryItems: [URLQueryItem(name: "range", value: "\(lower)-\(upper)")]))
        request.setValue("bytes=\(lower)-\(upper)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 206 else { throw ProbeError("server ignored byte range") }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count == upper - lower + 1 { break }
        }
        guard data.count == upper - lower + 1 else { throw ProbeError("range \(lower)-\(upper) returned \(data.count) bytes") }
        return data
    }

    private func safetensorsHeader(_ url: URL) async throws -> ([String: Any], Int) {
        let size = try await range(url, 0, 7).withUnsafeBytes { Int($0.loadUnaligned(as: UInt64.self).littleEndian) }
        guard (1...4_194_304).contains(size) else { throw ProbeError("invalid header length") }
        let header = try await range(url, 8, 8 + size - 1)
        return (try XCTUnwrap(JSONSerialization.jsonObject(with: header) as? [String: Any]), 8 + size)
    }

    private func dtype(_ name: String) throws -> DType {
        switch name {
        case "BOOL": .bool
        case "U8": .uint8
        case "U16": .uint16
        case "U32": .uint32
        case "U64": .uint64
        case "I8": .int8
        case "I16": .int16
        case "I32": .int32
        case "I64": .int64
        case "F16": .float16
        case "BF16": .bfloat16
        case "F32": .float32
        default: throw ProbeError("unsupported dtype \(name)")
        }
    }

    private func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return info.phys_footprint
    }
}

private struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
#endif
