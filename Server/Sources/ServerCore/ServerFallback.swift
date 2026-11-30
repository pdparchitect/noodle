import Foundation
import HubCore
import NoodleCore
import NoodleRuntime

/// Where a server's bot continues when its own login runs out of usage: its owner's plan's `fallback`, each entry
/// the Hub's login for the harness or profile the file names. The runtime still checks the plan lends each (#456).
enum ServerFallback {
    static func targets(plan name: String, configuration: ServerConfiguration, logins: ServerLogins) throws -> [HarnessFallbackTarget] {
        guard let plan = configuration.plans.first(where: { $0.name == name }) else { return [] }
        return try plan.fallback.map { login in
            HarnessFallbackTarget(provider: login.provider, profile: login.profile == nil ? nil : try logins.login(login.provider, profile: login.profile).id)
        }
    }

    /// Each bot's list, found from its owner's plan as the access records keep it now; none for a bot nobody owns.
    @MainActor static func targets(for agent: AgentRecord, access: HubAccess, configuration: ServerConfiguration,
                                   logins: ServerLogins) -> [HarnessFallbackTarget] {
        guard let owner = access.owner(ofBot: agent.id), let user = access.users.first(where: { $0.id == owner }),
              let plan = access.plans.first(where: { $0.id == user.plan }) else { return [] }
        let name = plan.isDefault ? ServerConfiguration.defaultPlan : plan.name
        return (try? targets(plan: name, configuration: configuration, logins: logins)) ?? []
    }
}
