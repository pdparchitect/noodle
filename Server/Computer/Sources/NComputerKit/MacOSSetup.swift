// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerContainers
import ComputerCore
import Foundation

/// A screen that setup can press keys on, as QEMU's monitor presses them: chords with modifiers too, which a person's
/// live view does not send.
@MainActor protocol SetupScreen: AnyObject {
    func capture() async throws -> DesktopSurfaceConnection.Frame?
    func send(_ events: [QEMUScreen.Event]) async throws
}

/// macOS's Setup Assistant, gone through with nobody at the screen, as a person would: each step waits until its screen
/// shows, known by a fingerprint of part of it, then clicks and types. It then opens Terminal and runs the setup
/// script, which puts Noodle's agent in place, lets the agent on the local network when macOS asks, and gives it Full Disk
/// Access.
///
/// The steps are recorded by hand for one macOS build, the one MacOSRelease pins, on its 1920x1080 screen; a screen
/// that does not come stops setup, naming the step, rather than clicking at whatever shows.
/// TODO: Record the steps again for each new macOS release, on an Apple silicon Mac running Linux: no CI machine runs
/// these virtual machines. The recording's tools were a screenshot, a fingerprint of a region and these actions.
/// TODO: Siri's screen showed once, in a machine that had a sound card; ncomputerd gives none and it has not shown
/// since. Record it as a step that may be skipped if it ever does.
struct MacOSSetup {
    struct Region: Equatable, Sendable {
        var x, y, width, height: Int
    }

    enum Action: Equatable, Sendable {
        case click(Int, Int)
        case type(String)
        /// Keys pressed together, by QEMU's names for them.
        case keys([String])
        /// The account's password, typed.
        case password
        /// The command that fetches and runs the setup script, typed.
        case command
        case wait(Double)
    }

    struct Step: Sendable {
        /// The screen's title, as the person looking after the machine is told it.
        let name: String
        let region: Region
        let fingerprint: [UInt8]
        let actions: [Action]
        let within: Duration
        /// Done once even if its screen stays, as a step that types: done again, it would type twice.
        let once: Bool
        /// Never left out: setup waits for its screen even when a later one shows.
        let required: Bool

        init(_ name: String, _ region: Region, _ fingerprint: [UInt8], _ actions: [Action], within: Duration = .seconds(120),
             once: Bool = false, required: Bool = false) {
            self.name = name; self.region = region; self.fingerprint = fingerprint; self.actions = actions; self.within = within
            self.once = once; self.required = required
        }

        init(_ name: String, _ region: Region, _ base64: String, _ actions: [Action], within: Duration = .seconds(120),
             once: Bool = false, required: Bool = false) {
            self.init(name, region, [UInt8](Data(base64Encoded: base64) ?? Data()), actions, within: within, once: once, required: required)
        }
    }

    let steps: [Step]
    /// Pauses are this many times as long; 0 in tests. How long a screen may take to come is not scaled.
    var timeScale: Double = 1

    /// How far a screen's fingerprint may be from a step's, on average, of 255: the pointer and a clock's seconds move.
    static let tolerance = 6.0

    // MARK: The fingerprint

    static let columns = 32, rows = 8

    /// `region` of `frame`, BGRX, as 32 by 8 grey cells, each the mean of every other pixel of every other row in it:
    /// the fingerprint the steps were recorded with, to the byte.
    static func fingerprint(of frame: DesktopSurfaceConnection.Frame, in region: Region) -> [UInt8] {
        var cells: [UInt8] = []
        cells.reserveCapacity(columns * rows)
        frame.pixels.withUnsafeBufferPointer { pixels in
            for row in 0..<rows {
                for column in 0..<columns {
                    var total = 0, count = 0
                    var y = region.y + row * region.height / rows
                    while y < region.y + (row + 1) * region.height / rows {
                        var x = region.x + column * region.width / columns
                        while x < region.x + (column + 1) * region.width / columns {
                            if x < frame.width, y < frame.height {
                                let at = (y * frame.width + x) * 4
                                total += (Int(pixels[at + 2]) * 3 + Int(pixels[at + 1]) * 6 + Int(pixels[at])) / 10
                            }
                            count += 1
                            x += 2
                        }
                        y += 2
                    }
                    cells.append(UInt8(total / max(count, 1)))
                }
            }
        }
        return cells
    }

