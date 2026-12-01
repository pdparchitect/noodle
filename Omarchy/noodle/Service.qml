import QtQuick
import qs.Commons as Commons
import "Model.js" as Model

// What Noodle is doing, read from noodlectl --json: the bots, the computers,
// this week's usage and the logins. The panel only shows it.
Item {
  id: service

  // Off, it calls nothing and shows whatever it is given.
  property bool live: true
  property bool opened: false
  property int refreshSeconds: 15

  property var bots: []
  property var computers: []
  property var logins: []
  property var usage: null
  property bool loginsRead: false
  // The tab on show: bots, computers or usage. Kept between openings.
  property string tab: "bots"
  readonly property var tabs: ["bots", "computers", "usage"]
  // running, notRunning, notInstalled, failed; unknown until the first answer.
  property string server: "unknown"
  property string problem: ""
  property double now: Date.now()

  readonly property int working: Model.workingCount(bots)
  readonly property string status: {
    if (server === "running") return Model.summary(bots, computers, t, tn)
    if (server === "notRunning") return t("server.notRunning")
    if (server === "notInstalled") return t("server.notInstalled")
    if (server === "failed") return problem !== "" ? problem : t("server.failed")
    return ""
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function t(key) { return Model.fill(strings.t(key), Array.prototype.slice.call(arguments, 1)) }
  function tn(key, count) { return Model.fill(strings.tn(key, count), [Commons.I18n.formatNumber(count)]) }
  function botState(state) { return strings.t("state." + state, state) }
  function computerState(state) { return strings.t("computer." + String(state).toLowerCase(), state) }
  function tokens(count) { return Model.tokens(count, Commons.I18n.formatNumber) }

  function answered(exitCode, errors) {
    if (exitCode === 0) {
      server = "running"
      problem = ""
      return true
    }
    var failure = Model.failure(exitCode, errors)
    server = failure.kind
    problem = failure.message
    return false
  }

  // The bar only needs the bots; the panel reads the rest while it is open,
  // and the logins, which take seconds, only for the Usage tab.
  function refresh(withLogins) {
    now = Date.now()
    if (!live) return
    botsCall.run()
    if (!opened) return
    computersCall.run()
    usageCall.run()
    if (withLogins && tab === "usage") loginsCall.run()
  }

  function showTab(name) {
    if (tabs.indexOf(name) < 0 || name === tab) return
    tab = name
    if (name === "usage" && opened && live) loginsCall.run()
  }

  function stepTab(step) {
    var index = tabs.indexOf(tab) + step
    if (index >= 0 && index < tabs.length) showTab(tabs[index])
  }

  Call {
    id: botsCall
    command: ["noodlectl", "bot", "--json"]
    onFinished: function(exitCode, output, errors) {
      if (service.answered(exitCode, errors)) service.bots = Model.bots(Model.read(output))
      else service.bots = []
    }
  }

  Call {
    id: computersCall
    command: ["noodlectl", "computer", "--json"]
    onFinished: function(exitCode, output, errors) {
      service.computers = exitCode === 0 ? Model.computers(Model.read(output)) : []
    }
  }

  Call {
    id: usageCall
    command: ["noodlectl", "usage", "--period", "week", "--json"]
    onFinished: function(exitCode, output, errors) {
      var doc = exitCode === 0 ? Model.read(output) : null
      service.usage = doc && doc.usage ? doc.usage : null
    }
  }

  Call {
    id: loginsCall
    command: ["noodlectl", "harness", "--json"]
    onFinished: function(exitCode, output, errors) {
      service.logins = exitCode === 0 ? Model.logins(Model.read(output)) : []
      service.loginsRead = true
    }
  }

  Timer {
    interval: service.refreshSeconds * 1000
    running: service.live
    repeat: true
    triggeredOnStart: true
    onTriggered: service.refresh(false)
  }
}
