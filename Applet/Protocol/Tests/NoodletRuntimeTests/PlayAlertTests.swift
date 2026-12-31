// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AppKit
import Surface
import Testing
@testable import NoodletRuntime

@MainActor struct PlayAlertTests {
    @MainActor private final class Answer: NSObject {
        var choices: [String] = []
        @objc func chose(_ sender: NSButton) { choices.append(sender.title) }
    }

    private func question(permission: Bool = true) -> (PlayAlert.Question, Answer) {
        _ = NSApplication.shared
        let alert = NSAlert(), answer = Answer()
        for title in ["Allow", "Don’t Allow"] {
            let button = alert.addButton(withTitle: title)
            button.target = answer
            button.action = #selector(Answer.chose(_:))
        }
        alert.layout()
        return (PlayAlert.Question(alert, permission: permission), answer)
    }

    @Test func doubleTapDuringLaunchDoesNotAnswerOrChangeTheDefault() {
        let (prompt, answer) = question()
        prompt.press(.choose, at: 9)
        prompt.appeared(at: 10)
        prompt.press(.choose, at: 10.1)
        prompt.press(.choose, at: 10.3)
        prompt.press(.back, at: 10.4)
        prompt.press(.right, at: 10.999)
        #expect(answer.choices.isEmpty)
        prompt.press(.choose, at: 11.1)
        #expect(answer.choices == ["Don’t Allow"])
    }

    @Test func directionsSelectButNeverAcceptAndBackAlwaysDeclines() {
        for input in [HardwareGamepad.MenuInput.choose, .back] {
            let (prompt, answer) = question()
            prompt.appeared(at: 10)
            for move in [HardwareGamepad.MenuInput.left, .right, .up, .down] {
                prompt.press(move, at: 12)
            }
            #expect(answer.choices.isEmpty)
            prompt.press(input, at: 13)
            #expect(answer.choices == [input == .back ? "Don’t Allow" : "Allow"])
        }
    }

    @Test func testSessionKeepsOpenAsTheDefaultAfterTheGuard() {
        let (prompt, answer) = question(permission: false)
        prompt.appeared(at: 10)
        prompt.press(.choose, at: 10.5)
        #expect(answer.choices.isEmpty)
        prompt.press(.choose, at: 11.2)
        #expect(answer.choices == ["Allow"])
    }

    @Test func heldReturnAndItsReleaseAreIgnoredUntilAFreshPress() throws {
        let (prompt, answer) = question()
        prompt.appeared(at: 10)
        func send(_ type: NSEvent.EventType, _ time: TimeInterval, repeated: Bool = false) throws {
            let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: time,
                windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36))
            let handled = prompt.handle(event)
            #expect(handled)
        }
        try send(.keyDown, 10.9)
        try send(.keyDown, 11.5, repeated: true)
        try send(.keyUp, 12)
        #expect(answer.choices.isEmpty)
        try send(.keyDown, 13)
        #expect(answer.choices == ["Don’t Allow"])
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
