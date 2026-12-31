// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import Testing

struct OpenCodeHomeTests {
    private func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

    @Test func standaloneProfileAndBotKeepDistinctHomes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCode test \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HarnessProfileStore(root: root)
        let profile = try store.create(provider: .openCode, named: "Tests")
        let login = store.loginHome(profile)
        let other = try store.defaultProfile(.openCode)
        let inherited = ["Home": "outside", "userprofile": "outside", "Xdg_Data_Home": "outside",
                         "appdata": "outside", "LocalAppData": "outside", "OpenCode_Config": "outside",
                         "OPENCODE_DATA": "outside", "PATH": "kept"]
        let settings = store.environment(profile, over: inherited)
        #expect(!settings.values.contains("outside"))
        #expect(settings["PATH"] == "kept")
        #expect(settings["USERPROFILE"] == native(login))
        #expect(settings["APPDATA"] == native(login.appendingPathComponent("AppData/Roaming")))
        #expect(settings["LOCALAPPDATA"] == native(login.appendingPathComponent("AppData/Local")))
        let workspace = root.appendingPathComponent("bot/workspace")
        let bot = OpenCodeStorage.environment(workspace: workspace)
        for (key, folder) in ["XDG_CONFIG_HOME": ".config", "XDG_DATA_HOME": ".local/share",
                              "XDG_STATE_HOME": ".local/state", "XDG_CACHE_HOME": ".cache"] {
            #expect(settings[key] == native(login.appendingPathComponent(folder)))
            #expect(settings[key] != store.environment(other)[key])
            #expect(bot[key] == native(workspace.appendingPathComponent(".noodle/home/" + folder)))
        }
        #expect(settings["HOME"] == native(login))
        #expect(bot["HOME"] == native(workspace.appendingPathComponent(".noodle/home")))
        #expect(bot["OPENCODE_CONFIG"] == native(workspace.appendingPathComponent("opencode.json")))
        #expect(bot["OPENCODE_DISABLE_PROJECT_CONFIG"] == "true")
    }
}
