import Foundation
import HubCore
@testable import ServerCore

extension ServerHub {
    /// Adds someone as noodlectl user add does, people being no longer in the file.
    @MainActor @discardableResult func add(_ name: String, plan: String? = nil, admin: Bool? = nil) throws -> HubUser {
        try HubAdministration(link, as: .hub).add(HubPersonDraft(name: name, plan: plan, isAdmin: admin))
    }
}
