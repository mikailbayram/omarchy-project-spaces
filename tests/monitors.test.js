// What hypr/spaces.lua does with a project's workspaces when a monitor is
// unplugged or plugged in. A stand-in for Hyprland moves an unplugged monitor's
// workspaces as Hyprland does, runs on a stand-in output while no monitor is
// connected, and drops empty workspaces nobody looks at. A stand-in for
// Omarchy's reconcile puts each monitor on a numbered workspace of its own and
// focuses the window you were on again, as the real one does.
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

const HARNESS = `
local module_path, scenario_path = arg[1], arg[2]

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

local handlers = {}
local monitors, workspaces, windows = {}, {}, {}
local focused_monitor, focused_window = nil, nil
local next_named = -1337
local monitor_count = 0

local function find_monitor(name)
  for _, monitor in ipairs(monitors) do
    if monitor.name == name then return monitor end
  end
end

local function find_window(address)
  address = tostring(address):gsub("^address:", "")
  for _, window in ipairs(windows) do
    if window.address == address then return window end
  end
end

local function find_workspace(selector)
  if type(selector) == "number" then
    for _, workspace in ipairs(workspaces) do
      if workspace.id == selector then return workspace end
    end
    return nil
  end
  local name = tostring(selector):match("^name:(.+)$")
  if name then
    for _, workspace in ipairs(workspaces) do
      if workspace.name == name then return workspace end
    end
    return nil
  end
  return find_workspace(tonumber(selector))
end

local function visible(workspace)
  for _, monitor in ipairs(monitors) do
    if monitor.active_workspace == workspace then return true end
  end
  return false
end

-- Hyprland drops an empty workspace once no monitor shows it.
local function sweep()
  for _, workspace in ipairs(workspaces) do
    workspace.windows = 0
  end
  for _, window in ipairs(windows) do
    window.workspace.windows = window.workspace.windows + 1
  end
  local kept = {}
  for _, workspace in ipairs(workspaces) do
    if workspace.windows > 0 or visible(workspace) then kept[#kept + 1] = workspace end
  end
  workspaces = kept
end

local function create(selector, monitor)
  local name = tostring(selector):match("^name:(.+)$")
  local workspace
  if name then
    workspace = { id = next_named, name = name }
    next_named = next_named - 1
  else
    workspace = { id = tonumber(selector), name = tostring(tonumber(selector)) }
  end
  workspace.special = false
  workspace.has_fullscreen = false
  workspace.windows = 0
  workspace.monitor = monitor
  workspaces[#workspaces + 1] = workspace
  return workspace
end

local function lowest_free()
  local id = 1
  while find_workspace(id) do id = id + 1 end
  return id
end

-- What a monitor shows when its workspace is moved away: another one on it,
-- or a new one under the lowest free number.
local function fallback(monitor)
  for _, workspace in ipairs(workspaces) do
    if workspace.monitor == monitor then return workspace end
  end
  return create(lowest_free(), monitor)
end

local function show_on(monitor, workspace)
  if workspace.monitor ~= monitor then
    local old = workspace.monitor
    workspace.monitor = monitor
    if old and old.active_workspace == workspace then old.active_workspace = fallback(old) end
  end
  monitor.active_workspace = workspace
  sweep()
end

local function focus_monitor(monitor)
  focused_monitor = monitor
  local window = focused_window and find_window(focused_window.address)
  if not window or window.workspace ~= monitor.active_workspace then
    focused_window = nil
    for _, candidate in ipairs(windows) do
      if candidate.workspace == monitor.active_workspace then focused_window = candidate end
    end
  end
end

local function new_monitor(name, block)
  monitor_count = monitor_count + 1
  local monitor = { name = name, block = block, id = monitor_count, is_mirror = false, description = name }
  function monitor:set_workspace(args)
    local workspace = find_workspace("name:" .. tostring(args.workspace))
    if workspace then show_on(self, workspace) end
  end
  return setmetatable(monitor, {
    __index = function(self, key) if key == "focused" then return focused_monitor == self end end,
  })
end

local function new_window(address, workspace)
  local window = {
    address = address, pid = 1, class = "chromium", title = address, floating = false,
    focus_history_id = #windows, workspace = workspace,
  }
  setmetatable(window, {
    __index = function(self, key) if key == "monitor" then return rawget(self, "workspace").monitor end end,
  })
  windows[#windows + 1] = window
  sweep()
  return window
end

local function dispatch(order)
  if type(order) ~= "table" then return end
  local args = order.args or {}
  if order.kind == "focus" then
    if args.window then
      local window = find_window(args.window)
      if window then
        show_on(window.workspace.monitor, window.workspace)
        focused_monitor = window.workspace.monitor
        focused_window = window
      end
    elseif args.monitor then
      local monitor = find_monitor(args.monitor)
      if monitor then focus_monitor(monitor) end
    elseif args.workspace then
      local workspace = find_workspace(args.workspace)
      local monitor = (workspace and workspace.monitor) or focused_monitor
      show_on(monitor, workspace or create(args.workspace, monitor))
      focus_monitor(monitor)
    end
  elseif order.kind == "window.move" then
    local window = find_window(args.window)
    if window then
      local workspace = find_workspace(args.workspace) or create(args.workspace, focused_monitor)
      window.workspace = workspace
      sweep()
      if args.follow then
        show_on(workspace.monitor, workspace)
        focused_monitor = workspace.monitor
        focused_window = window
      end
    end
  elseif order.kind == "workspace.move" then
    local workspace = find_workspace(args.workspace)
    local monitor = find_monitor(args.monitor)
    if workspace and monitor and workspace.monitor ~= monitor then
      local old = workspace.monitor
      local was_shown = old and old.active_workspace == workspace
      workspace.monitor = monitor
      if was_shown then
        old.active_workspace = fallback(old)
        if focused_monitor == old then monitor.active_workspace = workspace end
      end
      sweep()
    end
  elseif order.kind == "workspace.rename" then
    local workspace = find_workspace(args.workspace)
    if workspace and args.name then workspace.name = args.name end
  end
end

hl = stand_in({
  on = function(event, fn)
    handlers[event] = handlers[event] or {}
    table.insert(handlers[event], fn)
  end,
  get_monitors = function()
    local list = {}
    for index, monitor in ipairs(monitors) do list[index] = monitor end
    return list
  end,
  get_monitor = function(name) return find_monitor(name) end,
  get_active_monitor = function() return focused_monitor end,
  get_active_window = function() return focused_window and find_window(focused_window.address) end,
  get_workspaces = function()
    local list = {}
    for index, workspace in ipairs(workspaces) do list[index] = workspace end
    return list
  end,
  get_workspace = function(selector) return find_workspace(selector) end,
  get_windows = function()
    local list = {}
    for index, window in ipairs(windows) do list[index] = window end
    return list
  end,
  get_window = function(selector) return find_window(selector) end,
  dispatch = dispatch,
  dsp = {
    focus = function(args) return { kind = "focus", args = args } end,
    window = stand_in({
      move = function(args) return { kind = "window.move", args = args } end,
      set_prop = function() return { kind = "none" } end,
    }),
    workspace = stand_in({
      move = function(args) return { kind = "workspace.move", args = args } end,
      rename = function(args) return { kind = "workspace.rename", args = args } end,
    }),
  },
  timer = function() end,
  animation = function() end,
  exec_cmd = function(command)
    if type(command) == "string" and command:find("^notify ") then print("exec " .. command) end
  end,
})

-- Omarchy's reconcile, as far as a space's workspaces see it: every monitor
-- not on a numbered workspace of its own block goes to the lowest of those,
-- and the window you were on is focused again.
local function omarchy_reconcile(added, gone)
  local list = {}
  for _, monitor in ipairs(monitors) do
    if monitor.name ~= gone then list[#list + 1] = monitor end
  end
  if #list == 0 then return end
  local window = hl.get_active_window()
  for _, monitor in ipairs(list) do
    local active = monitor.active_workspace
    if not (active and active.id > 0 and (active.id - 1) // 10 == monitor.block) then
      local id = monitor.block * 10 + 1
      for _, workspace in ipairs(workspaces) do
        if workspace.id > 0 and (workspace.id - 1) // 10 == monitor.block and workspace.monitor == monitor
          and workspace.id < id then
          id = workspace.id
        end
      end
      show_on(monitor, find_workspace(id) or create(id, monitor))
    end
  end
  if window and find_window(window.address) then
    hl.dispatch(hl.dsp.focus({ window = "address:" .. window.address }))
  end
end

o = stand_in({
  shell_quote = function(text) return "'" .. tostring(text):gsub("'", "'\\\\''") .. "'" end,
  notify = function(text) return "notify " .. tostring(text) end,
  bind_commands = {},
  bind_expressions = {},
  workspaces = stand_in({
    workspace_id = function(monitor, slot) return monitor.block * 10 + slot end,
    focus = function() return function() end end,
    move_window = function() return function() end end,
    reconcile = omarchy_reconcile,
  }),
})

local function fire(event, ...)
  for _, fn in ipairs(handlers[event] or {}) do fn(...) end
end

-- The scenario's words.
local scene = {}

function scene.monitor(name, block)
  local monitor = new_monitor(name, block)
  monitors[#monitors + 1] = monitor
  return monitor
end

function scene.workspace(name, on)
  local selector = tonumber(name) and name or ("name:" .. name)
  return find_workspace(selector) or create(selector, find_monitor(on))
end

function scene.window(address, workspace)
  return new_window(address, find_workspace(tonumber(workspace) or ("name:" .. workspace)))
end

function scene.view(monitor, workspace)
  find_monitor(monitor).active_workspace = find_workspace(tonumber(workspace) or ("name:" .. workspace))
end

function scene.focus(address)
  local window = find_window(address)
  window.workspace.monitor.active_workspace = window.workspace
  focused_monitor = window.workspace.monitor
  focused_window = window
end

function scene.load()
  sweep()
  dofile(module_path)
end

function scene.reconcile(added, gone)
  o.workspaces.reconcile(added, gone)
end

-- Hyprland moves an unplugged monitor's workspaces to another, keeping the one
-- it showed in view if it was the focused monitor, or, with no other left, to a
-- stand-in output on a workspace of its own.
function scene.unplug(name)
  local gone = find_monitor(name)
  local rest = {}
  for _, monitor in ipairs(monitors) do
    if monitor ~= gone then rest[#rest + 1] = monitor end
  end
  local backup = rest[1]
  local shown = gone.active_workspace
  if not backup then
    backup = new_monitor("FALLBACK", 2)
    rest[#rest + 1] = backup
    backup.active_workspace = create(lowest_free(), backup)
    shown = nil
  end
  local was_focused = focused_monitor == gone
  for _, workspace in ipairs(workspaces) do
    if workspace.monitor == gone then workspace.monitor = backup end
  end
  monitors = rest
  if was_focused and shown then
    backup.active_workspace = shown
    focus_monitor(backup)
  elseif was_focused then
    -- The stand-in takes focus, and the window you were on stays the one
    -- Omarchy focuses again.
    focused_monitor = backup
  end
  sweep()
  fire("monitor.focused", backup)
  fire("workspace.active", backup.active_workspace)
end

-- A monitor arrives on a workspace under the lowest free number.
function scene.plug(name, block)
  local monitor = new_monitor(name, block)
  monitors[#monitors + 1] = monitor
  monitor.active_workspace = create(lowest_free(), monitor)
  sweep()
end

function scene.report(label)
  print("== " .. label)
  local rows = {}
  for _, workspace in ipairs(workspaces) do
    local names = {}
    for _, window in ipairs(windows) do
      if window.workspace == workspace then names[#names + 1] = window.address end
    end
    table.sort(names)
    rows[#rows + 1] = workspace.name .. " on " .. workspace.monitor.name .. ": [" .. table.concat(names, " ") .. "]"
  end
  table.sort(rows)
  for _, row in ipairs(rows) do print(row) end
  for _, monitor in ipairs(monitors) do
    print(monitor.name .. " shows " .. (monitor.active_workspace and monitor.active_workspace.name or "nothing"))
  end
  print("focused " .. (focused_monitor and focused_monitor.name or "nothing"))
  print("current " .. tostring(o.spaces.state.current))
end

local scenario = assert(loadfile(scenario_path, "t", setmetatable({}, { __index = function(_, key) return scene[key] or _G[key] end })))
scenario()
`

