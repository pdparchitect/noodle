// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleCore
import NoodleToolConnections

/// The services Pion offers in Settings › Tools › Add Tools: its own security services, which its adapters answer,
/// the open security MCP servers that need no account, and the few of Noodle's presets that help an investigation.
public enum PionCatalogue {
    static let redirectURI = "`\(MCPOAuthConfiguration.accountRedirectURI())`"

    /// Noodle's presets kept: tickets and notes, Google Workspace, incidents, observability, code security and search, and web research. Grafana's and
    /// Sentry's MCP servers sit beside Pion's own read-only Grafana and Sentry, which also reach self-hosted ones.
    static let keptFromNoodle: Set<String> = [
        "e1cce3a2-3e55-4949-ad25-950a70fe3599", // atlassian
        "ec956078-71a2-4599-83d6-b9e5ef43ad9c", // linear
        "21bd7ea0-d479-4f46-a705-bd4046a3dfec", // notion
        "e0a407a2-a551-490a-a1b2-eed96f1190a7", // axiom
        "7f412e92-4f67-44ff-87c1-3831ebd975bb", // datadog
        "bc9a1647-6988-4051-b29c-035ba2bcdd5e", // grafana
        "2a6427cb-2fc5-4774-b077-2b2a4abc6308", // sentry
        "c70b0318-fb98-4d9e-9c20-1708555045e1", // honeycomb
        "5e03e2f7-7e7c-4c8c-bb6e-d6de0ed4b506", // incident-io
        "2d121438-4335-4ac7-9705-b9a87b3c2312", // semgrep
        "c0a4eff4-ac47-4b92-8fa2-209f9f304812", // socket
        "c754d63b-ae5d-4ef5-933e-a9ceae0a5465", // sourcegraph
        "c9d74b1c-1e1c-4da2-91c7-0e7b625c6f51", // cloudflare
        "c9b4449d-5c40-4e71-8b3f-7d65f31f3f75", // exa
        "e2957e02-d584-4703-90f2-3d8528604a2c", // perplexity
        "05a1388d-8b94-493d-9bdb-21c0dbdee9dd", // tavily
        "13c81353-d291-448c-83a4-0cc71bd67b05", // parallelai-search
        "53ca3d88-e89b-4e77-8996-26506a836c03", // gmail
        "c3559334-2a72-496e-8821-e3dc02110264", // google-calendar
        "46de8e99-1594-4ae6-acf0-46b00a903ed6", // google-docs
        "f2969f64-d693-4010-bfce-a9bbeb3017ef", // google-drive
    ]

    /// The boards Pion watches on MCP servers, by the catalogue entry their connections are made from.
    public static let triggers: [String: MCPTrigger] = [CVENow.preset.id: CVENow.trigger]

    public static let entries: [ToolDefinition] = [
        VirusTotal.preset, Shodan.preset, Okta.preset, Okta.containment, Entra.preset, Entra.containment, Defender.preset, Defender.containment, CrowdStrike.preset, CrowdStrike.containment, SentinelOne.preset, SentinelOne.containment,
        Splunk.preset, Elastic.preset, Sentinel.preset, Cloudflare.preset, Cloudflare.containment, Cloudflare.radar, Wiz.preset, GitHub.preset, GitHub.audit, GitHub.containment, AbuseIPDB.preset,
        URLScan.preset, GreyNoise.preset, CrowdSec.cti, OTX.preset, NVD.preset, CrtSh.preset, DNS.preset, CVENow.preset, SecurityContext.preset, HaveIBeenPwned.preset, AWS.preset, AWS.containment, GoogleCloud.preset, GoogleCloud.audit, Azure.preset, Azure.containment, GoogleWorkspace.preset, GoogleWorkspace.audit, GoogleWorkspace.containment,
        Proofpoint.preset, SumoLogic.preset, Tenable.preset, Censys.preset, Grafana.cloud, Grafana.server, Sentry.cloud, Sentry.server,
        GoogleCloud.containment, Vercel.preset, Vercel.containment, Vercel.mcp, Fastly.preset, Fastly.audit, Fastly.containment,
        Duo.preset, Duo.containment,
        HuntIO.preset, HuntIO.mcp, GitGuardian.preset, Tracebit.preset,
        Jira.preset, Confluence.preset, Linear.preset, ServiceNow.preset, Notion.preset, Jamf.detection, Jamf.cloud, Jamf.server, Jamf.containment, Kandji.preset, Kandji.audit, Kandji.containment,
        Vanta.preset, Drata.preset, Datadog.preset, PagerDuty.preset, Opsgenie.preset, OnePassword.preset,
        GitLab.cloud, GitLab.server, Bitbucket.preset,
    ] + ToolCatalog.noodle.filter { keptFromNoodle.contains($0.id) }
}
