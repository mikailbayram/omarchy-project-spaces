// What the spaces switcher shows and runs, kept apart from the QML so it can be
// tested under node. The Hyprland side lives in hypr/spaces.lua in this plugin: it
// owns the state file read here and the o.spaces actions written here.

var MAX_SPACES = 500
var MAX_WINDOWS = 500
// Spaces 1-9 take the number keys; Home takes 0.
var MAX_NUMBERED = 9
// Theme colours a space without one of its own takes, in turn, by its place.
var AUTO_COLORS = ["blue", "magenta", "green", "orange", "cyan", "red", "yellow", "brown"]

function isControl(text) {
  return /[\u0000-\u001f\u007f]/.test(String(text))
}

function utf8Length(text) {
  var bytes = 0
  for (var i = 0; i < text.length; i++) {
    var code = text.charCodeAt(i)
    if (code < 0x80) bytes += 1
    else if (code < 0x800) bytes += 2
    else if (code >= 0xd800 && code <= 0xdbff) { bytes += 4; i++ }
    else bytes += 3
  }
  return bytes
}

// The names the core takes for a space (valid() in spaces.lua): a workspace
// name and a folder name both, so no ":" or "/", no control characters, at most
// 64 bytes, and nothing Hyprland would read as a special workspace.
function validName(name) {
  if (typeof name !== "string" || name === "" || name === "." || name === "..") return false
  if (utf8Length(name) > 64 || isControl(name)) return false
  if (name.indexOf(":") !== -1 || name.indexOf("/") !== -1) return false
  return name.indexOf("special") !== 0
}