const made = []
test.after(() => {
  for (const root of made) fs.rmSync(root, { recursive: true, force: true })
})

const CONFIG = `
  return {
    { name = "Orbit", dir = "~/Work/orbit" },
    { name = "Acme", dir = "~/Work/acme" },
  }
`

// Runs a scenario with you in `current`, and returns each report as its lines.
function run(scenario, { current, merged } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "project-spaces-monitors-"))
  made.push(root)
  for (const dir of [".config/omarchy-spaces", ".local/state/omarchy-spaces"]) {
    fs.mkdirSync(path.join(root, dir), { recursive: true })
  }
  fs.writeFileSync(path.join(root, ".config/omarchy-spaces/spaces.lua"), CONFIG)
  fs.writeFileSync(path.join(root, ".local/state/omarchy-spaces/state.lua"),
    "return { current = " + JSON.stringify(current || "") + ", merged = " + (merged || "{}") + " }\n")
  fs.writeFileSync(path.join(root, "scenario.lua"), scenario)
  fs.writeFileSync(path.join(root, "harness.lua"), HARNESS)

  const env = Object.assign({}, process.env, { HOME: root, HYPRLAND_INSTANCE_SIGNATURE: "this-session" })
  for (const name of ["XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"]) delete env[name]
  const output = execFileSync(LUA, [path.join(root, "harness.lua"), MODULE, path.join(root, "scenario.lua")], {
    env, encoding: "utf8",
  })
  const reports = {}
  let label = null
  for (const line of output.split("\n")) {
    if (line.startsWith("== ")) {
      label = line.slice(3)
      reports[label] = []
    } else if (line && label) {
      reports[label].push(line)
    } else if (line.startsWith("exec notify ")) {
      throw new Error("the module complained: " + line)
    }
  }
  const log = path.join(root, ".local/state/omarchy-spaces/placements.log")
  return { reports, log: fs.existsSync(log) ? fs.readFileSync(log, "utf8") : "" }
}

