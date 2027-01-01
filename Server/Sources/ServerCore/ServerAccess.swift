// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import NoodleCore

/// The YAML file is the server's policy: starting makes the Hub's plans and profiles match it. A plan left out is
/// deleted, its people moving to Default as on any Hub. Each profile in the file is one of the Hub's harness
/// profiles, found by name, so its login stays signed in; one left out keeps its login but no plan lends it. People
/// are not in the file: they are live state, managed with noodlectl through `HubAdministration`.
@MainActor public enum ServerAccess {
    public static func apply(_ configuration: ServerConfiguration, to access: HubAccess, profiles: HarnessProfileStore) throws {
        let logins = ServerLogins(configuration: configuration, profiles: profiles)
        var ids: [HarnessProvider: [String: UUID]] = [:]
        for (provider, names) in configuration.profiles.sorted(by: { $0.key.rawValue < $1.key.rawValue })
            where ServerConfiguration.supported.contains(provider) {
            for name in names { ids[provider, default: [:]][name] = try logins.login(provider, profile: name).id }
        }
        access.setOffers(.computers, configuration.computers?.enabled ?? true)
        access.setOffers(.browsers, configuration.browsers?.enabled ?? true)
        access.setOffers(.noodlets, configuration.applets?.enabled ?? true)
        access.setAcceptsNoodlets(configuration.applets?.allowSharing ?? false)
        access.setStreamsNoodlets(configuration.applets?.runsOnHub ?? true)
        for plan in configuration.plans {
            let record = try access.plans.first { matches($0, plan.name) } ?? access.addPlan(named: plan.name)
            var wanted = Set(plan.harnesses.map { HubHarness(provider: $0, profile: nil) })
            for (provider, names) in plan.profiles {
                for name in names {
                    guard let id = ids[provider]?[name] else {
                        throw ServerConfigurationError("plans.\(plan.name).harnesses: \(provider.rawValue)/\(name) is not one of the profiles in harnesses.\(provider.rawValue).")
                    }
                    wanted.insert(HubHarness(provider: provider, profile: id))
                }
            }
            for harness in record.harnesses where !wanted.contains(harness) { access.set(harness, included: false, in: record) }
            for harness in wanted where !record.harnesses.contains(harness) { access.set(harness, included: true, in: record) }
            for harness in wanted {
                access.setModels(plan.models[harness.provider].map(Set.init), for: harness, in: record)
            }
            // The plan's own list where the file gives one; otherwise none, and with the Hub's list off, no fallback.
            access.setFallback(plan.fallback.isEmpty ? nil : try plan.fallback.map { login in
                guard let name = login.profile else { return HubHarness(provider: login.provider, profile: nil) }
                guard let id = ids[login.provider]?[name] else {
                    throw ServerConfigurationError("plans.\(plan.name).fallback: \(login.written) is not one of the profiles in harnesses.\(login.provider.rawValue).")
                }
                return HubHarness(provider: login.provider, profile: id)
            }, in: record)
            access.setTokenLimit(plan.tokens, in: record)
            access.setComputerLimit(plan.computers?.limit, in: record)
            access.setComputerTypes(plan.computers?.types.map(Set.init), in: record)
            access.setBrowserLimit(plan.browsers?.limit, in: record)
            access.setOffers(.computers, plan.computers?.enabled ?? true, in: record)
            access.setOffers(.browsers, plan.browsers?.enabled ?? true, in: record)
            access.setOffers(.noodlets, plan.applets?.enabled ?? true, in: record)
            access.setStreamsNoodlets(plan.applets?.runsOnHub ?? true, in: record)
        }
        for record in access.plans where !record.isDefault && !configuration.plans.contains(where: { matches(record, $0.name) }) {
            access.delete(record)
        }
    }

    /// The Default plan answers to its own name whatever it was renamed to on a Hub.
    private static func matches(_ plan: HubPlan, _ name: String) -> Bool {
        plan.name == name || (plan.isDefault && name == ServerConfiguration.defaultPlan)
    }
}
