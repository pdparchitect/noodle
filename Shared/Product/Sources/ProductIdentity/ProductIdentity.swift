// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The product an app belongs to, for code more than one product shares: what it calls itself, and the
/// identifier its own identifiers derive from, such as log subsystems and folders outside its container.
///
/// An app declares its product in its signed Info.plist or uses its product's Bundle ID prefix.
/// The declared product lets a local instance use a different Bundle ID and data container.
public struct ProductIdentity: Equatable, Hashable, Sendable {
    /// What the product calls itself to people and to its bots.
    public let name: String
    /// The production app's Bundle ID; every app and helper of the product starts with it.
    public let identifier: String

    public init(name: String, identifier: String) {
        self.name = name
        self.identifier = identifier
    }

    public static let noodle = ProductIdentity(name: "Noodle", identifier: "com.pdparchitect.noodle")
    public static let pion = ProductIdentity(name: "Pion", identifier: "com.pdparchitect.pion")
    public static let known: [ProductIdentity] = [.noodle, .pion]

    /// The product a Bundle ID belongs to. Anything else, such as a test runner or a command-line build
    /// without a bundle, is Noodle, as all of this code was before it was shared.
    public static func identify(_ bundleIdentifier: String?, productIdentifier: String? = nil) -> ProductIdentity {
        if let product = known.first(where: { $0.identifier == productIdentifier }) { return product }
        guard let bundleIdentifier else { return .noodle }
        return known.first { bundleIdentifier == $0.identifier || bundleIdentifier.hasPrefix($0.identifier + ".") } ?? .noodle
    }

    /// The product of this process.
    public static let current = identify(Bundle.main.bundleIdentifier,
        productIdentifier: Bundle.main.object(forInfoDictionaryKey: "NoodleProductIdentifier") as? String)

    /// An identifier of this product's own, such as a log subsystem: the product's identifier, then `suffix`.
    public func identifier(_ suffix: String) -> String { identifier + "." + suffix }
}
