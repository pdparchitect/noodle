// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore

/// Tracebit's own MCP server, at each customer's tenant: its canaries, alerts and deception settings. Only a
/// single-tenant instance with MCP turned on has one. Its sign-in server registers no clients but reads Pion's
/// published client details, so there is no key to give.
public enum Tracebit {
    public static let preset = ToolDefinition(
        id: "af904330-b0f5-4eea-8a7b-495b4898d246", name: "Tracebit",
        summary: "Tracebit's own MCP server: canaries, their alerts and deception across cloud, identity and network.",
        defaultInstructions: """
        Use Tracebit to triage canary alerts and look at the deception estate: read alerts and what triggered them, \
        when and from where, and the canaries, canary credentials and perimeter sensors deployed across cloud, \
        identity and network. A triggered canary is strong evidence of access, but check what touched it before \
        calling it an intrusion. Confirm with the champion before classifying an alert or deploying, changing or \
        removing a canary, and never change settings, integrations or users unless asked. Cite the alert or canary \
        and its time, and record what matters as evidence. Use only tools actually offered by this connection and \
        only within the user's request and granted permissions.
        """,
        iconName: "tracebit",
        configuration: .connection(.init(endpointTemplate: "https://{tenant}.tracebit.com/mcp", fields: [tenantField])))

    /// The first part of the tenant's address, as acme in acme.tracebit.com.
    static let tenantField = ToolField(key: "tenant", title: "Tenant", placeholder: "acme", kind: .identifier)
}