    static func distance(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        return Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }

    // MARK: Going through it

    /// How many times a step is done while its screen stays, and how long its screen may stay after each before it is
    /// done again: longer than macOS takes over any of them, as making the account.
    static let attempts = 3
    static let staying: Duration = .seconds(40)
    /// How many of the steps after the one awaited are looked for too.
    static let ahead = 2

    /// Goes through the steps on `screen`, saying each as it starts. It acts on whichever of the next steps' screens
    /// shows, so a screen macOS leaves out, or that a click too many went past, is left out too, unless its step is
    /// required; and it does a step again when its screen stays, as when a click came before the screen was ready.
    @MainActor func run(on screen: some SetupScreen, password: String, command: String,
                        progress: @MainActor (String) -> Void) async throws {
        var size = (width: 1920, height: 1080)
        func look() async throws -> DesktopSurfaceConnection.Frame? {
            let frame = try await screen.capture()
            if let frame { size = (frame.width, frame.height) }
            return frame
        }
        func shows(_ step: Step, on frame: DesktopSurfaceConnection.Frame?) -> Bool {
            guard let frame else { return false }
            return Self.distance(Self.fingerprint(of: frame, in: step.region), step.fingerprint) <= Self.tolerance
        }
        /// The step done last, while its screen stays, with how many times it was done and since when it stays.
        var done: (index: Int, attempts: Int, since: ContinuousClock.Instant)?
        /// Does the step done last again when its screen stayed long enough; forgets it once its screen goes.
        func again(on frame: DesktopSurfaceConnection.Frame?) async throws {
            guard let last = done else { return }
            let step = steps[last.index]
            guard shows(step, on: frame) else { done = nil; return }
            guard !step.once, last.attempts < Self.attempts, ContinuousClock.now - last.since >= Self.staying * timeScale else { return }
            print("ncomputerd: macOS's setup does \(step.name) again, as its screen stayed")
            try await act(step, on: screen, size: size, password: password, command: command)
            done = (last.index, last.attempts + 1, .now)
        }

        var index = 0
        while index < steps.count {
            // The next steps looked for: this one and a few after it, up to the first that must be done.
            var looked = [index]
            while looked.count <= Self.ahead, !steps[looked.last!].required, looked.last! + 1 < steps.count { looked.append(looked.last! + 1) }
            let deadline = ContinuousClock.now + steps[index].within
            var found: Int?
            while found == nil {
                let frame = try await look()
                if let shown = looked.first(where: { shows(steps[$0], on: frame) }) {
                    // Settled: shown on two looks a second apart, not caught as it slides in.
                    try await pause(1)
                    if shows(steps[shown], on: try await look()) { found = shown; break }
                }
                try await again(on: frame)
                guard ContinuousClock.now < deadline else {
                    throw ComputerError("Setup Assistant did not show \(steps[index].name); macOS could not be set up.")
                }
                try await pause(1)
            }
            guard let found else { break }
            progress("Setting up macOS: \(steps[found].name)")
            try await act(steps[found], on: screen, size: size, password: password, command: command)
            done = (found, 1, .now)
            index = found + 1
        }
        // The last step too is done again while its screen stays, for as long as it may be.
        let until = ContinuousClock.now + Self.staying * timeScale * Double(Self.attempts)
        while done != nil {
            try await again(on: try await look())
            guard ContinuousClock.now < until, done != nil else { break }
            try await pause(1)
        }
    }

    @MainActor private func act(_ step: Step, on screen: some SetupScreen, size: (width: Int, height: Int), password: String, command: String) async throws {
            for action in step.actions {
                switch action {
                case .click(let x, let y):
                    let at: [QEMUScreen.Event] = [.abs("x", x * 32767 / max(size.width, 1)), .abs("y", y * 32767 / max(size.height, 1))]
                    try await screen.send(at)
                    try await pause(0.15)
                    try await screen.send([.button("left", down: true)])
                    try await pause(0.1)
                    try await screen.send([.button("left", down: false)])
                case .type(let text): try await type(text, on: screen)
                case .password: try await type(password, on: screen)
                case .command: try await type(command, on: screen)
                case .keys(let keys):
                    try await screen.send(keys.map { .key($0, down: true) } + keys.reversed().map { .key($0, down: false) })
                case .wait(let seconds): try await pause(seconds)
                }
                try await pause(0.5)
            }
    }

