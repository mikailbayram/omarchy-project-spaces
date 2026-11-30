const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const SpaceSlots = require("../SpaceSlots.js")

const QML = fs.readFileSync(path.join(__dirname, "..", "Workspaces.qml"), "utf8")
const STOCK_PATH = path.join(process.env.OMARCHY_PATH || "/usr/share/omarchy", "shell/plugins/bar/widgets/Workspaces.qml")

test("only named workspaces called <space>:<N> with a negative id belong to a space", () => {
  assert.deepEqual(SpaceSlots.spaceOf(-1337, "acme:3"), { space: "acme", number: 3 })
  assert.deepEqual(SpaceSlots.spaceOf(-1338, "acme:13"), { space: "acme", number: 13 })
  assert.deepEqual(SpaceSlots.spaceOf(-1339, "name:orbit:1"), { space: "orbit", number: 1 })
  assert.deepEqual(SpaceSlots.spaceOf(-1340, "a:b:2"), { space: "a:b", number: 2 })
  assert.deepEqual(SpaceSlots.spaceOf(-1341, "Linkifunnels Landing:4"), { space: "Linkifunnels Landing", number: 4 })
  assert.equal(SpaceSlots.spaceOf(3, "3"), null)
  assert.equal(SpaceSlots.spaceOf(13, "acme:13"), null)
  assert.equal(SpaceSlots.spaceOf(-98, "special:scratchpad"), null)
  assert.equal(SpaceSlots.spaceOf(-97, "special:4"), null)
  assert.equal(SpaceSlots.spaceOf(-1342, "notes"), null)
  assert.equal(SpaceSlots.spaceOf(-1343, "acme:0"), null)
})

test("a bar lists its block's first five slots, the rest that exist, then visitors", () => {
  const on = (number, monitor) => ({ number, monitor })
  assert.deepEqual(SpaceSlots.slotNumbers(0, 10, [], "eDP-1"), [1, 2, 3, 4, 5])
  assert.deepEqual(SpaceSlots.slotNumbers(0, 10, [on(8, "eDP-1"), on(2, "eDP-1"), on(13, "DP-1")], "eDP-1"), [1, 2, 3, 4, 5, 8])
  assert.deepEqual(SpaceSlots.slotNumbers(1, 10, [on(13, "DP-1"), on(20, "DP-1"), on(2, "eDP-1")], "DP-1"), [11, 12, 13, 14, 15, 20])
  // Workspaces from an unplugged monitor's block wait on this one.
  assert.deepEqual(SpaceSlots.slotNumbers(0, 10, [on(17, "eDP-1"), on(12, "eDP-1"), on(14, "DP-2")], "eDP-1"), [1, 2, 3, 4, 5, 12, 17])
})

test("dispatched expressions are the core's actions with Lua-safe literals", () => {
  assert.equal(SpaceSlots.focusSlotExpression(3), "o.spaces.focus(3)")
  assert.equal(SpaceSlots.focusSlotExpression(10), "o.spaces.focus(10)")
  assert.equal(SpaceSlots.focusSlotExpression(0), "")
  assert.equal(SpaceSlots.focusSlotExpression(11), "")
  assert.equal(SpaceSlots.focusMonitorExpression("DP-1"), "hl.dsp.focus({ monitor = \"DP-1\" })")
  assert.equal(SpaceSlots.focusMonitorExpression(""), "")
  assert.equal(SpaceSlots.focusWorkspaceExpression("acme:13"), "hl.dsp.focus({ workspace = \"name:acme:13\" })")
  assert.equal(SpaceSlots.focusWorkspaceExpression("say \"hi\" \\:12"), "hl.dsp.focus({ workspace = \"name:say \\\"hi\\\" \\\\:12\" })")
  assert.equal(SpaceSlots.focusWorkspaceExpression("bad\nname:1"), "")
})

test("every Text the widget draws renders plain text", () => {
  const texts = QML.match(/^\s*Text \{[\s\S]*?^\s*\}/gm) || []
  assert.ok(texts.length > 0)
  for (const block of texts) assert.match(block, /textFormat: Text\.PlainText/, block)
  // The chip's name goes through its own label, never the button's, and the
  // bar tooltip only ever gets the fixed catalog string.
  assert.match(QML, /labelVisible: false/)
  assert.match(QML, /tooltipText: strings\.t\("switchSpace"\)/)
})

test("space actions run as argv, never through a shell", () => {
  assert.match(QML, /Quickshell\.execDetached\(\["hyprctl", "dispatch", expression\]\)/)
  assert.match(QML, /Quickshell\.execDetached\(\["omarchy-shell", "shell", "toggle", "mikailbayram\.project-spaces"\]\)/)
  assert.match(QML, /monitorFocusProc\.command = \["hyprctl", "dispatch", focusMonitor\]/)
  const spaces = QML.slice(QML.indexOf("// ---------------------------------------------------------------- spaces"))
  assert.doesNotMatch(spaces, /bar\.run\(|execDetached\(\s*"|bash/)
})

test("home is the stock widget: its list, actions and button are unchanged", { skip: !fs.existsSync(STOCK_PATH) }, () => {
  const stock = fs.readFileSync(STOCK_PATH, "utf8")
  const functionNamed = (source, name) => source.match(new RegExp("^  function " + name + "\\([\\s\\S]*?^  }", "m"))[0]
  for (const name of ["readBlocks", "blockOf", "slotOf", "activeWorkspaceId", "workspaceById", "workspaceIds", "dispatch", "focusWorkspace", "scrollWorkspaces", "modeGlyph", "showActiveMode", "readMode", "refresh", "cycleLayout"])
    assert.equal(functionNamed(QML, name), functionNamed(stock, name), name)

  const stockButton = stock.slice(stock.indexOf("      WidgetButton {"), stock.lastIndexOf("    }\n  }\n}"))
  assert.ok(QML.includes(stockButton), "stock workspace button")
  assert.ok(QML.includes(stock.slice(stock.indexOf("  Connections {"), stock.indexOf("  ShellIpc {"))), "stock event handling")
})
