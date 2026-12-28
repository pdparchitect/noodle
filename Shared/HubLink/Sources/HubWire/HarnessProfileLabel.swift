// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

/// The profile line of each harness login in one list, so every row reads alike: once any login in the list is a
/// named profile, each row shows its profile, a harness's own login as Default, the name Noodle's Harness settings
/// give it; while none is, no row shows one.
public enum HarnessProfileLabel {
    /// A harness's own login, beside its named profiles.
    public static let defaultName = "Default"

    /// One label per login, in order. A login that is neither its harness's own nor named, such as a bot's profile
    /// no longer lent, shows none.
    public static func labels(_ logins: [(isOwnLogin: Bool, name: String?)]) -> [String?] {
        guard logins.contains(where: { $0.name != nil }) else { return logins.map { _ in nil } }
        return logins.map { $0.name ?? ($0.isOwnLogin ? defaultName : nil) }
    }
}

extension LinkHarness {
    /// The profile line of each of these harnesses when they are listed together, as `HarnessProfileLabel` gives it.
    public static func profileLabels(_ harnesses: [LinkHarness]) -> [String?] {
        HarnessProfileLabel.labels(harnesses.map { (isOwnLogin: $0.profile == nil, name: $0.profileName) })
    }
}
