// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import TrustedFiles

extension ServerConfiguration {
    /// Only the configured programs and resource limits belong here, never logins or profiles.
    public func startupCapabilities(sandboxProblem: String?, groups: BotGroups?) -> String {
        let configured = harnesses.sorted { $0.key.rawValue < $1.key.rawValue }
        let versions = ProgramVersion.readAll(configured.map { URL(fileURLWithPath: $0.value) }, service: "noodled")
        let programs = zip(configured, versions).map { harness, version in
            "\(harness.key.rawValue) \(version ?? "unknown")"
        }
        #if os(Linux)
        let isolation = "bubblewrap"
        #elseif os(macOS)
        let isolation = "Seatbelt"
        #else
        let isolation = "restricted token"
        #endif
        let sandbox = "\(isolation) \(sandboxProblem == nil ? "available" : "unavailable")"
        func describe(_ limits: ResourceLimits) -> String {
            var settings = [String]()
            if let memory = limits.memory {
                settings.append("\(memory.bytes(of: ProcessInfo.processInfo.physicalMemory)) bytes")
            }
            if let count = limits.processes { settings.append("\(count) processes") }
            return settings.joined(separator: ", ")
        }
        var settings = limits.map { ["all bots \(describe($0))"] } ?? []
        for plan in plans {
            if let limit = plan.limits { settings.append("\(plan.name) \(describe(limit))") }
        }
        let limitsText = settings.isEmpty ? "none" : settings.joined(separator: ", ")
        let group = groups?.root.path ?? "unavailable"
        return "harnesses \(programs.isEmpty ? "none" : programs.joined(separator: ", ")), sandbox \(sandbox), cgroups \(group), configured limits \(limitsText)"
    }
}