test("unplugging a monitor folds its project's workspaces in after the laptop's, and plugging it back returns them", { skip: !LUA }, () => {
  const { reports, log } = run(`
    monitor("eDP-1", 0)
    monitor("DP-2", 1)
    workspace("Acme:1", "eDP-1"); window("notes", "Acme:1")
    workspace("Acme:11", "DP-2"); window("browser", "Acme:11")
    workspace("Acme:12", "DP-2"); window("t3code", "Acme:12")
    view("eDP-1", "Acme:1")
    focus("t3code")
    load()

    unplug("DP-2")
    reconcile(nil, "DP-2")
    report("unplugged")

    plug("DP-2", 1)
    reconcile("DP-2")
    report("plugged back")
  `, { current: "Acme" })

  assert.deepEqual(reports.unplugged, [
    "Acme:1 on eDP-1: [notes]",
    "Acme:2 on eDP-1: [browser]",
    "Acme:3 on eDP-1: [t3code]",
    "eDP-1 shows Acme:3",
    "focused eDP-1",
    "current Acme",
  ])
  assert.deepEqual(reports["plugged back"], [
    "Acme:1 on eDP-1: [notes]",
    "Acme:11 on DP-2: [browser]",
    "Acme:12 on DP-2: [t3code]",
    "eDP-1 shows Acme:1",
    "DP-2 shows Acme:12",
    "focused eDP-1",
    "current Acme",
  ])
  assert.match(log, /workspace Acme:11 -> Acme:2, its monitor was unplugged\n/)
  assert.match(log, /workspace Acme:2 -> Acme:11, its monitor is back\n/)
})