// A colour from spaces.lua: "#rrggbb", or the name of one of the theme's
// colours ("blue", "bright_magenta"). "" for anything else.
function validColor(value) {
  if (typeof value !== "string") return ""
  if (/^#[0-9a-fA-F]{6}$/.test(value)) return value.toLowerCase()
  return /^[a-z][a-z_]{0,31}$/.test(value) ? value : ""
}

// An icon from spaces.lua, drawn instead of the space's initial: a glyph or
// two, such as a Nerd Font icon or an emoji. "" for anything longer.
function validIcon(value) {
  if (typeof value !== "string" || isControl(value) || utf8Length(value) > 16) return ""
  return value.replace(/^\s+|\s+$/g, "")
}

// An image from spaces.lua, for the card and the bar: an absolute path, as the
// core resolves "~/..." and paths inside the project folder. "" for anything else.
function validImage(value) {
  if (typeof value !== "string" || value.charAt(0) !== "/" || isControl(value) || value.length > 4096) return ""
  return value
}

// A Lua string literal, or "" for text no name or folder should hold.
function luaString(text) {
  var value = String(text)
  if (isControl(value)) return ""
  return "\"" + value.replace(/\\/g, "\\\\").replace(/"/g, "\\\"") + "\""
}

// The space a workspace belongs to, read as the core reads it: a named
// workspace (negative id, never special) called "<space>:<N>". "" for home.
function spaceOfWorkspace(id, name) {
  var text = String(name === undefined || name === null ? "" : name).replace(/^name:/, "")
  if (!(Number(id) < 0) || text.indexOf("special:") === 0) return ""
  var match = /^([\s\S]+):(\d+)$/.exec(text)
  return match ? match[1] : ""
}

// Maps keyed by "s:" + name, so a space called __proto__ is just a space.
function keyOf(name) {
  return "s:" + name
}

function emptyState() {
  return { current: "", previous: "", spaces: [], attention: [] }
}

// The core's state.json: { version, current, previous, spaces: { name: { dir,
// lastSlot, lastUsed, pinned, color, icon, image } } }. Missing or unreadable is
// home with no spaces.
function parseState(raw) {
  var data = null
  try { data = JSON.parse(String(raw || "")) } catch (e) { return emptyState() }
  if (!data || typeof data !== "object" || Array.isArray(data)) return emptyState()

  var spaces = []
  var source = data.spaces && typeof data.spaces === "object" && !Array.isArray(data.spaces) ? data.spaces : {}
  var names = Object.keys(source)
  for (var i = 0; i < names.length && spaces.length < MAX_SPACES; i++) {
    var name = names[i]
    var entry = source[name]
    if (!validName(name) || !entry || typeof entry !== "object") continue
    var dir = typeof entry.dir === "string" && entry.dir.charAt(0) === "/" && !isControl(entry.dir) ? entry.dir : ""
    var lastUsed = Number(entry.lastUsed)
    var pinned = Number(entry.pinned)
    spaces.push({
      name: name,
      dir: dir,
      lastUsed: isFinite(lastUsed) ? lastUsed : 0,
      // Its place in ~/.config/omarchy-spaces/spaces.lua; 0 when it has none.
      pinned: pinned >= 1 && Math.floor(pinned) === pinned ? pinned : 0,
      color: validColor(entry.color),
      icon: validIcon(entry.icon),
      image: validImage(entry.image)
    })
  }

  function spaceName(value) {
    return typeof value === "string" && (value === "" || validName(value)) ? value : ""
  }

  // The spaces ("" for home) where a window wants you, as the core marks them.
  var attention = []
  var marks = data.attention && typeof data.attention === "object" && !Array.isArray(data.attention) ? data.attention : {}
  var marked = Object.keys(marks)
  for (var a = 0; a < marked.length && attention.length < MAX_SPACES; a++) {
    if (marks[marked[a]] === true && (marked[a] === "" || validName(marked[a]))) attention.push(marked[a])
  }

  return { current: spaceName(data.current), previous: spaceName(data.previous), spaces: spaces, attention: attention }
}

// The theme's colors.toml as { "c:<name>": "#rrggbb" } for each colour it sets.
function parseThemeColors(raw) {
  var out = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var match = /^\s*([A-Za-z0-9_]+)\s*=\s*["']?(#[0-9A-Fa-f]{6})(?![0-9A-Fa-f])/.exec(lines[i])
    if (match) out["c:" + match[1].toLowerCase()] = match[2].toLowerCase()
  }
  return out
}

// The colour a space's card takes: its own "#rrggbb", or the theme colour it
// names, or else the theme colour AUTO_COLORS gives its place in the list.
function spaceColor(color, place, palette, fallback) {
  var colors = palette || {}
  var own = validColor(color)
  if (own.charAt(0) === "#") return own
  if (own && colors["c:" + own]) return colors["c:" + own]
  var available = AUTO_COLORS.filter(function(name) { return !!colors["c:" + name] })
  if (available.length === 0) return fallback || ""
  var turn = ((Math.floor(Number(place) || 0) % available.length) + available.length) % available.length
  return colors["c:" + available[turn]]
}

// The letter a card shows when spaces.lua gives the space no icon.
function monogram(name) {
  var text = String(name || "").replace(/^[\s._-]+/, "")
  if (!text) return ""
  var code = text.charCodeAt(0)
  return (code >= 0xd800 && code <= 0xdbff ? text.slice(0, 2) : text.charAt(0)).toUpperCase()
}

function shortPath(dir, homeDir) {
  var path = String(dir || "")
  var home = String(homeDir || "").replace(/\/+$/, "")
  if (home && (path === home || path.indexOf(home + "/") === 0)) return "~" + path.slice(home.length)
  return path
}

// The action a card runs: o.spaces.home() for Home, o.spaces.switch(name) for a
// folder in ~/Work, and the folder spelled out for a space that lives elsewhere.
function switchExpression(name, dir, workDir) {
  if (name === "") return "o.spaces.home()"
  if (!validName(name)) return ""
  var literal = luaString(name)
  if (!dir || dir === workDir + "/" + name) return "o.spaces.switch(" + literal + ")"
  var folder = luaString(dir)
  return folder ? "o.spaces.switch(" + literal + ", " + folder + ")" : ""
}

// The space o.spaces.back() would go to from `current`: the previous space,
// or Home when that is the space we're in. null when there is nowhere to go.
function backTarget(state, current) {
  var back = state && typeof state.previous === "string" ? state.previous : ""
  if (back === current) back = ""
  return back === current ? null : back
}

// The cards, in order: the spaces named in ~/.config/omarchy-spaces/spaces.lua,
// in that order; then any other space that still has windows open, or is the
// one on screen, so none is out of reach; then Home.
//
// input: { workDir, homeDir, state (parseState), current (space name, "" for
//          home), openSpaces (names), palette (parseThemeColors), fallbackColor }
function buildItems(input) {
  var workDir = String(input.workDir || "")
  var homeDir = String(input.homeDir || "")
  var state = input.state || emptyState()
  var current = typeof input.current === "string" ? input.current : ""
  var open = {}
  var openSpaces = Array.isArray(input.openSpaces) ? input.openSpaces : []
  for (var o = 0; o < openSpaces.length; o++) open[keyOf(openSpaces[o])] = true
  var back = backTarget(state, current)
  var wanted = {}
  var attention = Array.isArray(state.attention) ? state.attention : []
  for (var w = 0; w < attention.length; w++) if (attention[w] !== current) wanted[keyOf(attention[w])] = true

  function byName(left, right) {
    return left.name < right.name ? -1 : (left.name > right.name ? 1 : 0)
  }

  var known = {}
  for (var s = 0; s < state.spaces.length; s++) known[keyOf(state.spaces[s].name)] = state.spaces[s]

  var pinned = state.spaces.filter(function(space) { return space.pinned > 0 }).sort(function(left, right) {
    return left.pinned - right.pinned || byName(left, right)
  })
  var others = []
  var extra = openSpaces.concat(current ? [current] : [])
  for (var e = 0; e < extra.length; e++) {
    var name = extra[e]
    var space = known[keyOf(name)]
    if (!validName(name) || (space && space.pinned > 0)) continue
    if (others.some(function(other) { return other.name === name })) continue
    others.push(space || { name: name, dir: "", lastUsed: 0, pinned: 0, color: "", icon: "", image: "" })
  }
  others.sort(byName)

  var items = []
  var spaces = pinned.concat(others)
  for (var i = 0; i < spaces.length; i++) {
    var entry = spaces[i]
    var dir = entry.dir || workDir + "/" + entry.name
    var expression = switchExpression(entry.name, dir, workDir)
    if (!expression) continue
    items.push({
      key: entry.name,
      name: entry.name,
      home: false,
      pinned: entry.pinned > 0,
      dir: dir,
      path: shortPath(dir, homeDir),
      open: open[keyOf(entry.name)] === true,
      current: current === entry.name,
      back: back === entry.name,
      attention: wanted[keyOf(entry.name)] === true,
      number: items.length < MAX_NUMBERED ? items.length + 1 : -1,
      color: spaceColor(entry.color, items.length, input.palette, input.fallbackColor),
      icon: entry.icon || "",
      image: entry.image || "",
      initial: monogram(entry.name),
      expression: expression
    })
  }

  items.push({
    key: "", name: "", home: true, pinned: false, dir: homeDir, path: "", open: false,
    current: current === "", back: back === "", attention: wanted[keyOf("")] === true,
    number: 0, color: input.fallbackColor || "",
    icon: "", image: "", initial: "", expression: switchExpression("", "", workDir)
  })
  return items
}

// The card the cursor starts on: where o.spaces.back() would go, so Super + P
// then Enter flips back; else the first card that isn't the current one.
function initialIndex(items) {
  var list = Array.isArray(items) ? items : []
  for (var i = 0; i < list.length; i++) if (list[i].back) return i
  for (var j = 0; j < list.length; j++) if (!list[j].current) return j
  return 0
}

// The card a number key picks: 1-9 for the spaces in order, 0 for Home. -1
// when no card has that number.
function numberIndex(items, number) {
  var list = Array.isArray(items) ? items : []
  for (var i = 0; i < list.length; i++) if (list[i].number === number) return i
  return -1
}

// How well a query matches a name: whole name, then prefix, then a substring
// starting a word, then any substring, then the query's letters in order. -1
// when it doesn't match at all.
function matchScore(text, query) {
  var name = String(text || "").toLowerCase()
  if (!query) return 0
  if (name === query) return 4000
  if (name.indexOf(query) === 0) return 3000 - Math.min(999, name.length)

  var index = name.indexOf(query)
  while (index > 0 && /[0-9a-z]/.test(name.charAt(index - 1))) index = name.indexOf(query, index + 1)
  if (index > 0) return 2000 - Math.min(999, index)
  index = name.indexOf(query)
  if (index > 0) return 1000 - Math.min(999, index)

  // Letters in order: each one right after the last, or starting a word, counts
  // for more; each one skipped over counts against.
  var score = 500
  var at = -1
  for (var i = 0; i < query.length; i++) {
    var next = name.indexOf(query.charAt(i), at + 1)
    if (next === -1) return -1
    if (next === at + 1) score += 8
    else if (next === 0 || !/[0-9a-z]/.test(name.charAt(next - 1))) score += 5
    score -= Math.min(20, next - at - 1)
    at = next
  }
  return Math.max(1, Math.min(999, score))
}

// The cards that match the query, best first; cards that match equally keep
// their order. Home matches its label and "home".
function filterItems(items, query, homeLabel) {
  var list = Array.isArray(items) ? items : []
  var needle = String(query || "").trim().toLowerCase()
  if (!needle) return list.slice()

  var scored = []
  for (var i = 0; i < list.length; i++) {
    var item = list[i]
    var score = item.home
      ? Math.max(matchScore(homeLabel || "Home", needle), matchScore("home", needle))
      : matchScore(item.name, needle)
    if (score >= 0) scored.push({ item: item, index: i, score: score })
  }
  scored.sort(function(left, right) { return right.score - left.score || left.index - right.index })
  return scored.map(function(entry) { return entry.item })
}

// Where typing jumps: the index of the card that best matches, or -1.
function matchIndex(items, query, homeLabel) {
  var best = filterItems(items, query, homeLabel)[0]
  return best && String(query || "").trim() ? items.indexOf(best) : -1
}

// The apps open in each space, for the icons on its card: windows given as
// { space, appId } ("" space for home), grouped as { "s:<space>": [{ appId,
// count }] } with each app once, in the order its first window came.
function groupWindows(windows) {
  var out = {}
  var list = Array.isArray(windows) ? windows : []
  for (var i = 0; i < list.length && i < MAX_WINDOWS; i++) {
    var window = list[i]
    if (!window || typeof window.space !== "string") continue
    var appId = typeof window.appId === "string" && !isControl(window.appId) ? window.appId.slice(0, 128) : ""
    var key = keyOf(window.space)
    var apps = out[key] || (out[key] = [])
    var found = null
    for (var j = 0; j < apps.length; j++) if (apps[j].appId === appId) found = apps[j]
    if (found) found.count += 1
    else apps.push({ appId: appId, count: 1 })
  }
  return out
}

// Made-up projects for showing the switcher off without showing your own:
// buildItems input plus the windows open in each, with apps most Omarchy
// desktops have. One card takes an image (examples/orbit.svg in the plugin
// folder, `pluginDir`), two an icon, one its initial.
function demoInput(homeDir, workDir, pluginDir) {
  var work = String(workDir || "")
  var logo = validImage(String(pluginDir || "") + "/examples/orbit.svg")
  var spaces = [
    { name: "Acme Corp", dir: work + "/acme", pinned: 1, icon: "", image: "" },
    { name: "Orbit", dir: work + "/orbit", pinned: 2, icon: "", image: logo },
    { name: "Side Project", dir: work + "/side-project", pinned: 3, icon: "\uDB85\uDCDE", image: "" },
    { name: "Personal", dir: String(homeDir || ""), pinned: 4, icon: "\uDB80\uDED1", image: "" }
  ].map(function(space) {
    return { name: space.name, dir: space.dir, lastUsed: 0, pinned: space.pinned, color: "", icon: space.icon, image: space.image }
  })
  var windows = [
    ["Acme Corp", "chromium"], ["Acme Corp", "dev.zed.Zed"], ["Acme Corp", "com.mitchellh.ghostty"], ["Acme Corp", "Slack"],
    ["Orbit", "com.t3tools.T3Code"], ["Orbit", "Figma"], ["Orbit", "chromium"],
    ["Personal", "spotify"], ["Personal", "obsidian"], ["Personal", "signal"],
    ["", "HEY"], ["", "Basecamp"]
  ].map(function(pair) { return { space: pair[0], appId: pair[1] } })

  return {
    state: { current: "Acme Corp", previous: "Orbit", spaces: spaces },
    current: "Acme Corp",
    openSpaces: ["Acme Corp", "Orbit", "Personal"],
    windows: windows
  }
}

if (typeof module !== "undefined") {
  module.exports = {
    demoInput: demoInput,
    AUTO_COLORS: AUTO_COLORS,
    validName: validName,
    validColor: validColor,
    validIcon: validIcon,
    validImage: validImage,
    luaString: luaString,
    spaceOfWorkspace: spaceOfWorkspace,
    parseState: parseState,
    parseThemeColors: parseThemeColors,
    spaceColor: spaceColor,
    monogram: monogram,
    shortPath: shortPath,
    switchExpression: switchExpression,
    backTarget: backTarget,
    buildItems: buildItems,
    initialIndex: initialIndex,
    numberIndex: numberIndex,
    matchScore: matchScore,
    filterItems: filterItems,
    matchIndex: matchIndex,
    groupWindows: groupWindows
  }
}
