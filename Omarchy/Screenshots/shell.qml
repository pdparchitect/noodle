import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import "noodle"
import "noodle/Model.js" as Model

// The Noodle panel with made-up bots, computers and logins, dressed as an
// Omarchy popup, saved as a picture for the README. take-screenshots runs it.
ShellRoot {
  FloatingWindow {
    implicitWidth: card.width
    implicitHeight: card.height
    color: "transparent"

    Service {
      id: noodle
      live: false
      server: "running"
      tab: Quickshell.env("NOODLE_TAB") || "bots"
      now: Date.parse("2026-12-01T12:00:00Z")
      loginsRead: true
      bots: Model.bots({ version: 1, bots: [
        { name: "Ada", owner: "Sam", harness: "claude-code", model: "opus", state: "working" },
        { name: "Grace", owner: "Sam", harness: "codex", model: "gpt-5.5", state: "working" },
        { name: "Linus", owner: "Priya", harness: "claude-code", model: "sonnet", state: "ready" },
        { name: "Margaret", owner: "Priya", harness: "opencode", model: "qwen", state: "ready" },
        { name: "Alan", owner: "Sam", harness: "codex", model: "gpt-5.5", state: "offline" }
      ] })
      computers: Model.computers({ version: 1, computers: [
        { name: "Build box", kind: "Linux", owner: "Sam", state: "Running" },
        { name: "Lab server", kind: "SSH", owner: "Sam", state: "Running" },
        { name: "Test PC", kind: "Windows", owner: "Priya", state: "Stopped" }
      ] })
      usage: ({ cost: 41.25, tokens: { total: 128400000 } })
      logins: Model.logins({ version: 1, logins: [
        { harness: "claude-code", account: "team@example.com", signedIn: true, windows: [
          { minutes: 300, usedPercent: 42, resetsAt: "2026-12-01T15:10:00Z" },
          { minutes: 10080, usedPercent: 63, resetsAt: "2026-12-04T09:00:00Z" } ] },
        { harness: "codex", account: "dev@example.com", signedIn: true, windows: [
          { minutes: 300, usedPercent: 91, resetsAt: "2026-12-01T13:25:00Z" },
          { minutes: 10080, usedPercent: 37, resetsAt: "2026-12-06T18:00:00Z" } ] },
        { harness: "claude-code", profile: "Work", account: "work@example.com", signedIn: false }
      ] })
    }

    Rectangle {
      id: card
      readonly property int padding: Style.spacing.popupPadding
      width: Style.space(380) + padding * 2
      height: overview.implicitHeight + padding * 2
      color: Commons.Color.popups.background
      border.color: Commons.Color.popups.border
      border.width: Math.max(1, Style.space(2))
      radius: Style.cornerRadius

      Overview {
        id: overview
        x: card.padding
        y: card.padding
        width: Style.space(380)
        height: implicitHeight
        service: noodle
      }
    }

    Timer {
      interval: 1500
      running: true
      onTriggered: card.grabToImage(function(result) {
        result.saveToFile(Quickshell.env("NOODLE_SHOT"))
        Qt.quit()
      })
    }
  }
}