test("undocking with the lid closed keeps you in your project, on the window you were on, and moves no window home", { skip: !LUA }, () => {
  const { reports, log } = run(`
    monitor("DP-2", 1)
    workspace("Orbit:11", "DP-2"); window("browser", "Orbit:11")
    workspace("Orbit:12", "DP-2"); window("t3code", "Orbit:12")
    workspace("11", "DP-2"); window("facebook", "11")
    focus("browser")
    load()

    -- No monitor is left, so Hyprland brings up its stand-in on a workspace of
    -- its own, and Omarchy reconciles as it arrives and once DP-2 has gone.
    unplug("DP-2")
    reconcile("FALLBACK")
    reconcile(nil, "DP-2")

    -- The lid opens: the laptop's panel arrives and the stand-in goes.
    plug("eDP-1", 0)
    reconcile("eDP-1")
    unplug("FALLBACK")
    reconcile(nil, "FALLBACK")
    report("undocked")
  `, { current: "Orbit" })

  const undocked = reports.undocked
  assert.ok(undocked.includes("Orbit:1 on eDP-1: [browser]"), undocked.join("\n"))
  assert.ok(undocked.includes("Orbit:2 on eDP-1: [t3code]"), undocked.join("\n"))
  assert.ok(undocked.includes("eDP-1 shows Orbit:1"), undocked.join("\n"))
  assert.ok(undocked.includes("current Orbit"), undocked.join("\n"))
  assert.doesNotMatch(log, /asked for here/)
})

