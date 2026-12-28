// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// `noodlectl user invite <name> [--qr] [--png <file>]`: a link that pairs one device for
/// someone on the server answering at `socket`. Returns the exit code.
public enum ServerInviteCommand {
    public static func run(_ arguments: [String], socket: URL, command: String) -> Int32 {
        var options = arguments
        let drawsCode = options.contains("--qr")
        options.removeAll { $0 == "--qr" }
        var picture: URL?
        if let index = options.firstIndex(of: "--png") {
            guard index + 1 < options.count else {
                return AdminCommandLine.fail("--png needs the file to save the QR code in.", code: .invalid)
            }
            picture = URL(fileURLWithPath: options[index + 1])
            options.removeSubrange(index...index + 1)
        }
        guard options.count == 1, !options[0].hasPrefix("--") else {
            return AdminCommandLine.fail("\(command) invite needs the name or ID of someone on the server.", code: .invalid)
        }
        let user = options[0]
        do {
            let link = try ServerControl.invite(user, socket: socket)
            let expires = Date().addingTimeInterval(LinkInvitation.lifetime)
            if AdminCommandLine.json {
                // Whoever has the picture can pair a device, so only the admin may read it.
                if let picture, !FileManager.default.createFile(atPath: picture.path, contents: try InvitationCode(link: link).png(),
                                                                 attributes: [.posixPermissions: 0o600]) {
                    return AdminCommandLine.fail("Could not save the QR code to \(picture.path).", code: .refused)
                }
                AdminCommandLine.answer("", document: Invitation(link: link, expires: expires, picture: picture?.path))
                return 0
            }
            print("Send \(user) this link. It pairs one device and works for \(Int(LinkInvitation.lifetime / 60)) minutes:\n\n\(link)")
            if drawsCode || picture != nil {
                let code = try InvitationCode(link: link)
                if drawsCode { print("\nOr scan this with Noodle on \(user)'s phone:\n\n\(code.terminal)") }
                if let picture {
                    // Whoever has the picture can pair a device, so only the admin may read it.
                    guard FileManager.default.createFile(atPath: picture.path, contents: code.png(), attributes: [.posixPermissions: 0o600]) else {
                        print("Could not save the QR code to \(picture.path).")
                        return 1
                    }
                    print("\nThe QR code is in \(picture.path).")
                }
            }
            return 0
        } catch {
            return AdminCommandLine.fail(error, complain: { print($0) })
        }
    }

    /// What `invite --json` says.
    private struct Invitation: Encodable {
        var link: String
        var expires: Date
        var picture: String?
    }
}
