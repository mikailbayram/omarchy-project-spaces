// Where hypr/spaces.lua puts a browser an agent opens, with stand-ins for
// Hyprland's hl and Omarchy's o that hold one monitor's workspaces and windows.
// The browser is a real process, started with the flag agents' browser tools
// use and in the folder its agent works in, under this test's process, which
// plays the window that started it.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const os = require("node:os")
const path = require("node:path")
const { execFileSync, spawn } = require("node:child_process")

const MODULE = path.join(__dirname, "..", "hypr", "spaces.lua")
const LUA = ["lua5.5", "lua5.4", "lua"].find(name => {
  try {
    execFileSync("sh", ["-c", "command -v " + name], { stdio: "ignore" })
    return true
  } catch (error) {
    return false
  }
})

const HARNESS = `
local scenario = dofile(arg[2])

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
  return setmetatable(fields, { __index = function() return anything end })
end

local monitor = { name = "eDP-1", is_mirror = false }
local workspaces, by_name, by_id = {}, {}, {}
for _, spec in ipairs(scenario.workspaces) do
  local workspace = { id = spec.id, name = spec.name, special = false, windows = 0, monitor = monitor, has_fullscreen = false }
  workspaces[#workspaces + 1] = workspace
  by_name[spec.name] = workspace
  by_id[spec.id] = workspace
end
monitor.active_workspace = by_name[scenario.active]

local windows = {}
for index, spec in ipairs(scenario.windows) do
  local workspace = by_name[spec.workspace]
  workspace.windows = workspace.windows + 1
  windows[#windows + 1] = {
    address = spec.address, pid = spec.pid, class = spec.class, title = spec.title or "",
    workspace = workspace, monitor = monitor, floating = false, focus_history_id = index,
  }
end

local handlers = {}
hl = stand_in({
  on = function(event, fn)
    handlers[event] = handlers[event] or {}
    table.insert(handlers[event], fn)
  end,
  get_windows = function() return windows end,
  get_window = function(selector)
    for _, window in ipairs(windows) do
      if "address:" .. window.address == selector then return window end
    end
  end,
  get_monitors = function() return { monitor } end,
  get_active_monitor = function() return monitor end,
  get_active_window = function() return nil end,
  get_workspaces = function() return workspaces end,
  get_workspace = function(selector)
    local name = selector:match("^name:(.+)$")
    if name then return by_name[name] end
    return by_id[tonumber(selector)]
  end,
  dispatch = function(dispatcher)
    if type(dispatcher) == "table" and dispatcher.move then
      print("move " .. dispatcher.move.workspace)
    end
  end,
  dsp = {
    window = stand_in({
      move = function(args) return { move = args } end,
      set_prop = function(args) return { prop = args } end,
    }),
    focus = function(args) return { focus = args } end,
  },
  timer = function() end,
  exec_cmd = function(command) if type(command) == "string" then print("exec " .. command) end end,
})
o = stand_in({
  shell_quote = function(text) return "'" .. tostring(text):gsub("'", "'\\\\''") .. "'" end,
  notify = function(text) return "notify " .. tostring(text) end,
  bind_commands = {},
  bind_expressions = {},
  workspaces = stand_in({
    workspace_id = function(_, slot) return slot end,
    focus = function() return function() end end,
    move_window = function() return function() end end,
    reconcile = function() end,
  }),
})

dofile(arg[1])

for _, fn in ipairs(handlers["window.open"] or {}) do
  fn(hl.get_window("address:" .. scenario.open))
end
`

const made = []
const started = []
test.after(() => {
  for (const child of started) child.kill()
  for (const root of made) fs.rmSync(root, { recursive: true, force: true })
})

function luaLiteral(value) {
  if (Array.isArray(value)) return "{" + value.map(luaLiteral).join(",") + "}"
  if (value && typeof value === "object") {
    return "{" + Object.entries(value).map(([key, item]) => "[" + JSON.stringify(key) + "]=" + luaLiteral(item)).join(",") + "}"
  }
  return JSON.stringify(value)
}

function home() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "project-spaces-placement-"))
  made.push(root)
  for (const dir of [".config/omarchy-spaces", ".local/state/omarchy-spaces"]) {
    fs.mkdirSync(path.join(root, dir), { recursive: true })
  }
  return root
}

// A browser an agent drives, as far as /proc tells: the flag in its command
// line, its agent's folder in PWD, and this process above it.
async function browser(folder) {
  const child = spawn(process.execPath, ["-e", "setTimeout(() => {}, 60000)", "--", "--remote-debugging-pipe"], {
    env: Object.assign({}, process.env, { PWD: folder }),
    stdio: "ignore",
  })
  started.push(child)
  await new Promise((resolve, reject) => {
    child.once("spawn", resolve)
    child.once("error", reject)
  })
  return child.pid
}

