// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Observation

@MainActor protocol PreviewAnnotationTarget: AnyObject {
    func annotate()
    func startRegion()
}

@MainActor @Observable final class AnnotationCommandsState {
    static let shared = AnnotationCommandsState()
    var enabled = false
    weak var owner: (any PreviewAnnotationTarget)?
    weak var conversationOwner: (any PreviewAnnotationTarget)?
    var conversationEnabled = false
}