    /// Types `text` a key at a time, on the US keyboard macOS was set up with.
    @MainActor private func type(_ text: String, on screen: some SetupScreen) async throws {
        for press in QEMUScreen.events(for: .text(text), width: 1, height: 1) {
            try await screen.send(press)
            try await pause(0.03)
        }
    }

    private func pause(_ seconds: Double) async throws {
        guard timeScale > 0 else { return }
        try await Task.sleep(for: .seconds(seconds * timeScale))
    }
}

extension QEMUScreen: SetupScreen {
    /// Sends `events` at once through the monitor.
    func send(_ events: [Event]) async throws {
        try await QEMUMonitor.execute(monitor, try JSONSerialization.data(withJSONObject: [
            "execute": "input-send-event",
            "arguments": ["events": try JSONSerialization.jsonObject(with: JSONEncoder().encode(events))],
        ]))
    }
}

extension MacOSSetup {
    /// Setup Assistant for macOS 27.3.1 (26C91), as MacOSRelease.current installs it: the account `agent`, no Apple
    /// Account, Location Services, analytics, Screen Time or FileVault; then Terminal from Finder's Utilities, since
    /// Spotlight finds nothing while it indexes a new Mac, the setup script, the agent allowed on the local network,
    /// which macOS asks once the agent first reaches ncomputerd, and given Full Disk Access in System Settings. The
    /// copies of the base never see any of it.
    static let steps: [Step] = [
        Step("Hello", Region(x: 1300, y: 150, width: 400, height: 350),
             "bWxra2ppaWhoZURSU1RLRlxdXFpZV1ZVVFJRUE9OTUxycXBwb25ubW1lRT5HRUNIX2BgXF1cW1lYV1ZVU1JRUHd2dnV0c3NybW1BRUxKQ0FiY2RfYl5fXl1cW1pZWFdTfXx7e3p5eXVxdUBNZ2JKP2lpamJiYWRiS1ZfVlFMRjyCgoGAgIB+d3t7PzlHRDA/b25vaWReWl8yOzo2MTIqK4iJh4eGhXuBgHtAWnx2SkNcT0o6MykncDYqJjc8PDw3bm9ujoyDhoFvYDM+Oy4oJzdBS1VdZm91ODU2LzIzKydgX1hpXU5KTFJdNjhaWzxBhoWDgX9/fnc9NiAtPkg9Gw==",
             [.click(960, 962), .wait(6)], within: .seconds(900)),
        Step("Language", Region(x: 800, y: 320, width: 320, height: 140),
             "////////////////0aaWoJyXps3///////////////////////////////+S1JW8sZXUl/j//////////////////////////////6P6m76znPqo/P//////////////////////////////6qORn5iPoeX///////////////////////////////////jl5Pf////////////////////////////////6/////////////////////////////////////////6nGl7uOoLuPm52Zp//////////////////////////////+//Ld/v7+2/T9/////////////w==",
             [.click(1324, 810)], within: .seconds(120)),
        Step("Select Your Country or Region", Region(x: 730, y: 300, width: 460, height: 150),
             "//Xa29/////////////////////////////////////pvvHa39H//////////////////////////////////8rwy9Le0f//////////////////////////////////397g09jJ////////////////////////////////////4M+5zff/////////////////////////////////////////////////////////////////////////////0MK8wNW80s3BwMfVu8jEscHq//////////////////////////////////j////0/////////////////////w==",
             [.type("United States"), .wait(2), .click(1276, 802)], within: .seconds(120), once: true),
        Step("Transfer Your Data to This Mac", Region(x: 730, y: 300, width: 460, height: 150),
             "///U///////////////////////////////////////Ti6qKj+z//////////////////////////////////6Vot45in9P/////////////////////////////////oVdeWFeOt//////////////////////////////////mmH19f3O2///////////////////////////////////4vrq6vvX/////////////////////////////////8vv/+P/6+f/z//38+PT5+fn////////////////////kyre+uN7Dwc7CvsbfxrXOt9v//////////////////w==",
             [.click(744, 712), .wait(1), .click(1276, 802)], within: .seconds(120)),
        Step("Written and Spoken Languages", Region(x: 730, y: 300, width: 460, height: 150),
             "//ra2/r////////////////////////////////////kvaqzu+b//////////////////////////////////7u3v8u2wv//////////////////////////////////x7+1w73N///////////////////////////////////2wJGZv/f/////////////////////////////////////////////////////////////////////////////9/f3/v//+/b/+v/9+//////////////////////////XubzG1cOv08O6vdjExLS+rbz//////////////////w==",
             [.click(1276, 802)], within: .seconds(120)),
        Step("Accessibility", Region(x: 730, y: 300, width: 460, height: 150),
             "//ra2/r////////////////////////////////////g1eLo1uP//////////////////////////////////8Lwqa7vyP//////////////////////////////////vvzGwvzF///////////////////////////////////2w8HBw/f/////////////////////////////////////////////////////////////////////////////+P////f19f/////////////////////////////////Xy7vDurO42P///////////////////////////////w==",
             [.click(1276, 802)], within: .seconds(120)),
        Step("Data & Privacy", Region(x: 730, y: 300, width: 460, height: 150),
             "/+X0//vx////////////////////////////////////gbz/4cD//////////////////////////////////+OG3//0wu3/////////////////////////////////plOAvL6lzP/////////////////////////////////Tpt//8tDl////////////////////////////////////////////////////////////////////////////07y6x9nHxcfU///////////////////////////////u4+zl6erk5eDv5uPq6/Hl5ePn5O3u7Ojv5fHl8Ojt/w==",
             [.click(1276, 802)], within: .seconds(120)),
        Step("Create a Mac Account", Region(x: 730, y: 295, width: 500, height: 70),
             "///////////////////////////////////////////a2Nje7s3e3+fg493//////////////////////////8eolJ25lpW6mZmcuP//////////////////////////7/v///////v////+/P////f7///7/vz/+/7++f/////mzuPS19jY3ODozs3W0c/k2tfi1cre4dbg3eHa6f////jr7efn6uvq6e7s5+/u7vDx6+/n5vDw3vLx7+/z////7uL1///////////////////////////////////////q2/T//////////////////////////////////////w==",
             [.click(956, 498), .wait(1), .type("Agent"), .wait(1), .click(844, 600), .wait(1), .password, .wait(1), .click(1072, 600), .wait(1), .password, .wait(1), .click(1276, 802)], within: .seconds(120), once: true, required: true),
        Step("Sign In to Your Apple Account", Region(x: 730, y: 415, width: 460, height: 60),
             "///////////////////////////////////////////j8f/1+fnn///t//Ds////9////////////////////7SGeZKPooV2wFRtXKGFfmpb9v//////////////////zaezzsTQ1LLdp5yz3LCtsLv3///////////////////t9//6+f//+un2+vTz//T/6vn////3+/n/9P/4/////+nG3tXV49LS5MbP5snUx87hxcXwvtzNzNPYyMjz////8un49vPx7/Py8Ovz8PLu7PLt8vPu8vDz8/bh8P3////38PHv9P///////////////////////////////////w==",
             [.click(668, 802), .wait(3), .click(668, 856), .wait(4), .click(1018, 642)], within: .seconds(180)),
        Step("Terms and Conditions", Region(x: 730, y: 295, width: 500, height: 70),
             "///////////////////////////////////////////d293t2tnV2tDR2uv//////////////////////////+ean7qFobKLkKWcsf///////////////////////////P///v77/P/6///7+//////+//z////29v/6///////l1dbS1Ore2eDg4NLP6dvX4Mrl097Y0tbc2dTK0P////Xl6e7t9Onx8Ozo7+Xx5u7l5vHx8evl7e/p7Ojt////8+fm5OPn7u3k7Ozw5eXl7ezm7Orr5vXm6//////////m3+Pe2+Lj5uTi5ebb1eTs7eTc6+bm697o/////////w==",
             [.click(1276, 802), .wait(4), .click(1018, 614)], within: .seconds(120), required: true),
        Step("Age Range", Region(x: 730, y: 300, width: 460, height: 150),
             "////////7dn////////////////////////////////+7f/z3v/Nrfj///////////////////////////////Pi98K433FvwP//////////////////////////////8Nn1ycPpmYbg///////////////////////////////73f/dzv+1lP////////////////////////////////76//r5//bz////////////////////////////////+P/89P/////////////////////////////////////XtMW1vrbh/////////////////////////////////w==",
             [.click(958, 714)], within: .seconds(120)),
        Step("Choose Your Look", Region(x: 730, y: 295, width: 500, height: 70),
             "///////////////////////////////////////////a0t7k5Nbh597f/////////////////////////////8eqmpLFo5u4mbH/////////////////////////////9vz//v///////////P//+//+/PT+/P/////////////h0tLi19fZz9DW19rX38ne0+LO4dTd7c3g3f////////Du6PDr4+Xq5uns6evv6vLr7+zv6+r06uvk////////7ero5/jp6ubh7ev04+vp4uvp4e7r7Onh7+rv7vb////r4+Hg7N3n1t/c3ufa4efW4+bf1+Xn4d/v4OPc6////w==",
             [.click(1276, 802)], within: .seconds(120)),
        Step("Enable Location Services", Region(x: 730, y: 300, width: 460, height: 150),
             "//////v3////////////////////////////////////+9vZxOX//////////////////////////////////8WtyfzF///////////////////////////////////////JyPX//////////////////////////////////////9HT////////////////////////////////////////////////////////////////////////////////8/37+vr///j/+/n/+f/////////////////////////NvrO7y8vCtsHTudC9vtr//////////////////////w==",
             [.click(1276, 802), .wait(5), .click(958, 576)], within: .seconds(120)),
        Step("Select Your Time Zone", Region(x: 730, y: 295, width: 500, height: 70),
             "///////////////////////////////////////////b2eLgzOvYz9/c4uH//////////////////////////7maksqsnMioj7+hlf///////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////g==",
             [.click(1276, 802)], within: .seconds(120)),
        Step("Analytics", Region(x: 730, y: 300, width: 460, height: 150),
             "///0/P/////////////////////////////////////474a6tv///////////////////////////////////8B7eJx7q+L/////////////////////////////////um5rk25vzf/////////////////////////////////cu7nEurvf////////////////////////////////////////////////////////////////////////////+P/7/Pr////////////////////////////////////Xu721wtr//////////////////////////////////w==",
             [.click(742, 522), .wait(1), .click(1276, 802)], within: .seconds(120), once: true),
        Step("Screen Time", Region(x: 730, y: 295, width: 500, height: 70),
             "///////////////////////////////////////////b4+Ld2dHn/////////////////////////////////7mjlpDampb/////////////////////////////////9v7////5/////v/3+/v6/v/8//7///////77///////iw+LezM7oy9rV3s7bz9XS3tjb4tjj2tHR4M3Y//////Dr7O/r6u/n6PDv7evm4+3q6efq7O/q7e3y6uf/////8+fp5OXq6+Hf6u7s6fDp5enn4Ory7e/r6uT////////m3+Ti5ebp3d7p6djX5ePm3d/c3+Hd5dzu4f7//////w==",
             [.click(1132, 802)], within: .seconds(120)),
        Step("FileVault", Region(x: 730, y: 300, width: 460, height: 150),
             "////////////////////////////////////////////z+Tk3+Ti4P/////////////////////////////////G/9SS/f/N/////////////////////////////////8H/36/9/8j////////////////////////////////Wq7KysrKyrfb/////////////////////////////////////////////////////////////////////////+fv/+fj8+vX/+f/4/u34+//5///////////////////dxcLJsM/Gw7qs1bXhvba2wMn//////////////////w==",
             [.click(1132, 802), .wait(6), .click(1018, 602)], within: .seconds(120)),
        Step("Update Mac Automatically", Region(x: 730, y: 300, width: 460, height: 150),
             "//fj0+H////////////////////////////////////xu8H02sH9/////////////////////////////////7bw58XYp+P/////////////////////////////////ytDQ8f+s8f/////////////////////////////////+vanDrN3////////////////////////////////////++vb5/v//////////////////////////////////+fr8/f73//r//f//9//1///////////////////////cqMK90La40bm7ur22x6/u/////////////////////w==",
             [.click(682, 802)], within: .seconds(120)),
        Step("Liquid Glass", Region(x: 730, y: 295, width: 500, height: 70),
             "///////////////////////////////////////////r2eLYyNvq/////////////////////////////////86alq6mg7X/////////////////////////////////9vP7+v//+//++/3/+/////z//v7+/P///P//+/v////h1dDZ2OTL1N/W19Lc3czX2t/Ny9vQ1MrQ6NzP6P////Dp7fHs7+jp7+3u6fDs8Ozt6ezn8eju5O7y7uXy////7+nt7evh8v/////////////////////////////////u3+rc3t/k/////////////////////////////////w==",
             [.click(1276, 802)], within: .seconds(120)),
        Step("Welcome", Region(x: 1300, y: 150, width: 400, height: 350),
             "gH9+fX18fHt7d1BiY2RYVW9vbm1samlnZmVkYmFgX16FhIOCgoGBgH92UUtVUk9WcnJybm9ubWxramhnZmVkY4qJiIiHhoaFfoBNVFpZT091dHVydHFxcG9ubm1sa2plj46OjYyMi4eEh0tbd3NWTHx7fHR0c3Z0W2dxZmBaUkeUlJOSkpKQiYyMSUVUUTtMgoGCe3ZuaW09RUM/OjoxM5qamJmYlo2TkotJaY6IVk9rXVVEPDEvfUIzLUBGRkU/f39/n52UmJKAbj1JRjcvL0FLV2JrdoCERD8/ODs9My5vb2h5a1tXWV9qPkFnaUZMmJaVk5GRkYRJPyg1SVVHIg==",
             [.click(958, 962)], within: .seconds(180)),
        Step("Keyboard Setup Assistant", Region(x: 730, y: 420, width: 500, height: 70),
             "//////////////////////////////////////////////////////////////////////////////////////z++v//9/3///36+f//////////////////////////qaqlnp+wqo21mpuToK3////////////////////////UuMi+xNDMt77FvsK10////////////////////////+zx8N3l4u3w7/Pu7e/w9Oru5u3r8fDs8ert9v//////8NbdztTW4c7Y2c3Z2uLe0tTiyt3V49Lrz+PZ//////////X///X6+/r/9/b6/////////////////////////w==",
             [.click(958, 400), .wait(1), .keys(["meta_l", "q"])], within: .seconds(180), required: true),
        Step("the desktop", Region(x: 0, y: 0, width: 400, height: 30),
             "f39/gICAf3+Af39/f39/f39+fn5+fX19fXx8fHx8fHyAgICAgIB/f4B/fn9/f39/fn5+fn59fX19fHx8fHx8fICAnYCBiYaAgJSDf42PgIORfn5+jH1+kH2FfHyAh3x9gabUgLSwv5yAl6SAkaiRgaemhY+liH27o7KZfZavmH2CqNaCqMzeqoGdw4GUu5CBsNeQjcSRf8i0u8V+jdGpfoSi2YOQpbKQgo+cgpukjIGQo4yBpIiAl5mjkX+FpaZ+hoWGhYWFhISEhYWEhISDg4ODg4OCgYGBgYGBgYCAgICIh4eHh4eHhoaGhoaGhoaGhYWFhYWEhISDg4ODgoKCgg==",
             [.keys(["esc"]), .wait(1), .click(1500, 700), .wait(1), .keys(["meta_l", "shift", "u"]), .wait(3), .type("Terminal"), .wait(1), .keys(["meta_l", "o"]), .wait(6)], within: .seconds(120), once: true, required: true),
        Step("Terminal", Region(x: 0, y: 0, width: 400, height: 30),
             "f39/f39/f39/f35+f39/f39+fX19fX19fHx8fHx7e3yAgIB/f39/f39+fn5+fn5+fX19fX18fHx8fHx8fHt7fICAnX+Bf36Hhn6MhI19kIt9gYp9fYKQfIZ7e4WGe3p7gabUgLettq+zfqCrqX6Rt4SNoKOGirGntY57p7GPenuCqNaAnMvJytB+pMKzfpXGhoPD2n+Nyq6/oHum1pl7e4Oi2YGOoKOkpn6Zn5Z+n5+IfY+cfIWYlpuOe46ni3p7hYSEgoGAf39/fn5+fn5+fn5+fX18fHx8fHx7e3t7e3uHhoWDgoB/fn5+fn5+fn59fX19fXx8fHx8e3t7e3p6eg==",
             [.command, .keys(["ret"]), .wait(4), .password, .keys(["ret"]), .wait(10)], within: .seconds(120), once: true, required: true),
        Step("Local Network access", Region(x: 830, y: 190, width: 260, height: 190),
             "U4WUlZeZn6u+1eLo6+7v7+/v7+7u7u7u7ezq6enq6eKQlZWRlaerpZqt4ujr7e7t7Orp6enq7O3u7u7u7u3t65WVlXyHoqaZvYzg6Ovs6uPWy8XDxcvW4+rt7u7t7OjllZWVk42NkpazsuHo6+vo3c3Bu7m7wMvd6Ozu7uzq5N+VlZR9foOEo6u6xMfDyta/tbe1x8G4ycvM0u7u7evo5pWVk3uBfYmZp7/Fxs3MyMvFyr3IxMHCzurs7e7t6ujolZWTfnuCjIybr77Kv9HE0MO+usvHz7/KyMPJzu7t6+qVlZN0foeHjq64tcvCzNXJvb68vrS51uLo4OXo7erk3w==",
             [.click(1020, 408), .wait(3)], within: .seconds(180), required: true),
        // Terminal in front with the setup script done, which then opens Full Disk Access's settings: that link shows
        // Privacy & Security with Full Disk Access in view, not the pane itself. The click on Terminal's window takes the
        // typing there even if macOS's question about the local network were still showing.
        Step("Terminal, with setup done", Region(x: 40, y: 30, width: 840, height: 26),
             "xP/////////////////////////////////////////k/////////////////////////////////////////+/+/vz/////////////////////////////////////1Onf7f//+/79/f/////////////////////////////C3M3PyOfQ5L3H/////////////////////////////8jf08a0y8fOtMv/////////////////////////////1+ng08Du2/LQ2v/////////////////////////////z9/X87P///////////////////////////////////w==",
             [.click(400, 300), .wait(1), .type("open \"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles\""),
              .keys(["ret"]), .wait(8)], once: true, required: true),
        // Noodle's agent gets Full Disk Access, so that nothing it or a bot's shell reads, in Desktop, Documents, Downloads
        // or other apps' data, waits for a person to answer macOS: nobody is at a server's screen.
        Step("Privacy & Security", Region(x: 840, y: 205, width: 480, height: 235),
             "6+/t7vPf4ODh4+Di3ur6+vr6+vr6+vr6+vr6+vr6+vz18PPz8vTz9PT1+Pj4+fn5+fn5+fn5+fn5+fn5+Pj4+++96ODi5OPl4+Pp9/f39/f39/f39/f39/f39/f38fT5+/j5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fvvwujg4+Db6ff39/f39/f39/f39/f39/f39/f39+/0+fTh8O3s7PHx8fT39/f39/f39/f39/f39/f39/f38/b58t3u4ufj6ubn8Pb29vb29vb29vb29vb29vb29vbx9fnvxOnb3ePk4ePn9/f39/f39/f39/f39/f39/f39+/0+Q==",
             [.click(932, 380), .wait(3)], required: true),
        // The panel that picks the agent opens where it likes, so it is gone through by keyboard alone: Go to Folder,
        // the path setup.sh puts the agent at, then Add.
        Step("Full Disk Access", Region(x: 840, y: 205, width: 480, height: 265),
             "5/Xz8/vp6+Tm7urp8P7+/v7+/v7+/v7+/v7+/v7+/v77+vr7/Pz8/Pz8/Pz8/Pz8/Pz8/Pz8/Pz8/Pz8/Pz8/vHA0Ovd4d7j3N3w7fDu7u/v7vDu7u7t7e3x7e3v7vX8+Pf36ODo4+bj5efo5unl6eTp4+Xp5env7e3w7/Hv8vz49/fp6OLp6ufo5OPp6ubn6Obi5+jt8Ozw8O/t7/P3/Pv5+ff19fT29/b19fX19vX29vb29/n5+fn5+fn5+fn9+Pf39/ft7O7q7ezs7u/v7O/t6+/s6+ru7u329/f39/zw8PDy8vLy8vLy8vLy8vLy8vLy8vLy8vLy8vLy8vLy+w==",
             [.click(852, 454), .wait(3), .keys(["meta_l", "shift", "g"]), .wait(2), .type("/usr/local/libexec/noodle/noodle-agent"), .wait(1),
              .keys(["ret"]), .wait(3), .keys(["ret"]), .wait(3)], once: true, required: true),
        Step("Choose Folders", Region(x: 690, y: 350, width: 540, height: 325),
             "9f7////////////////sx8bo/////////////////vb//////////////////4sbGYb//////////////////////+vh4+3g4ebn6PHi3+Lh3eXv6eTl5u7j5OTl///////99vf1+Pf49/b35tbc0+Lb2+H29vf29/n39fb8////////9/Xy9/b19/X09vX09fb49Pf29ff39vX4/////////vf5+PX29vX18+/t8PDu8O7v8fX39vX2+ff3/v////z7+/v7+/v7+/v7/f////////37+/v44eHh4eHh6f/s79zg4t/f4uPj4uXy9vb29vb28uLi5Oa5vsG9wMDF7g==",
             [.click(800, 638), .wait(3)], required: true),
        // Each of what the agent may then do is agreed to, before Full Disk Access is turned on. Clicked again, an agreement
        // would be undone.
        Step("Bypass System Protections", Region(x: 720, y: 285, width: 480, height: 160),
             "///////////////////vwMDv/////////////////////////////////////pKEg5L+///////////////////////////////////+xGVlxP7////////////////////////////////////+9/f+//////////////////////////bK2NPK1+LE29fcx+PLx9rg0drR1fz//////////////+TO2NO/1MPRx9nB0MW6383Dzsjn+////////////////dTa7NPY3uXV9uTY2dbkzNLk7v////////////////ry8Ovt9O/s8Orr7PDq8evs6+7z7vr//////w==",
             [.click(1174, 494), .wait(1.5), .click(1174, 700), .wait(1.5), .click(1174, 784), .wait(1.5), .click(796, 876), .wait(3)],
             once: true, required: true),
        Step("Modify Settings", Region(x: 840, y: 330, width: 240, height: 200),
             "6err7t7i7uvr6+rp6OXi4eHi5efp6urr6+vr6+vr6+rp5+TAQk2yx7Hp6enp6Ojo6Ojo6enp6enp6urq6enp6eXm5OHe2sfL0OXl5eXm5ubl5eXl5eTl5ebm5eXl5eXl5+ifp7Gzwsm+tLSxqrPLtKq2rrjMrLjQ1tbQ0Ofn6Ojp6r+5w8PDuMC608PHu9O5wMDF1MLAyr/GyNLD6urq6ufopq+utLykrL2ys8OsqKOusa28xcvBwsHg6Onp6urq5ufN3NLT3szX1dfU0NPR0dPX0Nng29fc3dvc0ujp6enp6s7R19rW0dXL09fJ4srV09DN0d3q6urq6urq6urq6Q==",
             [.password, .keys(["ret"]), .wait(4)], once: true, required: true),
        // Then nothing setup opened is left for the base to shut down with: System Settings and Terminal are quitted, and
        // Finder's windows, which Finder opens again by itself, closed with Finder in front, as a click on the desktop puts it.
        // Finder keeps which windows it has open a while after they close: a base shut down within seconds opened its
        // windows in every copy, one shut down 30 seconds later none.
        Step("Full Disk Access for Noodle's agent", Region(x: 840, y: 390, width: 480, height: 80),
             "/Pr6+vr6+vr6+vr6+vr6+vr6+vr6+vr6+vr6+vr5+v7woOj39/f39/f39/f39/f39/f39/f39/f39/f39vT0/Nkcvr65ubO16Pf39/f39/f39/f39/f39/f39/eQyu3763Li9vb27Pb29/f39/f39/f39/f39/f39/f398LC5Pvz8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fDw+ebp6fDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PD58vDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8Pz//////////////////////////////////////////w==",
             [.keys(["meta_l", "q"]), .wait(3), .keys(["meta_l", "q"]), .wait(3), .click(1500, 700), .wait(1), .keys(["meta_l", "alt", "w"]), .wait(30)],
             required: true),
    ]
}
