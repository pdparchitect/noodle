// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@_exported import NoodleWallpaperCore

public struct ComputerAppearance: Codable, Equatable, Sendable {
    public var iconSymbol: String?
    public var iconColour = 0
    public var iconImage: Data?
    public var backgroundPreset: String?
    public var backgroundFilename: String?
    public var backgroundMediaKind: BackgroundMediaKind?
    #if canImport(AVFoundation)
    /// Owned temporary import, retained across nested appearance/create sheets.
    /// Only the committed filename and kind are written to computer.json.
    public var backgroundFile: PreparedBackgroundFile? = nil
    private var importedBackground: (url: URL, kind: BackgroundMediaKind)? { backgroundFile.map { ($0.url, $0.kind) } }
    #else
    // Pictures are imported only where a sheet shows them; elsewhere only committed media is kept.
    private var importedBackground: (url: URL, kind: BackgroundMediaKind)? { nil }
    #endif
    public var terminalForeground = "FFFFFF"
    public var terminalBackground = "000000"
    public var terminalOpacity = 1.0

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case iconSymbol, iconColour, iconImage, backgroundPreset
        case backgroundFilename, backgroundMediaKind
        case terminalForeground, terminalBackground, terminalOpacity
    }

    public var background: ConversationBackground {
        ConversationBackground(preset: backgroundPreset.flatMap(ConversationBackgroundPreset.init(rawValue:)),
            imageFilename: importedBackground?.url.lastPathComponent ?? backgroundFilename,
            mediaKind: importedBackground?.kind ?? backgroundMediaKind)
    }

    #if canImport(AVFoundation)
    /// Choosing a preset or an imported file replaces the committed media.
    public mutating func chooseBackground(preset: ConversationBackgroundPreset?, file: PreparedBackgroundFile?) {
        backgroundFile = file
        backgroundPreset = file == nil ? preset?.rawValue : nil
        backgroundFilename = nil; backgroundMediaKind = nil
    }
    #endif

    public func backgroundURL(in directory: URL?) -> URL? {
        if let importedBackground { return importedBackground.url }
        guard let name = backgroundFilename, Self.validBackgroundFilename(name) else { return nil }
        return directory?.appendingPathComponent("Backgrounds", isDirectory: true).appendingPathComponent(name)
    }

    public static func validBackgroundFilename(_ name: String) -> Bool {
        name == (name as NSString).lastPathComponent &&
        UUID(uuidString: (name as NSString).deletingPathExtension) != nil &&
        ["jpg", "heic", "heif", "mov", "mp4", "m4v"].contains((name as NSString).pathExtension)
    }

    public func validate() throws {
        guard (0...5).contains(iconColour), terminalOpacity.isFinite,
              (0...1).contains(terminalOpacity),
              Self.validColour(terminalForeground), Self.validColour(terminalBackground),
              backgroundPreset.map({ ConversationBackgroundPreset(rawValue: $0) != nil }) ?? true,
              (iconImage?.count ?? 0) <= 2 * 1024 * 1024 else {
            throw ComputerError("Invalid computer appearance settings.")
        }
        if let name = backgroundFilename, !Self.validBackgroundFilename(name) {
            throw ComputerError("Invalid computer background filename.")
        }
        if importedBackground == nil {
            guard (backgroundFilename == nil) == (backgroundMediaKind == nil) else {
                throw ComputerError("Computer background media is missing its filename or type.")
            }
        }
    }

    private static func validColour(_ value: String) -> Bool {
        value.count == 6 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }
}
