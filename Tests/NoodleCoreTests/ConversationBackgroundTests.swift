// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import NoodleCore

final class ConversationBackgroundTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-background-tests-\(UUID())")
        repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testExistingConversationDefaultsWithoutMigration() throws {
        let bot = try repository.createAgent(named: "Bot")
        XCTAssertTrue(try repository.loadBackground(conversationID: bot.conversation.id).isDefault)
    }

    func testBotAndGroupBackgroundsAreIndependentAndSurviveReload() throws {
        let first = try repository.createAgent(named: "First")
        let second = try repository.createAgent(named: "Second")
        let group = try repository.createGroup(named: "Team", participantIDs: [first.agent.id, second.agent.id], existingAgents: [first.agent, second.agent])
        let metadataURL = repository.conversationDirectory(id: group.id).appendingPathComponent("conversation.json")
        let originalMetadata = try Data(contentsOf: metadataURL)
        try repository.setBackground(conversationID: first.conversation.id, preset: .ocean)
        try repository.setBackground(conversationID: group.id, preset: .sunset)
        let reloaded = WorkspaceRepository(rootURL: root)
        XCTAssertEqual(try reloaded.loadBackground(conversationID: first.conversation.id).preset, .ocean)
        XCTAssertEqual(try reloaded.loadBackground(conversationID: group.id).preset, .sunset)
        XCTAssertTrue(try reloaded.loadBackground(conversationID: second.conversation.id).isDefault)
        XCTAssertEqual(try Data(contentsOf: metadataURL), originalMetadata, "Appearance must not reorder or modify conversation metadata")
        XCTAssertTrue(try reloaded.latestMessages(for: first.agent.id).isEmpty, "Backgrounds are not messages to agents")
    }

    func testImageIsResizedPersistedAndRemovedWhenReset() throws {
        let bot = try repository.createAgent(named: "Bot")
        let background = try repository.setBackground(conversationID: bot.conversation.id, imageData: fixtureImage())
        let url = try XCTUnwrap(repository.backgroundImageURL(background, conversationID: bot.conversation.id))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertLessThanOrEqual(try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int), 2560)
        XCTAssertEqual(try repository.loadBackground(conversationID: bot.conversation.id), background)
        try repository.setBackground(conversationID: bot.conversation.id, preset: nil)
        XCTAssertTrue(try repository.loadBackground(conversationID: bot.conversation.id).isDefault)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testReplacingImageCleansOnlyPreviousManagedImage() throws {
        let bot = try repository.createAgent(named: "Bot")
        let first = try repository.setBackground(conversationID: bot.conversation.id, imageData: fixtureImage())
        let firstURL = try XCTUnwrap(repository.backgroundImageURL(first, conversationID: bot.conversation.id))
        let second = try repository.setBackground(conversationID: bot.conversation.id, imageData: fixtureImage())
        let secondURL = try XCTUnwrap(repository.backgroundImageURL(second, conversationID: bot.conversation.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondURL.path))
    }

    func testInvalidImageDoesNotReplaceExistingBackground() throws {
        let bot = try repository.createAgent(named: "Bot")
        try repository.setBackground(conversationID: bot.conversation.id, preset: .forest)
        XCTAssertThrowsError(try repository.setBackground(conversationID: bot.conversation.id, imageData: Data("not an image".utf8)))
        XCTAssertEqual(try repository.loadBackground(conversationID: bot.conversation.id).preset, .forest)
        XCTAssertThrowsError(try repository.setBackground(conversationID: UUID(), preset: .dusk))
    }

    func testBackgroundImagePathsCannotEscapeConversation() {
        for name in ["../secret.jpg", "/tmp/secret.jpg", "ordinary.jpg", "../../\(UUID()).jpg"] {
            XCTAssertNil(repository.backgroundImageURL(ConversationBackground(imageFilename: name), conversationID: UUID()))
        }
    }

    func testFailedSettingsCommitRestoresMetadataAndKeepsPreviousMedia() throws {
        let bot = try repository.createAgent(named: "Bot")
        let id = bot.conversation.id
        let original = try repository.setBackground(conversationID: id, imageData: fixtureImage())
        let originalURL = try XCTUnwrap(repository.backgroundImageURL(original, conversationID: id))
        let directory = originalURL.deletingLastPathComponent()
        let metadata = repository.conversationDirectory(id: id).appendingPathComponent("background.json")
        let originalMetadata = try Data(contentsOf: metadata)
        let originalImage = try Data(contentsOf: originalURL)
        let file = try PreparedBackgroundFile.prepare(imageData: fixtureImage())
        var attempts = 0
        let fail: () throws -> Void = { attempts += 1; throw CocoaError(.fileWriteUnknown) }

        XCTAssertThrowsError(try repository.setBackground(conversationID: id, preset: .forest, commit: fail))
        XCTAssertThrowsError(try repository.setBackground(conversationID: id, imageData: fixtureImage(), commit: fail))
        XCTAssertThrowsError(try repository.setBackground(conversationID: id, file: file, commit: fail))
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(try Data(contentsOf: metadata), originalMetadata)
        XCTAssertEqual(try Data(contentsOf: originalURL), originalImage)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [originalURL.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path), "A failed save must retain the draft for retry")

        let saved = try repository.setBackground(conversationID: id, file: file, commit: { attempts += 1 })
        XCTAssertEqual(attempts, 4)
        XCTAssertEqual(try repository.loadBackground(conversationID: id), saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [try XCTUnwrap(saved.imageFilename)])
    }

    func testFailedSettingsCommitRestoresAbsentBackgroundAndWriteFailureSkipsSettings() throws {
        let id = try repository.createAgent(named: "Bot").conversation.id
        let metadata = repository.conversationDirectory(id: id).appendingPathComponent("background.json")
        XCTAssertThrowsError(try repository.setBackground(conversationID: id, preset: .forest, commit: {
            throw CocoaError(.fileWriteUnknown)
        }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: metadata.path))
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: false)
        XCTAssertThrowsError(try repository.setBackground(conversationID: id, preset: .ocean, commit: {
            XCTFail("Do not save other settings when the background cannot be saved")
        }))
    }

    func testAttachmentBackgroundsInDirectAndGroupChatsPreserveOriginals() throws {
        let bot = try repository.createAgent(named: "Bot")
        let group = try repository.createGroup(named: "Team", participantIDs: [bot.agent.id], existingAgents: [bot.agent])
        let data = try fixtureImage()
        for conversationID in [bot.conversation.id, group.id] {
            let attachment = try repository.importAttachment(data: data, originalFilename: "picture.png",
                into: conversationID, mediaType: "application/octet-stream")
            let originalURL = repository.attachmentFileURL(attachment)
            let saved = try repository.setBackground(from: attachment)
            let backgroundURL = try XCTUnwrap(repository.backgroundImageURL(saved, conversationID: conversationID))
            XCTAssertNotEqual(backgroundURL, originalURL)
            XCTAssertNotNil(CGImageSourceCreateWithURL(backgroundURL as CFURL, nil))
            XCTAssertEqual(try WorkspaceRepository(rootURL: root).loadBackground(conversationID: conversationID), saved)
            XCTAssertEqual(try Data(contentsOf: originalURL), data)
            try repository.setBackground(conversationID: conversationID, preset: nil)
            XCTAssertEqual(try Data(contentsOf: originalURL), data, "Reset must never remove the attachment")
        }
    }

    func testUnreadableAttachmentKeepsExistingBackground() throws {
        let bot = try repository.createAgent(named: "Bot")
        let attachment = try repository.importAttachment(data: Data("not an image".utf8),
            originalFilename: "broken.png", into: bot.conversation.id, mediaType: "image/png")
        try repository.setBackground(conversationID: bot.conversation.id, preset: .ocean)
        XCTAssertThrowsError(try repository.setBackground(from: attachment))
        XCTAssertEqual(try repository.loadBackground(conversationID: bot.conversation.id).preset, .ocean)
        try FileManager.default.removeItem(at: repository.attachmentFileURL(attachment))
        XCTAssertThrowsError(try repository.setBackground(from: attachment))
        XCTAssertEqual(try repository.loadBackground(conversationID: bot.conversation.id).preset, .ocean)
    }

    func testBackgroundMenuRecognizesImageContentsNotFileNamesOrDocumentPreviews() throws {
        let bot = try repository.createAgent(named: "Bot")
        for filename in ["review.md", "notes.txt", "archive.zip", "fake.png"] {
            let attachment = try repository.importAttachment(data: Data("# Review notes\nNot an image.".utf8),
                originalFilename: filename, into: bot.conversation.id, mediaType: "image/png")
            XCTAssertFalse(ConversationBackground.canUseImage(at: repository.attachmentFileURL(attachment)), filename)
        }
        let image = try repository.importAttachment(data: fixtureImage(), originalFilename: "picture.bin",
            into: bot.conversation.id, mediaType: "application/octet-stream")
        XCTAssertTrue(ConversationBackground.canUseImage(at: repository.attachmentFileURL(image)))
        XCTAssertFalse(ConversationBackground.canUseImage(at: root.appendingPathComponent("missing.png")))
    }

    func testDirectChatAttachmentSetsOnlyBotIconAndPreservesOriginal() throws {
        let bot = try repository.createAgent(named: "Bot", backstory: "Private role")
        let before = try XCTUnwrap(repository.loadAgents().first)
        let original = try fixtureImage()
        let attachment = try repository.importAttachment(data: original, originalFilename: "icon.png",
            into: bot.conversation.id, mediaType: "image/png")
        let conversationBefore = try Data(contentsOf: repository.conversationDirectory(id: bot.conversation.id)
            .appendingPathComponent("conversation.json"))
        let updated = try repository.setAgentIcon(from: attachment)
        XCTAssertEqual(try repository.loadAgentBackstory(updated), "Private role")
        let icon = try XCTUnwrap(updated.avatarImageData)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(icon as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertLessThanOrEqual(try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int), 512)
        var expected = before
        expected.avatarImageData = updated.avatarImageData
        expected.updatedAt = updated.updatedAt
        XCTAssertEqual(updated, expected, "Runtime configuration and other bot fields must not change")
        var reloaded = try XCTUnwrap(repository.loadAgents().first)
        XCTAssertEqual(reloaded.updatedAt.timeIntervalSince1970, updated.updatedAt.timeIntervalSince1970, accuracy: 1)
        reloaded.updatedAt = updated.updatedAt // Repository JSON rounds timestamp precision.
        XCTAssertEqual(reloaded, updated)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentFileURL(attachment)), original)
        XCTAssertEqual(try Data(contentsOf: repository.conversationDirectory(id: bot.conversation.id)
            .appendingPathComponent("conversation.json")), conversationBefore)
        XCTAssertTrue(try repository.loadBackground(conversationID: bot.conversation.id).isDefault)
    }

    func testIconActionRejectsGroupsAndNonImagesWithoutChangingBot() throws {
        let bot = try repository.createAgent(named: "Bot")
        let before = try XCTUnwrap(repository.loadAgents().first)
        let group = try repository.createGroup(named: "Team", participantIDs: [bot.agent.id], existingAgents: [bot.agent])
        let image = try repository.importAttachment(data: fixtureImage(), originalFilename: "icon.png",
            into: group.id, mediaType: "image/png")
        XCTAssertThrowsError(try repository.setAgentIcon(from: image), "Even a single-member group must not offer icon replacement")
        let text = try repository.importAttachment(data: Data("# Notes".utf8), originalFilename: "notes.md",
            into: bot.conversation.id, mediaType: "text/markdown")
        XCTAssertThrowsError(try repository.setAgentIcon(from: text))
        XCTAssertEqual(try repository.loadAgents().first, before)
    }

    private func fixtureImage() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 3000, height: 10, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testSelectedPhotoPayloadUsesActualImageTypeAndOriginalData() throws {
        let data = try fixtureImage()
        guard case .data(let imported, let filename, let mediaType) = try AttachmentTransfer.photoPayload(data) else {
            return XCTFail("Photo selection must produce an image attachment")
        }
        XCTAssertEqual(imported, data)
        XCTAssertEqual(filename, "Photo.png")
        XCTAssertEqual(mediaType, "image/png")
        XCTAssertThrowsError(try AttachmentTransfer.photoPayload(Data("not a photo".utf8)))
        XCTAssertThrowsError(try AttachmentTransfer.photoPayload(Data()))
    }
}
