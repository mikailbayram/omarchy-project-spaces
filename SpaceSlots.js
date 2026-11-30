// The bar's side of project spaces (hypr/spaces.lua in this plugin), kept apart from
// the QML so it can be tested under node: which space a workspace belongs to,
// which of its slots a monitor's bar lists, and the Lua expressions a click
// dispatches.

// The space a workspace belongs to and its number there, read as the core
// reads it: a named workspace (negative id, never special) called
// "<space>:<N>". null for anything else, home's numbered workspaces included.
function spaceOf(id, name) {
  var text = String(name === undefined || name === null ? "" : name).replace(/^name:/, "")
  if (!(Number(id) < 0) || text.indexOf("special:") === 0) return null
  var match = /^([\s\S]+):(\d+)$/.exec(text)
  if (!match) return null
  var number = parseInt(match[2], 10)
  return number >= 1 ? { space: match[1], number: number } : null
}

function blockOf(number, slots) {
  return Math.floor((number - 1) / slots)
}

// The numbers a monitor's bar lists for a space, as the stock widget lists
// home: the first five of the monitor's block and any of the rest that exist,
// then the space's workspaces from other blocks that are only visiting this
// monitor. workspaces: [{ number, monitor }] of the space's workspaces.
function slotNumbers(block, slots, workspaces, monitorName) {
  var own = []
  var guests = []
  for (var slot = 1; slot <= Math.min(5, slots); slot++) own.push(block * slots + slot)

  var list = Array.isArray(workspaces) ? workspaces : []
  for (var i = 0; i < list.length; i++) {
    var number = list[i].number
    if (blockOf(number, slots) === block) {
      if (own.indexOf(number) === -1) own.push(number)
    } else if (list[i].monitor === monitorName && guests.indexOf(number) === -1) {
      guests.push(number)
    }
  }

  function ascending(left, right) { return left - right }
  return own.sort(ascending).concat(guests.sort(ascending))
}

// A Lua string literal, or "" for text with control characters, which no
// workspace or monitor name holds.
function luaString(text) {
  var value = String(text)
  if (/[\u0000-\u001f\u007f]/.test(value)) return ""
  return "\"" + value.replace(/\\/g, "\\\\").replace(/"/g, "\\\"") + "\""
}

function focusSlotExpression(slot) {
  var number = Number(slot)
  return number >= 1 && number <= 10 && Math.floor(number) === number ? "o.spaces.focus(" + number + ")" : ""
}

function focusMonitorExpression(monitorName) {
  var literal = luaString(monitorName)
  return literal && monitorName ? "hl.dsp.focus({ monitor = " + literal + " })" : ""
}

// A named workspace goes by "name:", since Hyprland reads a negative id as a
// step back from the current workspace.
function focusWorkspaceExpression(workspaceName) {
  var literal = luaString("name:" + workspaceName)
  return literal && workspaceName ? "hl.dsp.focus({ workspace = " + literal + " })" : ""
}

if (typeof module !== "undefined") {
  module.exports = {
    spaceOf: spaceOf,
    blockOf: blockOf,
    slotNumbers: slotNumbers,
    luaString: luaString,
    focusSlotExpression: focusSlotExpression,
    focusMonitorExpression: focusMonitorExpression,
    focusWorkspaceExpression: focusWorkspaceExpression
  }
}
