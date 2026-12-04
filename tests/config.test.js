// hypr/spaces.lua reading spaces.lua, with stand-ins for Hyprland's hl and
// Omarchy's o: which projects get their own copy of which apps, as apps.json
// tells bin/project-spaces-app.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const os = require("node:os")
const path = require("node:path")
const { execFileSync } = require("node:child_process")

const MODULE = path.join(__dirname, "..", "hypr", "spaces.lua")
const LUA = ["lua5.5", "lua5.4", "lua"].find(name => {
  try {
    execFileSync("sh", ["-c", "command -v " + name], { stdio: "ignore" })
    return true
  } catch (error) {
    return false
  }
})

// Every hl and o call is accepted and does nothing, except that commands the
// module would run are printed instead.
const HARNESS = `
local anything
anything = setmetatable({}, {
  __index = function(_, key) if type(key) ~= "number" then return anything end end,
  __call = function() return anything end,
  __concat = function() return "" end,
  __len = function() return 0 end,
  __lt = function() return false end,
  __le = function() return false end,
})
local function stand_in(fields)
  return setmetatable(fields, { __index = function(_, key) return anything end })
end
o = stand_in({
  shell_quote = function(text) return "'" .. tostring(text):gsub("'", "'\\\\''") .. "'" end,
  notify = function(text) return "notify " .. tostring(text) end,
})
hl = stand_in({
  exec_cmd = function(command) if type(command) == "string" then print("exec " .. command) end end,
})
dofile(arg[1])
`

const made = []
test.after(() => {
  for (const root of made) fs.rmSync(root, { recursive: true, force: true })
})

function load(config) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "project-spaces-config-"))
  made.push(home)
  fs.mkdirSync(path.join(home, ".config/omarchy-spaces"), { recursive: true })
  fs.mkdirSync(path.join(home, ".local/state/omarchy-spaces"), { recursive: true })
  fs.writeFileSync(path.join(home, ".config/omarchy-spaces/spaces.lua"), config)
  const harness = path.join(home, "harness.lua")
  fs.writeFileSync(harness, HARNESS)

  const env = Object.assign({}, process.env, { HOME: home })
  for (const name of ["XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"]) {
    delete env[name]
  }
  const output = execFileSync(LUA, [harness, MODULE], { env, encoding: "utf8" })
  const apps = JSON.parse(fs.readFileSync(path.join(home, ".local/state/omarchy-spaces/apps.json"), "utf8"))
  const notes = output.split("\n").filter(line => line.startsWith("exec notify "))
  return { apps, notes }
}

test("apps at the top of spaces.lua give every project its own copy, unless it lists its own", { skip: !LUA }, () => {
  const { apps, notes } = load(`
    local notes = { id = "notes", class = "notes", data = { "~/.config/notes" } }
    return {
      apps = { "t3code" },
      { name = "Orbit", dir = "~/Work/orbit" },
      { name = "Brand New", dir = "~/Work/brand-new" },
      { name = "Acme", dir = "~/Work/acme", apps = { notes } },
      { name = "Personal", dir = "~", apps = {} },
    }
  `)
  assert.deepEqual(apps.spaces, { Orbit: ["t3code"], "Brand New": ["t3code"], Acme: ["notes"] })
  assert.deepEqual(Object.keys(apps.recipes).sort(), ["notes", "t3code"])
  assert.equal(apps.recipes.t3code.class, "com.t3tools.T3Code")
  assert.deepEqual(notes, [])
})

test("without apps at the top, only projects that list apps have copies", { skip: !LUA }, () => {
  const { apps } = load(`
    return {
      { name = "Orbit", dir = "~/Work/orbit", apps = { "t3code" } },
      { name = "Acme", dir = "~/Work/acme" },
    }
  `)
  assert.deepEqual(apps.spaces, { Orbit: ["t3code"] })
})

test("an app without a recipe is reported once, however many projects get it", { skip: !LUA }, () => {
  const { apps, notes } = load(`
    return {
      apps = { "t3code", "nonesuch" },
      { name = "Orbit", dir = "~/Work/orbit" },
      { name = "Acme", dir = "~/Work/acme", apps = { "nonesuch" } },
    }
  `)
  assert.deepEqual(apps.spaces, { Orbit: ["t3code"] })
  assert.equal(notes.length, 1)
  assert.match(notes[0], /no recipe for nonesuch;/)
})
