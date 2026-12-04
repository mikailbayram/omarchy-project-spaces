const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const SpaceList = require("../SpaceList.js")

const HOME = "/home/user"
const WORK = HOME + "/Work"
const PALETTE = SpaceList.parseThemeColors([
  "accent = \"#3f6aa3\"",
  "red = \"#b4494d\"",
  "orange = \"#b0642a\"",
  "green = \"#4d8048\"",
  "cyan = \"#2f7f84\"",
  "blue = \"#3f6aa3\"",
  "magenta = \"#7b5ea6\"",
  "bright_blue = \"#4d7bb8\""
].join("\n"))

function items(overrides) {
  return SpaceList.buildItems(Object.assign({
    workDir: WORK,
    homeDir: HOME,
    state: SpaceList.parseState(""),
    current: "",
    openSpaces: [],
    palette: PALETTE,
    fallbackColor: "#888888"
  }, overrides))
}

function keys(list) {
  return list.map(item => item.home ? "<home>" : item.key)
}

function stateOf(data) {
  return SpaceList.parseState(JSON.stringify(Object.assign({ version: 1, current: "", previous: "" }, data)))
}

// The three projects as spaces.lua names them, and two spaces it doesn't.
const CONFIGURED = {
  Acme: { dir: WORK + "/Acme", lastUsed: 0, pinned: 1 },
  Orbit: { dir: WORK + "/orbit-app", lastUsed: 0, pinned: 2 },
  Personal: { dir: HOME, lastUsed: 0, pinned: 3 },
  "orbit-app": { dir: WORK + "/orbit-app", lastUsed: 300 },
  notes: { dir: WORK + "/notes", lastUsed: 200 }
}

test("names follow the core's valid(): no ':', '/', control characters, special prefix, or over 64 bytes", () => {
  for (const name of ["orbit-app", "Acme Landing", "example.com", "home_videos", "<img src=x>", "a\"b\\c", "ş".repeat(32)])
    assert.equal(SpaceList.validName(name), true, name)
  for (const name of ["", ".", "..", "a:b", "a/b", "a\nb", "a\tb", "a\u007fb", "special", "specialist", "x".repeat(65), "ş".repeat(33), null, 3])
    assert.equal(SpaceList.validName(name), false, String(name))
})

test("Lua literals escape backslash and double quote and refuse control characters", () => {
  assert.equal(SpaceList.luaString("orbit-app"), "\"orbit-app\"")
  assert.equal(SpaceList.luaString("a\"b\\c"), "\"a\\\"b\\\\c\"")
  assert.equal(SpaceList.luaString("a\nb"), "")
})

test("switch expressions name the folder only when it is not ~/Work/<name>", () => {
  assert.equal(SpaceList.switchExpression("", "", WORK), "o.spaces.home()")
  assert.equal(SpaceList.switchExpression("orbit-app", WORK + "/orbit-app", WORK), "o.spaces.switch(\"orbit-app\")")
  assert.equal(SpaceList.switchExpression("orbit-app", "", WORK), "o.spaces.switch(\"orbit-app\")")
  assert.equal(SpaceList.switchExpression("dots", HOME + "/.config", WORK), "o.spaces.switch(\"dots\", \"/home/user/.config\")")
  assert.equal(SpaceList.switchExpression("say \"hi\"", "/tmp/a\\b", WORK), "o.spaces.switch(\"say \\\"hi\\\"\", \"/tmp/a\\\\b\")")
  assert.equal(SpaceList.switchExpression("a:b", "", WORK), "")
  assert.equal(SpaceList.switchExpression("ok", "/tmp/a\nb", WORK), "")
})

test("a workspace belongs to a space only when it is named <space>:<N> with a negative id", () => {
  assert.equal(SpaceList.spaceOfWorkspace(-1337, "orbit-app:3"), "orbit-app")
  assert.equal(SpaceList.spaceOfWorkspace(-1338, "name:orbit-app:13"), "orbit-app")
  assert.equal(SpaceList.spaceOfWorkspace(-1339, "a:b:12"), "a:b")
  assert.equal(SpaceList.spaceOfWorkspace(4, "4"), "")
  assert.equal(SpaceList.spaceOfWorkspace(7, "orbit-app:7"), "")
  assert.equal(SpaceList.spaceOfWorkspace(-98, "special:scratchpad"), "")
  assert.equal(SpaceList.spaceOfWorkspace(-97, "special:7"), "")
  assert.equal(SpaceList.spaceOfWorkspace(-1340, "notes"), "")
})

test("a missing or broken state file is home with no spaces", () => {
  for (const raw of ["", "not json", "[]", "null", "{\"spaces\": []}"]) {
    const state = SpaceList.parseState(raw)
    assert.deepEqual(state, { current: "", previous: "", spaces: [], attention: [] }, raw)
  }
})