// Opens the browser's window in front of you, on `active`, and returns where
// spaces.lua sent it, the notes it showed and its placements log.
async function open(root, { config, workspaces, active, windows = [], folder }) {
  fs.writeFileSync(path.join(root, ".config/omarchy-spaces/spaces.lua"), config)
  const pid = await browser(folder)
  const scenario = path.join(root, "scenario.lua")
  fs.writeFileSync(scenario, "return " + luaLiteral({
    workspaces,
    active,
    windows: windows.concat([{ address: "b0", pid, class: "chromium", title: "about:blank", workspace: active }]),
    open: "b0",
  }))
  const harness = path.join(root, "harness.lua")
  fs.writeFileSync(harness, HARNESS)

  const env = Object.assign({}, process.env, { HOME: root })
  for (const name of ["XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"]) delete env[name]
  const output = execFileSync(LUA, [harness, MODULE, scenario], { env, encoding: "utf8" })
  const lines = output.split("\n")
  const log = path.join(root, ".local/state/omarchy-spaces/placements.log")
  return {
    moves: lines.filter(line => line.startsWith("move ")).map(line => line.slice(5)),
    notes: lines.filter(line => line.startsWith("exec notify ")),
    log: fs.existsSync(log) ? fs.readFileSync(log, "utf8") : "",
  }
}

const CONFIG = `
  return {
    { name = "Orbit", dir = "~/Work/orbit" },
    { name = "Acme", dir = "~/Work/acme", apps = { "t3code" } },
    { name = "Personal", dir = "~" },
  }
`

// Orbit:1 is in front of you; each project has a workspace with a window on it.
const WORKSPACES = [
  { id: -10, name: "Orbit:1" },
  { id: -11, name: "Orbit:2" },
  { id: -12, name: "Acme:1" },
  { id: -13, name: "Personal:1" },
]

function window(address, workspace, extra) {
  return Object.assign({ address, pid: 1, class: "foot", workspace }, extra)
}

test("an agent working outside every project's folder opens its browser at home, not where its terminal is", { skip: !LUA }, async () => {
  const root = home()
  const { moves, notes, log } = await open(root, {
    config: CONFIG,
    workspaces: WORKSPACES,
    active: "Orbit:1",
    windows: [window("t1", "Orbit:2", { pid: process.pid }), window("a1", "Acme:1"), window("p1", "Personal:1")],
    folder: path.join(root, "Work/side-project"),
  })
  assert.deepEqual(moves, ["1"])
  assert.deepEqual(notes, [])
  assert.match(log, /chromium "about:blank": Orbit:1 -> 1, an agent's browser, working in ~\/Work\/side-project\n$/)
})

test("an agent working in a project's folder opens its browser there, wherever it was started", { skip: !LUA }, async () => {
  const root = home()
  const { moves } = await open(root, {
    config: CONFIG,
    workspaces: WORKSPACES,
    active: "Orbit:1",
    windows: [window("t1", "Orbit:2", { pid: process.pid }), window("a1", "Acme:1")],
    folder: path.join(root, "Work/acme/web"),
  })
  assert.deepEqual(moves, ["name:Acme:2"])
})

test("a git worktree of a project's repository counts as the project's folder", { skip: !LUA }, async () => {
  const root = home()
  fs.mkdirSync(path.join(root, "Work/acme/.git/worktrees"), { recursive: true })
  const absolute = path.join(root, ".t3/worktrees/acme/feature")
  const relative = path.join(root, "trees/acme-fix")
  for (const dir of [absolute, relative]) fs.mkdirSync(path.join(dir, "src"), { recursive: true })
  fs.writeFileSync(path.join(absolute, ".git"), "gitdir: " + path.join(root, "Work/acme/.git/worktrees/feature") + "\n")
  fs.writeFileSync(path.join(relative, ".git"), "gitdir: ../../Work/acme/.git/worktrees/acme-fix\n")

  for (const dir of [absolute, relative]) {
    const { moves } = await open(root, {
      config: CONFIG,
      workspaces: WORKSPACES,
      active: "Orbit:1",
      windows: [window("t1", "Orbit:2", { pid: process.pid })],
      folder: path.join(dir, "src"),
    })
    assert.deepEqual(moves, ["name:Acme:1"])
  }
})

test("the T3 Code everywhere else shares doesn't make an agent's browser its project's", { skip: !LUA }, async () => {
  const root = home()
  const shared = window("s1", "Orbit:2", { pid: process.pid, class: "com.t3tools.T3Code" })
  const outside = await open(root, {
    config: CONFIG,
    workspaces: WORKSPACES,
    active: "Orbit:1",
    windows: [shared],
    folder: path.join(root, "Work/notes-app"),
  })
  assert.deepEqual(outside.moves, ["1"])

  const inside = await open(root, {
    config: CONFIG,
    workspaces: WORKSPACES,
    active: "Orbit:1",
    windows: [shared],
    folder: path.join(root, "Work/orbit"),
  })
  assert.deepEqual(inside.moves, ["name:Orbit:3"])
})

test("a project whose folder is home keeps an agent started there, wherever it works", { skip: !LUA }, async () => {
  const root = home()
  const { moves } = await open(root, {
    config: CONFIG,
    workspaces: WORKSPACES,
    active: "Orbit:1",
    windows: [window("t1", "Personal:1", { pid: process.pid })],
    folder: path.join(root, "Work/side-project"),
  })
  assert.deepEqual(moves, ["name:Personal:2"])
})

test("an agent with no window above it, outside every project, doesn't open its browser in the project you're in", { skip: !LUA }, async () => {
  const root = home()
  const { moves } = await open(root, {
    config: CONFIG,
    workspaces: WORKSPACES,
    active: "Orbit:1",
    windows: [window("t1", "Orbit:2")],
    folder: path.join(root, "Work/side-project"),
  })
  assert.deepEqual(moves, ["1"])
})
