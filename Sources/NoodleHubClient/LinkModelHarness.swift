// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodleCore

extension LinkModel {
    /// The model as the bot editor shows it, with the efforts the Hub says it offers.
    public var harnessModel: HarnessModel {
        HarnessModel(id: id, displayName: name, description: "",
                     supportedEfforts: efforts.map { HarnessEffort(id: $0.id, description: "") },
                     defaultEffort: defaultEffort ?? "", isDefault: false)
    }
}