test("state spaces keep their folder, last use, colour and icon, and bad entries are dropped", () => {
  // Written out by hand: an object literal would take __proto__ as its prototype.
  const state = SpaceList.parseState(`{"version": 1, "current": "orbit-app", "previous": "a:b", "spaces": {
    "orbit-app": {"dir": "${WORK}/orbit-app", "lastSlot": 2, "lastUsed": 1796020075, "color": "#ABCDEF", "icon": "󰈲"},
    "__proto__": {"dir": "${WORK}/__proto__", "lastUsed": 5, "color": "bright_blue"},
    "bad:name": {"dir": "/x", "lastUsed": 9},
    "relative": {"dir": "Work/relative", "lastUsed": "soon", "color": "url(x)", "icon": "a\\nb"},
    "broken": 42
  }}`)
  assert.equal(state.current, "orbit-app")
  assert.equal(state.previous, "")
  assert.deepEqual(state.spaces.map(space => space.name).sort(), ["__proto__", "orbit-app", "relative"])
  const orbit = state.spaces.find(space => space.name === "orbit-app")
  assert.equal(orbit.color, "#abcdef")
  assert.equal(orbit.icon, "󰈲")
  assert.equal(state.spaces.find(space => space.name === "__proto__").color, "bright_blue")
  const relative = state.spaces.find(space => space.name === "relative")
  assert.equal(relative.dir, "")
  assert.equal(relative.lastUsed, 0)
  assert.equal(relative.color, "")
  assert.equal(relative.icon, "")
  assert.equal({}.dir, undefined)
})

test("icons are a glyph or two, never long text", () => {
  assert.equal(SpaceList.validIcon(" 🚀 "), "🚀")
  assert.equal(SpaceList.validIcon("x".repeat(17)), "")
  assert.equal(SpaceList.validIcon(7), "")
})

test("only the spaces in spaces.lua show, in its order, then Home", () => {
  const list = items({ state: stateOf({ previous: "notes", spaces: CONFIGURED }) })
  assert.deepEqual(keys(list), ["Acme", "Orbit", "Personal", "<home>"])

  const personal = list.find(item => item.key === "Personal")
  assert.equal(personal.path, "~")
  assert.equal(personal.expression, "o.spaces.switch(\"Personal\", \"/home/user\")")
  assert.equal(list.find(item => item.key === "Acme").expression, "o.spaces.switch(\"Acme\")")
  assert.equal(list.find(item => item.home).expression, "o.spaces.home()")
})

test("a space spaces.lua doesn't name shows only while it is open or on screen, after the named ones", () => {
  const state = stateOf({ spaces: CONFIGURED })
  assert.deepEqual(keys(items({ state, openSpaces: ["notes", "Acme"] })), ["Acme", "Orbit", "Personal", "notes", "<home>"])
  assert.deepEqual(keys(items({ state, current: "orbit-app", openSpaces: ["orbit-app"] })), ["Acme", "Orbit", "Personal", "orbit-app", "<home>"])
  // Open but unknown to the state file: still reachable, in ~/Work.
  const list = items({ state, openSpaces: ["fresh"] })
  assert.deepEqual(keys(list), ["Acme", "Orbit", "Personal", "fresh", "<home>"])
  assert.equal(list.find(item => item.key === "fresh").path, "~/Work/fresh")
})

test("with nothing configured there is only Home", () => {
  assert.deepEqual(keys(items({ state: stateOf({ spaces: { "orbit-app": { lastUsed: 5 } } }) })), ["<home>"])
  assert.deepEqual(keys(items({})), ["<home>"])
})

test("the first nine spaces take the number keys 1-9 and Home takes 0", () => {
  const spaces = {}
  for (let i = 1; i <= 11; i++) spaces["p" + String(i).padStart(2, "0")] = { lastUsed: 0, pinned: i }
  const list = items({ state: stateOf({ spaces }) })
  assert.deepEqual(list.map(item => item.number), [1, 2, 3, 4, 5, 6, 7, 8, 9, -1, -1, 0])
  assert.equal(SpaceList.numberIndex(list, 3), 2)
  assert.equal(SpaceList.numberIndex(list, 0), 11)
  assert.equal(SpaceList.numberIndex(list, 10), -1)
})

