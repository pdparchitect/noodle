// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

.pragma library

// Turns what noodlectl prints with --json into what the panel shows. Every
// figure comes from noodled; this only orders, shortens and words it.
// Strings come back through t(key, ...args) and tn(key, count), which the
// panel resolves from its catalog.

var maxItems = 200
var maxText = 120

// The panel reads version 1 of noodlectl's JSON and nothing else.
function read(text) {
  try {
    var doc = JSON.parse(String(text || ""))
    return doc && doc.version === 1 ? doc : null
  } catch (e) {
    return null
  }
}

function text(value) {
  return String(value === undefined || value === null ? "" : value).slice(0, maxText)
}

function list(doc, key) {
  var items = doc && Array.isArray(doc[key]) ? doc[key] : []
  return items.slice(0, maxItems)
}

var botOrder = { working: 0, failed: 1, starting: 2, ready: 3, offline: 4 }

function byName(a, b) {
  return a.name.localeCompare(b.name)
}

function bots(doc) {
  return list(doc, "bots").map(function(bot) {
    return {
      id: text(bot.id), name: text(bot.name), owner: text(bot.owner),
      harness: text(bot.harness), model: text(bot.model), state: text(bot.state)
    }
  }).sort(function(a, b) {
    var order = (a.state in botOrder ? botOrder[a.state] : 5) - (b.state in botOrder ? botOrder[b.state] : 5)
    return order !== 0 ? order : byName(a, b)
  })
}

function computers(doc) {
  return list(doc, "computers").map(function(computer) {
    return {
      id: text(computer.id), name: text(computer.name), owner: text(computer.owner),
      kind: text(computer.kind), state: text(computer.state)
    }
  }).sort(function(a, b) {
    var order = (a.state === "Running" ? 0 : 1) - (b.state === "Running" ? 0 : 1)
    return order !== 0 ? order : byName(a, b)
  })
}

function workingCount(items) {
  return items.filter(function(bot) { return bot.state === "working" }).length
}

function runningCount(items) {
  return items.filter(function(computer) { return computer.state === "Running" }).length
}

function summary(botList, computerList, t, tn) {
  var working = workingCount(botList)
  var bots = working > 0 ? tn("bots.working", working) : tn("bots.count", botList.length)
  return bots + " · " + tn("computers.running", runningCount(computerList))
}

function logins(doc) {
  return list(doc, "logins").map(function(login) {
    var windows = Array.isArray(login.windows) ? login.windows.slice(0, 8) : []
    return {
      title: text(login.harness) + (login.profile ? " · " + text(login.profile) : ""),
      account: text(login.account),
      signedIn: login.signedIn === true,
      windows: windows.map(function(window) {
        var used = Number(window.usedPercent)
        return {
          minutes: Number(window.minutes) || 0,
          used: isFinite(used) ? Math.max(0, Math.min(100, used)) : 0,
          resetsAt: text(window.resetsAt)
        }
      })
    }
  })
}

function windowName(minutes, t, tn) {
  if (minutes === 1440) return t("window.day")
  if (minutes === 10080) return t("window.week")
  if (minutes > 0 && minutes % 1440 === 0) return tn("window.days", minutes / 1440)
  return tn("window.hours", Math.max(1, Math.round(minutes / 60)))
}

// The time left, in its two largest units; nothing once it has passed.
function resetIn(iso, nowMs, t) {
  var at = Date.parse(iso || "")
  if (!isFinite(at) || at <= nowMs) return ""
  var minutes = Math.ceil((at - nowMs) / 60000)
  var days = Math.floor(minutes / 1440)
  var hours = Math.floor((minutes % 1440) / 60)
  var left
  if (days > 0) left = t("duration.daysHours", days, hours)
  else if (hours > 0) left = t("duration.hoursMinutes", hours, minutes % 60)
  else left = t("duration.minutes", minutes)
  return t("reset.in", left)
}

// formatNumber(value, decimals) writes the number in the reader's language.
function tokens(count, formatNumber) {
  var value = Number(count) || 0
  var units = [[1e9, "B"], [1e6, "M"], [1e3, "K"]]
  for (var i = 0; i < units.length; i++) {
    if (value >= units[i][0]) {
      var scaled = value / units[i][0]
      return formatNumber(scaled, scaled < 10 ? 1 : 0) + units[i][1]
    }
  }
  return formatNumber(value, 0)
}

// noodlectl exits 69 when noodled isn't running, and the shell that starts it
// 127 when there is no noodlectl. Otherwise its last line on standard error is
// {"error", "code"}, after anything the runtime printed.
function failure(exitCode, stderrText) {
  if (exitCode === 69) return { kind: "notRunning", message: "" }
  if (exitCode === 127) return { kind: "notInstalled", message: "" }
  var lines = String(stderrText || "").trim().split("\n")
  var last = lines[lines.length - 1] || ""
  try {
    var error = JSON.parse(last)
    if (error && error.error) return { kind: "failed", message: text(error.error) }
  } catch (e) {}
  return { kind: "failed", message: text(last) }
}

// Fills %1, %2… in a catalog string.
function fill(template, args) {
  var result = String(template)
  for (var i = 0; i < args.length; i++) result = result.split("%" + (i + 1)).join(String(args[i]))
  return result
}
