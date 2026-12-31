// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AppKit
import Surface
import Testing
@testable import NoodletRuntime

@MainActor struct PlayAlertTests {
    private final class Answer: NSObject {
        var choices: [String] = []
        @objc func chose(_ sender: NSButton) { choices.append(sender.title) }
    }

    @Test func directionsNeverAcceptAQuestion() {
        _ = NSApplication.shared
        let question = NSAlert(), answer = Answer()
        for title in ["Allow", "Don’t Allow"] {
            let button = question.addButton(withTitle: title)
            button.target = answer
            button.action = #selector(Answer.chose(_:))
        }
        for input in [HardwareGamepad.MenuInput.left, .right, .up, .down] {
            PlayAlert.answer(input, in: question)
        }
        #expect(answer.choices.isEmpty)
        PlayAlert.answer(.back, in: question)
        #expect(answer.choices == ["Don’t Allow"])
        PlayAlert.answer(.choose, in: question)
        #expect(answer.choices == ["Don’t Allow", "Allow"])
    }

    @Test func cancelledLaunchNeverAsksOrAccepts() async {
        _ = NSApplication.shared
        let launch = Task { @MainActor in await PlayAlert.ask(NSAlert()) }
        launch.cancel()
        let allowed = await launch.value
        #expect(!allowed)
    }
}
#endif
