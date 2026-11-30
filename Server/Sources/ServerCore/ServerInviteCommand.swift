import Foundation
import HubWire

/// `invite <user> [--qr] [--png <file>]`, as noodlectl and noodled both take it: a link that pairs one device for
/// someone on the server running with its data in `data`. Returns the exit code.
public enum ServerInviteCommand {
    public static func run(_ arguments: [String], data: URL, command: String) -> Int32 {
        var options = arguments
        let drawsCode = options.contains("--qr")
        options.removeAll { $0 == "--qr" }
        var picture: URL?
        if let index = options.firstIndex(of: "--png") {
            guard index + 1 < options.count else {
                FileHandle.standardError.write(Data("--png needs the file to save the QR code in.\n".utf8))
                return 64
            }
            picture = URL(fileURLWithPath: options[index + 1])
            options.removeSubrange(index...index + 1)
        }
        guard options.count == 1, !options[0].hasPrefix("--") else {
            FileHandle.standardError.write(Data("\(command) invite needs the name of a user in the configuration.\n".utf8))
            return 64
        }
        let user = options[0]
        do {
            let link = try ServerControl.invite(user, data: data)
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
            print(error.localizedDescription)
            return 1
        }
    }
}
