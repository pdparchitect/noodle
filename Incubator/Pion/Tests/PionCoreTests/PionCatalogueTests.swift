// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleCore
@testable import PionCore
import XCTest

final class PionCatalogueTests: XCTestCase {
    func testPionOffersItsSecurityToolsAndOnlyTheNoodlePresetsThatHelpAnInvestigation() {
        let ids = PionCatalogue.entries.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "an entry is listed twice")
        XCTAssertTrue(ids.allSatisfy { UUID(uuidString: $0) != nil }, "an entry is not identified by a UUID")
        let names = Set(PionCatalogue.entries.map(\.name))
        for security in ["VirusTotal", "Shodan", "Okta Detection", "Okta Containment", "Microsoft Entra ID Detection", "Microsoft Entra ID Containment", "Microsoft Defender XDR Detection", "Microsoft Defender XDR Containment", "CrowdStrike Falcon Detection", "CrowdStrike Falcon Containment", "SentinelOne Detection", "SentinelOne Containment",
                         "Splunk", "Elastic", "Microsoft Sentinel", "Cloudflare Detection", "Cloudflare Containment", "Cloudflare Radar", "Wiz", "AbuseIPDB", "GreyNoise", "CrowdSec CTI", "NVD", "crt.sh", "cve.now", "SecurityContext", "AWS Detection", "AWS Containment", "Microsoft Azure Detection", "Microsoft Azure Containment",
                         "Google Cloud Detection", "Google Cloud Audit", "Google Cloud Containment", "Google Workspace Detection", "Google Workspace Audit", "Google Workspace Containment", "Grafana Cloud", "Self-Hosted Grafana", "Sentry", "Self-Hosted Sentry",
                         "Vercel Detection", "Vercel Containment", "Vercel", "Fastly Detection", "Fastly Audit", "Fastly Containment", "Duo Detection", "Duo Containment", "Hunt.io Detection", "Hunt.io", "GitHub Detection", "GitHub Containment",
                         "Jira", "Confluence", "Linear Audit", "ServiceNow", "Notion Audit", "Jamf Pro Detection", "Jamf Pro Audit", "Self-Hosted Jamf Pro Audit", "Jamf Pro Containment", "Kandji Detection", "Kandji Audit", "Kandji Containment", "Vanta", "Drata",
                         "Datadog Audit", "PagerDuty", "Opsgenie", "1Password", "GitLab", "Self-Managed GitLab", "Bitbucket", "GitGuardian", "Tracebit"] {
            XCTAssertTrue(names.contains(security), security)
        }
        // Noodle's own entries, by their icons' names.
        let fromNoodle = Set(PionCatalogue.entries.filter { entry in ToolCatalog.noodle.contains { $0.id == entry.id } }.map(\.iconName))
        for kept in ["atlassian", "linear", "notion", "axiom", "datadog", "grafana", "sentry", "semgrep", "perplexity", "incident-io"] {
            XCTAssertTrue(fromNoodle.contains(kept), kept)
        }
        for icon in ["gmail", "google-calendar", "google-docs", "google-drive"] {
            let preset = ToolCatalog.noodle.first { $0.iconName == icon }
            XCTAssertTrue(PionCatalogue.entries.contains { $0 == preset }, icon)
        }
        for dropped in ["canva", "stripe", "calendly", "klaviyo", "otter"] {
            XCTAssertFalse(fromNoodle.contains(dropped), dropped)
        }
        let noodle = Set(ToolCatalog.noodle.map(\.id))
        XCTAssertTrue(PionCatalogue.keptFromNoodle.isSubset(of: noodle),
                      "kept presets Noodle no longer has: \(PionCatalogue.keptFromNoodle.subtracting(noodle).sorted())")
        XCTAssertTrue(PionCatalogue.entries.allSatisfy { $0.adapter == nil || PionAdapters.all[$0.adapter!] != nil },
                      "an entry names an adapter Pion does not have")
    }

    /// GitGuardian's MCP server is at one host per region, and Tracebit's at each customer's own tenant; both sign in
    /// in the browser at the address the account's fields make, which only names the service's own hosts.
    func testRegionalAndTenantMCPServersBuildEachAccountsAddress() throws {
        let us = try GitGuardian.preset.makeConnection(name: "GitGuardian", values: ["region": "mcp.gitguardian.com"])
        XCTAssertEqual(us.endpoint.absoluteString, "https://mcp.gitguardian.com/mcp")
        let eu = try GitGuardian.preset.makeConnection(name: "GitGuardian EU", values: ["region": "mcp.eu1.gitguardian.com"])
        XCTAssertEqual(eu.endpoint.absoluteString, "https://mcp.eu1.gitguardian.com/mcp")
        XCTAssertThrowsError(try GitGuardian.preset.makeConnection(name: "Elsewhere", values: ["region": "mcp.example.com"]))

        let tenant = try Tracebit.preset.makeConnection(name: "Tracebit", values: ["tenant": " adhk7eji "])
        XCTAssertEqual(tenant.endpoint.absoluteString, "https://adhk7eji.tracebit.com/mcp")
        for bad in ["", "evil.com/x", "a@b", "acme.tracebit.com:8443"] {
            XCTAssertThrowsError(try Tracebit.preset.makeConnection(name: "Bad", values: ["tenant": bad]), bad)
        }
        for account in [us, eu, tenant] {
            XCTAssertEqual(account.authentication, .oauth, account.name)
            XCTAssertNil(account.adapter, account.name)
        }
    }

    func testSetupShowsOnlyOneBundleIDOrRedirectForTheRunningApp() {
        let id = MCPOAuthConfiguration.applicationBundleIdentifier
        for tool in PionCatalogue.entries {
            let steps = tool.setup.joined(separator: "\n")
            XCTAssertFalse(steps.contains("Pion Dev"), tool.name)
            for step in tool.setup where step.contains("bundle ID") || step.contains(":/oauth2callback") {
                let expected = step.contains("bundle ID") ? id : id + ":/oauth2callback"
                let values = step.components(separatedBy: "`").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
                XCTAssertEqual(values, [expected], tool.name)
            }
        }
    }

    /// Each of Pion's own services that asks for a key or account says how to get one, as Markdown the form can show;
    /// one that asks for nothing, as NVD, has nothing to say.
    func testEveryPionServiceSaysHowToSetItUp() {
        let own = PionCatalogue.entries.filter { $0.adapter != nil }
        XCTAssertFalse(own.isEmpty)
        for tool in own {
            guard tool.needsSetUp else { XCTAssertTrue(tool.setup.isEmpty, tool.id); continue }
            XCTAssertGreaterThanOrEqual(tool.setup.count, 2, "\(tool.id) has no setup steps")
            for step in tool.setup {
                XCTAssertNoThrow(try AttributedString(markdown: step, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)), tool.id)
                XCTAssertFalse(step.contains("  "), "\(tool.id): \(step)")
            }
        }
    }

    /// Each of Pion's services shows its own icon, bundled from the shared folder, not a letter.
    func testEveryPionServiceHasAnIcon() {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../Support/ToolIcons").standardizedFileURL
        for tool in PionCatalogue.entries {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(tool.iconName + ".icon").path),
                          "\(tool.name) has no icon \(tool.iconName).icon")
        }
    }
}
