// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ProductIdentity

/// What a Hub writes to the system's log, for whoever looks after it to find what happened and who did it:
/// the unified log on a Mac (Console, `log stream`), and standard error elsewhere, which systemd keeps in the
/// journal. People and devices are named, and a device nobody paired by its public key's fingerprint; tokens,
/// secrets and what anyone says are never written.
public enum HubLog {
    /// People, devices and what they did or were refused, as the activity log keeps it.
    public static let access = ProductLog(.hub, .access)
    /// Devices connecting and leaving, and connections turned away.
    public static let link = ProductLog(.hub, .link)
    /// Bots that cannot run, and why.
    public static let bots = ProductLog(.hub, .bots)
}