test("the cursor starts where o.spaces.back() would go", () => {
  const spaces = CONFIGURED
  // In Acme, having come from Orbit.
  let list = items({ state: stateOf({ current: "Acme", previous: "Orbit", spaces }), current: "Acme", openSpaces: ["Acme"] })
  assert.equal(list[SpaceList.initialIndex(list)].key, "Orbit")
  assert.equal(list.find(item => item.key === "Acme").current, true)

  // In Acme, having come from home, or with previous naming Acme itself: Home.
  for (const previous of ["", "Acme"]) {
    list = items({ state: stateOf({ current: "Acme", previous, spaces }), current: "Acme" })
    assert.equal(list[SpaceList.initialIndex(list)].home, true, previous)
  }

  // At home, having left Personal: Personal.
  list = items({ state: stateOf({ previous: "Personal", spaces }) })
  assert.equal(list[SpaceList.initialIndex(list)].key, "Personal")
  assert.equal(list.find(item => item.home).current, true)
  assert.equal(list.filter(item => item.current).length, 1)

  // At home with nowhere to go back to: the first project.
  list = items({ state: stateOf({ spaces }) })
  assert.equal(SpaceList.initialIndex(list), 0)
})

test("the live current space wins over the state file", () => {
  const list = items({ state: stateOf({ current: "Personal", spaces: CONFIGURED }), current: "Acme" })
  assert.equal(list.find(item => item.key === "Acme").current, true)
  assert.equal(list.find(item => item.key === "Personal").current, false)
})

test("theme colours are read from colors.toml, junk and all", () => {
  const palette = SpaceList.parseThemeColors("mode = \"light\"\n  Blue = '#AABBCC' # comment\nbad = \"#12345\"\nlong = \"#1234567\"\n__proto__ = \"#010203\"\n")
  assert.equal(palette["c:blue"], "#aabbcc")
  assert.equal(palette["c:bad"], undefined)
  assert.equal(palette["c:long"], undefined)
  assert.equal(palette["c:__proto__"], "#010203")
  assert.equal(Object.getPrototypeOf(palette), Object.prototype)
})

test("a space takes its own colour, a theme colour it names, or the theme's next colour in turn", () => {
  const spaces = {
    a: { pinned: 1 },
    b: { pinned: 2, color: "#ff0000" },
    c: { pinned: 3, color: "bright_blue" },
    d: { pinned: 4, color: "chartreuse" },
    e: { pinned: 5 }, f: { pinned: 6 }, g: { pinned: 7 }, h: { pinned: 8 }
  }
  const list = items({ state: stateOf({ spaces }) })
  const color = key => list.find(item => item.key === key).color
  assert.equal(color("a"), "#3f6aa3") // blue, the first in turn
  assert.equal(color("b"), "#ff0000")
  assert.equal(color("c"), "#4d7bb8")
  // An unknown name falls back to its turn: 4th of blue, magenta, green, orange, cyan, red.
  assert.equal(color("d"), "#b0642a")
  assert.equal(color("e"), "#2f7f84")
  assert.equal(color("f"), "#b4494d")
  // Past the theme's colours, the turn comes round again.
  assert.equal(color("g"), "#3f6aa3")
  assert.equal(SpaceList.spaceColor("", 0, {}, "#888888"), "#888888")
})

test("a card's initial is its name's first letter, upper case", () => {
  assert.equal(SpaceList.monogram("nimbus"), "N")
  assert.equal(SpaceList.monogram(".dotfiles"), "D")
  assert.equal(SpaceList.monogram("😀 fun"), "😀")
  assert.equal(SpaceList.monogram(""), "")
  const list = items({ state: stateOf({ spaces: CONFIGURED }) })
  assert.deepEqual(list.map(item => item.initial), ["A", "O", "P", ""])
})

test("filtering ranks whole names, prefixes, word starts, substrings, then letters in order", () => {
  const names = ["omarchy-light-theme", "omarchy", "chat", "vistalab", "my-site", "snapshots", "space-jam", "store"]
  const list = names.map(name => ({ key: name, name: name, home: false }))
  assert.deepEqual(SpaceList.filterItems(list, "omarchy").map(item => item.key), ["omarchy", "omarchy-light-theme"])
  assert.deepEqual(SpaceList.filterItems(list, "site").map(item => item.key), ["my-site"])
  assert.deepEqual(SpaceList.filterItems(list, "st").map(item => item.key), ["store", "vistalab", "snapshots", "my-site"])
  assert.deepEqual(SpaceList.filterItems(list, "SJ").map(item => item.key), ["space-jam"])
  assert.deepEqual(SpaceList.filterItems(list, "zzz"), [])
  assert.deepEqual(SpaceList.filterItems(list, "  ").map(item => item.key), names)
})

test("typing jumps to the best match; Home answers to its label and to home", () => {
  const list = items({ state: stateOf({ spaces: CONFIGURED }) })
  assert.equal(SpaceList.matchIndex(list, "o", "Home"), 1)
  assert.equal(SpaceList.matchIndex(list, "per", "Home"), 2)
  assert.equal(SpaceList.matchIndex(list, "home", "Home"), 3)
  assert.equal(SpaceList.matchIndex(list, "hj", "Hjem"), 3)
  assert.equal(SpaceList.matchIndex(list, "zzz", "Home"), -1)
  assert.equal(SpaceList.matchIndex(list, " ", "Home"), -1)
})

