// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ExtensionFoundation
import Foundation
import NoodleCore
import NoodleVisionTools

/// A tool extension is a provider plus this shell. The system starts it on demand
/// in its own sandbox and stops it when idle.
@main
struct VisionToolsExtension: AppExtension {
    var configuration: some AppExtensionConfiguration { VisionToolsConfiguration() }
}

struct VisionToolsConfiguration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        ToolExtensionService(provider: VisionToolProvider()).accept(connection)
    }
}