test("docking with the lid closed carries the laptop's workspaces over, after the monitor's own", { skip: !LUA }, () => {
  const { reports } = run(`
    monitor("eDP-1", 0)
    workspace("Orbit:1", "eDP-1"); window("browser", "Orbit:1")
    workspace("Orbit:2", "eDP-1"); window("t3code", "Orbit:2")
    focus("t3code")
    load()

    plug("DP-2", 1)
    reconcile("DP-2")
    report("plugged in")

    unplug("eDP-1")
    reconcile(nil, "eDP-1")
    report("lid closed")
  `, { current: "Orbit" })

  assert.deepEqual(reports["plugged in"], [
    "Orbit:1 on eDP-1: [browser]",
    "Orbit:11 on DP-2: []",
    "Orbit:2 on eDP-1: [t3code]",
    "eDP-1 shows Orbit:2",
    "DP-2 shows Orbit:11",
    "focused eDP-1",
    "current Orbit",
  ])
  assert.deepEqual(reports["lid closed"], [
    "Orbit:11 on DP-2: [browser]",
    "Orbit:12 on DP-2: [t3code]",
    "DP-2 shows Orbit:12",
    "focused DP-2",
    "current Orbit",
  ])
})

test("a config reload leaves a monitor that shows home at home", { skip: !LUA }, () => {
  const { reports } = run(`
    monitor("eDP-1", 0)
    monitor("DP-2", 1)
    workspace("Acme:1", "eDP-1"); window("notes", "Acme:1")
    workspace("11", "DP-2"); window("facebook", "11")
    view("DP-2", "11")
    focus("notes")
    load()

    reconcile()
    report("reloaded")
  `, { current: "Acme" })

  assert.deepEqual(reports.reloaded, [
    "11 on DP-2: [facebook]",
    "Acme:1 on eDP-1: [notes]",
    "eDP-1 shows Acme:1",
    "DP-2 shows 11",
    "focused eDP-1",
    "current Acme",
  ])
})

test("where a workspace came from is forgotten in the next session", { skip: !LUA }, () => {
  const { reports } = run(`
    monitor("eDP-1", 0)
    monitor("DP-2", 1)
    workspace("Acme:2", "eDP-1"); window("notes", "Acme:2")
    workspace("11", "DP-2")
    view("DP-2", "11")
    focus("notes")
    load()

    reconcile()
    report("reloaded")
  `, {
    current: "Acme",
    merged: '{ ["Acme:2"] = { name = "Acme:11", block = 1, id = -1337, session = "an-earlier-session" } }',
  })

  assert.ok(reports.reloaded.includes("Acme:2 on eDP-1: [notes]"), reports.reloaded.join("\n"))
})
