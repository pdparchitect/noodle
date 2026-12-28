// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

enum ComputerCoreResources {
    /// SwiftPM names the bundle after the package and the target, both ComputerCore.
    static let name = "ComputerCore_ComputerCore"
    /// SwiftPM's generated accessor checks beside the executable's main bundle.
    /// Signed macOS apps keep resource bundles inside Contents/Resources instead.
    static let bundle = Bundle.main.url(forResource: name, withExtension: "bundle")
        .flatMap { Bundle(url: $0) } ?? Bundle.module
}

/// The bundled catalogue is the single source for creation choices and image recognition.
public struct ContainerRegistry: Decodable, Sendable {
    public let schemaVersion: Int
    public let defaultTemplateID: String
    public let templates: [ComputerTemplate]
    /// What every computer calls itself: noodle-computer, unless the app's own catalogue names its computers.
    public let hostname: String

    /// Where the catalogue comes from: the app's own, where it ships one for images of its own, as Rook does, and
    /// otherwise the engine's.
    static func catalogueURL(app: Bundle, engine: Bundle) -> URL? {
        app.url(forResource: "container-registry", withExtension: "json") ?? engine.url(forResource: "container-registry", withExtension: "json")
    }

    public static let bundled: ContainerRegistry = {
        do {
            guard let url = catalogueURL(app: .main, engine: ComputerCoreResources.bundle) else {
                throw ComputerError("The container registry is missing from the app bundle.")
            }
            return try ContainerRegistry(data: Data(contentsOf: url))
        } catch {
            fatalError("Invalid bundled container registry: \(error)")
        }
    }()

    public var defaultTemplate: ComputerTemplate { templates.first { $0.id == defaultTemplateID }! }

    public func template(for computer: Computer) -> ComputerTemplate? {
        guard computer.kind == .container else { return nil }
        return templates.first { $0.imageReference == computer.imageReference }
    }

    public init(data: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: data)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, defaultTemplateID, templates, hostname
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        defaultTemplateID = try values.decode(String.self, forKey: .defaultTemplateID)
        templates = try values.decode([ComputerTemplate].self, forKey: .templates)
        hostname = try values.decodeIfPresent(String.self, forKey: .hostname) ?? "noodle-computer"
        guard schemaVersion == 1 else { throw ComputerError("Unsupported container registry version.") }
        // One DNS label: lowercase letters, digits and inner hyphens.
        guard (1...63).contains(hostname.count), hostname.first != "-", hostname.last != "-",
              hostname.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }) else {
            throw ComputerError("The container registry hostname must be one lowercase DNS label.")
        }
        guard templates.contains(where: { $0.id == defaultTemplateID }),
              templates.contains(where: { $0.type == .desktop }),
              templates.contains(where: { $0.type == .shell }) else {
            throw ComputerError("The container registry needs a default template and desktop and shell runtimes.")
        }
        guard Set(templates.map(\.id)).count == templates.count,
              Set(templates.map(\.imageReference)).count == templates.count else {
            throw ComputerError("Container registry IDs and image references must be unique.")
        }
        for template in templates {
            let text = [template.id, template.name, template.description, template.symbol, template.defaultName]
            guard text.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains(where: \.isNewline) }),
                  template.defaultName.count <= 100,
                  !template.imageReference.isEmpty,
                  !template.imageReference.contains(where: \.isWhitespace),
                  !template.imageReference.contains("://"),
                  (1...32).contains(template.defaultCPUs),
                  (1...64).contains(template.minimumMemoryGiB),
                  (template.minimumMemoryGiB...64).contains(template.defaultMemoryGiB),
                  (4...512).contains(template.minimumDiskGiB),
                  (template.minimumDiskGiB...512).contains(template.defaultDiskGiB) else {
                throw ComputerError("Invalid fields or resource limits in container template \(template.id).")
            }
            if template.type == .desktop && (template.minimumMemoryGiB < 2 || template.minimumDiskGiB < 8) {
                throw ComputerError("Desktop templates require 2 GB memory and an 8 GB disk.")
            }
        }
    }
}
