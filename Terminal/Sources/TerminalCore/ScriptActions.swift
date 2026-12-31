// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink

extension Script {
    func body(stdin: () throws -> Data?) throws -> String {
        let value: String
        if let text, text != "-" { value = text }
        else if text == nil, !files.isEmpty { value = "" }
        else if let data = try stdin() {
            guard let decoded = String(data: data, encoding: .utf8) else { throw ScriptFailure.usage("Supply UTF-8 text.") }
            value = decoded
        } else { value = "" }
        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
        guard !files.isEmpty else { throw ScriptFailure.usage("Supply text, pipe it on stdin or use --attach FILE.") }
        return "Sent \(files.count) attachment\(files.count == 1 ? "" : "s")"
    }

    func attachmentURLs() throws -> [URL] {
        try files.map { path in
            let url = URL(fileURLWithPath: path, isDirectory: false)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  FileManager.default.isReadableFile(atPath: url.path) else {
                throw ScriptFailure.usage("Choose a readable regular file for --attach: \(path)")
            }
            return url
        }
    }
}

extension HubScript {
    private struct Sent: Encodable {
        let id: UUID
        let conversationID: UUID
        let attachmentIDs: [UUID]
    }

    func send(to thread: HubThread, inputIsTerminal: Bool) async throws {
        if inputIsTerminal, script.text == "-" { throw ScriptFailure.usage("Pipe UTF-8 text when using -.") }
        let text = try script.body { inputIsTerminal ? nil : try FileHandle.standardInput.readToEnd() }
        let files = try script.attachmentURLs().map { url in
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return (url, LinkAttachment(id: UUID(), filename: url.lastPathComponent, mediaType: HubChats.mediaType(of: url),
                                        byteCount: size, pixelSize: LinkPixelSize(pictureAt: url)))
        }
        let conversation = thread.conversationID
        for (url, attachment) in files { try await pairing.upload(url, as: attachment, to: conversation) }
        // The chat outbox retries automatically. A script submits exactly once, and can check this ID
        // against history if the connection breaks after the Hub receives the message.
        let request = LinkOutgoingMessage(conversationID: conversation, id: UUID(), body: text, attachmentIDs: files.map(\.1.id))
        let response: LinkResponse
        let uncertain = ScriptFailure.unreachable("Delivery of \(request.id) is uncertain. Check messages before sending again.")
        do { response = try await pairing.request(.send(request)) }
        catch let error as LinkError where !error.isUnreachable {
            throw ScriptFailure.refused("\(error.message) Check message \(request.id) before sending again.")
        } catch { throw uncertain }
        guard case .message(let message) = response, message.id == request.id, message.conversationID == conversation else {
            throw uncertain
        }
        let result = Sent(id: message.id, conversationID: conversation, attachmentIDs: request.attachmentIDs)
        try output.write(result, lines: ["Sent \(message.id) to \(conversation)"])
    }

    func kick(_ bot: LinkBot) async throws {
        if try await HubChats(pairing: pairing).kick(bot) != nil {
            throw ScriptFailure.refused("Kick requires confirmation. Run noodle interactively and use /kick.")
        }
        try output.write(["botID": bot.id], lines: ["Kicked \(bot.id)  \(bot.draft.name)"])
    }
}
