// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore

// Noodle Applet's helper, outside its sandbox: it makes, finds and removes noodlets' own apps, and
// answers Applet alone.

private final class Maker: NSObject, NoodletAppMaking {
  /// One at a time, so two never settle on the same name.
  private static let queue = DispatchQueue(label: "noodlet-app-maker")
  private let builder = NoodletAppBuilder(
    // Applet.app/Contents/XPCServices/this.xpc
    blank: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/NoodletApp.app"),
    applications: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications"), home: NSHomeDirectory(),
    locate: { id in
      NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).first {
        !$0.pathComponents.contains(".Trash") && FileManager.default.fileExists(atPath: $0.path)
      }
    },
    discard: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })

  func make(_ request: Data, reply: @escaping @Sendable (String?, String?, String?) -> Void) {
    Self.queue.async { [builder] in
      do {
        let made = try builder.make(JSONDecoder().decode(NoodletAppRequest.self, from: request))
        LSRegisterURL(made.app as CFURL, true)
        reply(made.app.path, made.fingerprint, nil)
      } catch { reply(nil, nil, error.localizedDescription) }
    }
  }

  func has(_ noodlet: String, reply: @escaping @Sendable (Bool) -> Void) {
    Self.queue.async { [builder] in reply(UUID(uuidString: noodlet).map(builder.has) ?? false) }
  }

  func remove(_ noodlet: String, reply: @escaping @Sendable (String?) -> Void) {
    Self.queue.async { [builder] in
      do {
        guard let id = UUID(uuidString: noodlet) else { throw AppletError("This is not a noodlet.") }
        try builder.remove(id)
        reply(nil)
      } catch { reply(error.localizedDescription) }
    }
  }
}

private final class Delegate: NSObject, NSXPCListenerDelegate {
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    guard connection.effectiveUserIdentifier == getuid(), let identity = AppletBuildIdentity.processIdentity,
      let team = Bundle.main.object(forInfoDictionaryKey: "NoodleSigningTeam") as? String, !team.isEmpty
    else { return false }
    connection.setCodeSigningRequirement(AppletBuildIdentity.requirement(for: identity.providerID, team: team))
    connection.exportedInterface = NSXPCInterface(with: NoodletAppMaking.self)
    connection.exportedObject = Maker()
    connection.resume()
    return true
  }
}

private let delegate = Delegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
