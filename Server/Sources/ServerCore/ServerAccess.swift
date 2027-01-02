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

    /// Whose bots would stop once the server starts again with `configuration`, each with their names, as their plan would
    /// then not lend what those run on. It changes nothing.
    static func stopping(with configuration: ServerConfiguration, bots: HubBots, access: HubAccess,
                         profiles: HarnessProfileStore) throws -> [(person: String, bots: [String])] {
        let logins = try profiles.load(), lent = bots.lentBots()
        func after(_ plan: HubPlan) -> HubPlan {
            var changed = plan
            guard let written = configuration.plans.first(where: { matches(plan, $0.name) }) else { return plan }
            changed.harnesses = Set(written.harnesses.map { HubHarness(provider: $0, profile: nil) })
            for (provider, names) in written.profiles {
                // One the Hub has no profile for yet runs no bot either.
                let known = logins.filter { $0.provider == provider && names.contains($0.displayName) }
                changed.harnesses.formUnion(known.map { HubHarness(provider: provider, profile: $0.id) })
            }
            changed.models = [:]
            for harness in changed.harnesses { changed.models[harness] = written.models[harness.provider].map(Set.init) }
            return changed
        }
        return access.users.compactMap { user in
            guard let current = access.plans.first(where: { $0.id == user.plan }), let fallback = access.plans.first(where: \.isDefault) else { return nil }
            // A plan left out of the file goes, and its people are on Default.
            let kept = current.isDefault || configuration.plans.contains { matches(current, $0.name) }
            let stopping = lent.stopping(of: user.id, on: after(kept ? current : fallback)).map(\.displayName)
            return stopping.isEmpty ? nil : (user.name, stopping)
        }
    }

    /// The Default plan answers to its own name whatever it was renamed to on a Hub.
    private static func matches(_ plan: HubPlan, _ name: String) -> Bool {
        plan.name == name || (plan.isDefault && name == ServerConfiguration.defaultPlan)
    }
}
