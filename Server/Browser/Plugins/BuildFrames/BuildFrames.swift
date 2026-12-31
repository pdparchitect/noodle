// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import PackagePlugin

/// WPE loads web process extensions from a directory of their own. Ship ours in NBrowserKit's resource bundle.
@main struct BuildFrames: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let source = context.package.directoryURL.appendingPathComponent("Frames.c")
        let script = context.package.directoryURL.appendingPathComponent("build-frames.sh")
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("Frames.so")
        return [.buildCommand(displayName: "Building the WPE frame extension",
                              executable: URL(fileURLWithPath: "/bin/sh"),
                              arguments: [script.path, source.path, output.path],
                              environment: ["PKG_CONFIG_PATH": ProcessInfo.processInfo.environment["PKG_CONFIG_PATH"] ?? ""],
                              inputFiles: [source, script], outputFiles: [output])]
    }
}
