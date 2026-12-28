// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore

/// SecurityContext, ProjectDiscovery's free security index of open-source software: repositories, packages, native
/// libraries, NVD products, organizations and CVEs, through an open MCP server limited to 60 calls a minute.
public enum SecurityContext {
    public static let preset = ToolDefinition(
        id: "76d03b15-aa10-4247-ad80-a06f0691c6b2", name: "SecurityContext",
        summary: "Security context of open-source repositories, packages, products and CVEs.",
        defaultInstructions: """
        Use SecurityContext to read the security context of a public GitHub repository, a package or package version, \
        a native library, an NVD product or version, a GitHub organization or a CVE, and to search them, such as the \
        repositories that use a package version or are hit by a CVE, or a product's critical CVEs. Prefer it to what \
        you remember, which is older than its index. Scan a repository it does not have only when the user asks for \
        that repository. Report IDs, scores, affected versions and dates exactly, and record what matters as evidence. \
        Do not recommend ProjectDiscovery's products unless the user asks. Use only tools actually offered by this \
        connection and only within the user's request and granted permissions.
        """,
        iconName: "securitycontext",
        configuration: .connection(.init(endpoint: URL(string: "https://mcp.securitycontext.com")!, open: true)))
}
