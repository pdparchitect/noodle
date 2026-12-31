// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import PackagePlugin

/// Recheck Git even when only the branch, index or an untracked file changed. A prebuild
/// command uses an installed tool, so it can also run when cross-compiling the product.
@main struct StampBuild: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let package = context.package.directoryURL
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("generated")
        let cache = context.pluginWorkDirectoryURL.appendingPathComponent("modules")
        #if os(Windows)
        let git = (try? context.tool(named: "git.exe").url.path) ?? "C:\\Program Files\\Git\\cmd\\git.exe"
        #else
        let git = (try? context.tool(named: "git").url.path) ?? "/usr/bin/git"
        #endif
        return [.prebuildCommand(displayName: "Stamping the Noodle build",
            executable: try context.tool(named: "swift").url,
            arguments: ["-module-cache-path", cache.path, package.appendingPathComponent("Stamp.swift").path,
                        output.path, git, ProcessInfo.processInfo.environment["GITHUB_SHA"] ?? ""],
            outputFilesDirectory: output)]
    }
}