test("open apps are grouped by space, each app once, in the order it came", () => {
  const grouped = SpaceList.groupWindows([
    { space: "Acme", appId: "chromium" },
    { space: "", appId: "foot" },
    { space: "Acme", appId: "dev.zed.Zed" },
    { space: "Acme", appId: "chromium" },
    { space: "__proto__", appId: "foot" },
    { space: "Acme", appId: "bad\nid" },
    { appId: "nowhere" },
    null
  ])
  assert.deepEqual(grouped["s:Acme"], [{ appId: "chromium", count: 2 }, { appId: "dev.zed.Zed", count: 1 }, { appId: "", count: 1 }])
  assert.deepEqual(grouped["s:"], [{ appId: "foot", count: 1 }])
  assert.deepEqual(grouped["s:__proto__"], [{ appId: "foot", count: 1 }])
  assert.equal(Object.getPrototypeOf(grouped), Object.prototype)
})

test("markup-shaped names stay plain strings all the way to the card", () => {
  const name = "<img src=\"tracker.invalid\">"
  const list = items({ state: SpaceList.parseState(`{"spaces": {${JSON.stringify(name)}: {"pinned": 1}}}`) })
  const card = list.find(item => item.key === name)
  assert.equal(card.name, name)
  assert.equal(card.path, "~/Work/" + name)
  assert.equal(card.initial, "<")
  assert.equal(card.expression, "o.spaces.switch(\"<img src=\\\"tracker.invalid\\\">\")")
})

test("every Text in the switcher renders plain text", () => {
  const qml = fs.readFileSync(path.join(__dirname, "..", "Spaces.qml"), "utf8")
  const texts = qml.match(/^\s*Text \{[\s\S]*?^\s*\}/gm) || []
  assert.ok(texts.length >= 10)
  for (const block of texts) assert.match(block, /textFormat: Text\.PlainText/, block)
})

test("the demo is made-up projects in their own folders, with apps open in three and Home", () => {
  const demo = SpaceList.demoInput(HOME, WORK)
  const list = items({ state: demo.state, current: demo.current, openSpaces: demo.openSpaces })
  assert.deepEqual(keys(list), ["Acme Corp", "Orbit", "Side Project", "Personal", "<home>"])
  assert.equal(list[SpaceList.initialIndex(list)].key, "Orbit")
  assert.equal(list.find(item => item.current).key, "Acme Corp")
  assert.deepEqual(list.map(item => item.icon !== ""), [false, false, true, true, false])
  const apps = SpaceList.groupWindows(demo.windows)
  assert.deepEqual(Object.keys(apps).sort(), ["s:", "s:Acme Corp", "s:Orbit", "s:Personal"])
  for (const space of demo.state.spaces) assert.ok(space.dir === HOME || space.dir.startsWith(WORK + "/"), space.dir)
})

test("images are absolute paths, as the core resolves them from ~ and the project folder", () => {
  assert.equal(SpaceList.validImage(WORK + "/acme/public/favicon.png"), WORK + "/acme/public/favicon.png")
  for (const bad of ["public/favicon.png", "~/logo.png", "/a\nb.png", "", 7, null, "/" + "x".repeat(4096)])
    assert.equal(SpaceList.validImage(bad), "", String(bad))
  const state = stateOf({ spaces: { Acme: { pinned: 1, image: WORK + "/acme/logo.svg" }, Orbit: { pinned: 2, image: "logo.svg" } } })
  const list = items({ state })
  assert.equal(list.find(item => item.key === "Acme").image, WORK + "/acme/logo.svg")
  assert.equal(list.find(item => item.key === "Orbit").image, "")
  assert.equal(list.find(item => item.home).image, "")
})

test("the demo's Orbit wears the sample logo that ships in examples/", () => {
  const demo = SpaceList.demoInput(HOME, WORK, "/plugins/project-spaces")
  const images = demo.state.spaces.map(space => space.image)
  assert.deepEqual(images, ["", "/plugins/project-spaces/examples/orbit.svg", "", ""])
  assert.ok(fs.existsSync(path.join(__dirname, "..", "examples", "orbit.svg")))
})

test("spaces marked for attention show on their cards, but never the one you're in", () => {
  const state = SpaceList.parseState(JSON.stringify({ current: "Acme", previous: "", spaces: CONFIGURED,
    attention: { "": true, Orbit: true, Acme: true, "bad:name": true, Personal: "yes" } }))
  assert.deepEqual(state.attention.slice().sort(), ["", "Acme", "Orbit"])
  const list = items({ state, current: "Acme" })
  const marked = list.filter(item => item.attention).map(item => item.home ? "<home>" : item.key)
  assert.deepEqual(marked, ["Orbit", "<home>"])
  assert.deepEqual(SpaceList.parseState(JSON.stringify({ attention: ["Acme"] })).attention, [])
})
