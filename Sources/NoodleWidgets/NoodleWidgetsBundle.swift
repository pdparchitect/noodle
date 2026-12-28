// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import WidgetKit

@main
struct NoodleWidgets: WidgetBundle {
    var body: some Widget {
        BotLauncherWidget()
        BotStatusWidget()
    }
}
