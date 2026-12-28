// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import PionCore
import XCTest

/// Agents never see the guides, so what a service cannot show is in the tool's own instructions, or an agent takes what
/// the tool could not see for nothing being there.
final class ToolCaveatTests: XCTestCase {
    func testEachToolsInstructionsSayWhatItCannotShow() throws {
        let said: [(tool: String, words: [String])] = [
            ("Google Workspace Detection", ["180 days", "Alert Center"]),
            ("Google Workspace Audit", ["only policies this admin may read", "app passwords", "laptops", "Alert Center"]),
            ("Google Cloud Detection", ["off by default", "20 IAM analyses"]),
            ("Google Cloud Audit", ["Data Access", "20 IAM analyses", "90 days", "Premium", "never used"]),
            ("AWS Detection", ["objects read from S3", "identity-center-assignments too", "four hours"]),
            ("Microsoft Azure Detection", ["not its members", "Log Analytics workspace"]),
            ("Cloudflare Detection", ["sampled", "whole account"]),
            ("Vercel Detection", ["Runtime logs", "50 projects"]),
            ("Fastly Detection", ["no request logs", "365 days", "has bought"]), ("Fastly Audit", ["last sign-in", "SSO", "one version"]),
            ("Fastly Containment", ["never changes VCL", "cannot be undone", "cannot lock a user"]),
            ("Duo Detection", ["Premier and Advantage", "Trust Monitor"]),
            ("Okta Detection", ["which apps", "first 100"]),
            ("Microsoft Entra ID Detection", ["seven days", "object ID"]),
            ("Microsoft Defender XDR Detection", ["180 days", "first 100 rows"]),
            ("CrowdStrike Falcon Detection", ["10,000", "90 days"]),
            ("SentinelOne Detection", ["outside the token's scope"]),
            ("Wiz", ["says when more match"]),
            ("Splunk", ["may not search", "use stats count"]),
            ("Elastic", ["may read", "1,000"]),
            ("Sumo Logic", ["search filter", "first 100"]),
            ("Tenable", ["may not see", "first asset"]),
            ("Grafana Cloud", ["silenced", "read-only"]), ("Self-Hosted Grafana", ["silenced"]),
            ("Sentry", ["latest event", "when more match"]),
            ("Datadog Audit", ["2,000", "notification rules"]),
            ("PagerDuty", ["100"]), ("Opsgenie", ["last sign-in"]),
            ("Jamf Pro Detection", ["2,000", "last inventory", "/Applications", "not collect", "malware"]), ("Jamf Pro Audit", ["2,000", "last inventory", "unknown"]),
            ("Jamf Pro Containment", ["what is in memory", "PIN", "supervised", "network", "never report a sent command as done", "macOS 11.5"]),
            ("1Password", ["28 October 2026", "20,000"]),
            ("GitLab", ["archived", "UTC"]), ("Bitbucket", ["Premium", "withdrawn"]),
            ("Jira", ["custom field", "import"]), ("Confluence", ["parent page"]), ("Linear Audit", ["audit log"]), ("Notion Audit", ["version history"]),
            ("ServiceNow", ["last changed"]), ("Vanta", ["1,000 people"]), ("Drata", ["every page"]),
            ("GreyNoise", ["50 lookups a week"]), ("Censys", ["100 a month"]), ("VirusTotal", ["goes to VirusTotal"]), ("Shodan", ["goes to Shodan"]),
            ("AbuseIPDB", ["goes to AbuseIPDB"]), ("CrowdSec CTI", ["goes to CrowdSec"]), ("AlienVault OTX", ["goes to AlienVault"]), ("urlscan.io", ["goes to urlscan.io"]),
            ("Hunt.io Detection", ["goes to Hunt.io"]), ("Have I Been Pwned", ["goes to Have I Been Pwned"]),
        ]
        for (name, words) in said {
            guard let tool = PionCatalogue.entries.first(where: { $0.name == name }) else { XCTFail("no tool named \(name)"); continue }
            let caveats = tool.defaultInstructions.components(separatedBy: "\n## Caveats\n")
            XCTAssertEqual(caveats.count, 2, "\(name) has one Caveats section")
            for word in words { XCTAssertTrue(caveats.last?.contains(word) == true && caveats.count == 2, "\(name): \(word)") }
        }
    }
}
