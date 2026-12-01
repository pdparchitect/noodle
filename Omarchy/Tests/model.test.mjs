// Run with: node --test Omarchy/Tests
// Loads the Noodle panel's Model.js as QML does, a plain script of functions.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import vm from "node:vm"

const source = readFileSync(new URL("../noodle/Model.js", import.meta.url), "utf8")
  .replace(/^\.pragma library\s*$/m, "")
const Model = vm.createContext({})
vm.runInContext(source, Model)

// Model.js runs in its own context; compare plain copies of what it returns.
const same = (actual, expected) => assert.deepEqual(JSON.parse(JSON.stringify(actual)), expected)

// Shows which string the panel asked for, and with what.
const t = (key, ...args) => [key, ...args].join(" ")
const tn = (key, count, ...args) => [key, count, ...args].join(" ")

const bots = JSON.stringify({
  version: 1,
  bots: [
    { name: "Zed", owner: "Petko", harness: "codex", model: "gpt", state: "ready", archived: false, id: "a" },
    { name: "James", owner: "Petko", harness: "claude-code", model: "opus", state: "working", archived: false, id: "b" },
    { name: "Ann", owner: "Petko", harness: "claude-code", model: "opus", state: "failed", archived: false, id: "c" },
    { name: "Bob", owner: "Petko", harness: "claude-code", model: "opus", state: "offline", archived: false, id: "d" },
  ],
})

test("bots that are working come first, then failed, starting, ready and offline", () => {
  const list = Model.bots(Model.read(bots))
  same(list.map(b => b.name), ["James", "Ann", "Zed", "Bob"])
  assert.equal(Model.workingCount(list), 1)
})

test("a document of another version is not read", () => {
  assert.equal(Model.read(JSON.stringify({ version: 2, bots: [] })), null)
  assert.equal(Model.read("not json"), null)
  same(Model.bots(null), [])
})

test("running computers come first, then by name", () => {
  const doc = Model.read(JSON.stringify({
    version: 1,
    computers: [
      { id: "1", kind: "SSH", name: "Alice", owner: "Petko", state: "Stopped" },
      { id: "2", kind: "Windows", name: "Win", owner: "Petko", state: "Running" },
      { id: "3", kind: "Linux", name: "Box", owner: "Petko", state: "Stopped" },
    ],
  }))
  const list = Model.computers(doc)
  same(list.map(c => c.name), ["Win", "Alice", "Box"])
  assert.equal(Model.runningCount(list), 1)
})

test("long or markup-shaped names are cut and kept as text", () => {
  const doc = Model.read(JSON.stringify({
    version: 1,
    bots: [{ name: "x".repeat(500), owner: "<img src=x>", harness: "", model: "", state: "ready" }],
  }))
  const [bot] = Model.bots(doc)
  assert.equal(bot.name.length, 120)
  assert.equal(bot.owner, "<img src=x>")
})

test("the summary counts working bots and running computers", () => {
  const list = Model.bots(Model.read(bots))
  assert.equal(Model.summary(list, [{ state: "Running" }], t, tn), "bots.working 1 · computers.running 1")
  const idle = [{ state: "ready" }, { state: "ready" }]
  assert.equal(Model.summary(idle, [], t, tn), "bots.count 2 · computers.running 0")
})

test("each usage window is named by its length", () => {
  assert.equal(Model.windowName(300, t, tn), "window.hours 5")
  assert.equal(Model.windowName(1440, t, tn), "window.day")
  assert.equal(Model.windowName(10080, t, tn), "window.week")
  assert.equal(Model.windowName(43200, t, tn), "window.days 30")
})

test("a reset is said in the two largest units", () => {
  const now = Date.parse("2026-12-01T12:00:00Z")
  assert.equal(Model.resetIn("2026-12-03T16:30:00Z", now, t), "reset.in duration.daysHours 2 4")
  assert.equal(Model.resetIn("2026-12-01T15:12:00Z", now, t), "reset.in duration.hoursMinutes 3 12")
  assert.equal(Model.resetIn("2026-12-01T12:09:30Z", now, t), "reset.in duration.minutes 10")
  assert.equal(Model.resetIn("2026-12-01T11:00:00Z", now, t), "")
  assert.equal(Model.resetIn(undefined, now, t), "")
})

test("logins keep their windows, with used percent held between 0 and 100", () => {
  const doc = Model.read(JSON.stringify({
    version: 1,
    logins: [
      { harness: "codex", account: "me@example.com", profile: "Work", signedIn: true, plans: ["Owner"],
        windows: [{ id: "primary", minutes: 300, usedPercent: 140, resetsAt: "2026-12-01T17:00:00Z" }] },
      { harness: "claude-code", account: "me@example.com", signedIn: false, plans: [] },
    ],
  }))
  const [work, plain] = Model.logins(doc)
  assert.equal(work.title, "codex · Work")
  assert.equal(work.windows[0].used, 100)
  assert.equal(plain.title, "claude-code")
  assert.equal(plain.signedIn, false)
  same(plain.windows, [])
})

test("token counts are short", () => {
  const n = (value, decimals) => value.toFixed(decimals)
  assert.equal(Model.tokens(533087695, n), "533M")
  assert.equal(Model.tokens(1530951, n), "1.5M")
  assert.equal(Model.tokens(2400000000, n), "2.4B")
  assert.equal(Model.tokens(11576, n), "12K")
  assert.equal(Model.tokens(950, n), "950")
})

test("a failed call says whether the server is not running or what went wrong", () => {
  same(Model.failure(69, ""), { kind: "notRunning", message: "" })
  same(Model.failure(127, ""), { kind: "notInstalled", message: "" })
  const refused = '{"code":"refused","error":"No such bot."}'
  same(Model.failure(1, "swift runtime: noise\n" + refused), { kind: "failed", message: "No such bot." })
  same(Model.failure(1, "plain words"), { kind: "failed", message: "plain words" })
})
