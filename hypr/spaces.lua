-- Project Spaces: a set of workspaces for each project.
-- https://github.com/mikailbayram/omarchy-project-spaces
--
-- The Hyprland half of the mikailbayram.project-spaces Omarchy plugin. Load it
-- from ~/.config/hypr/hyprland.lua, after Omarchy's defaults (see the README):
--
--   local ok, err = pcall(dofile, os.getenv("HOME") .. "/.config/omarchy/plugins/mikailbayram.project-spaces/hypr/spaces.lua")
--   if not ok then hl.exec_cmd(o.notify("Project Spaces failed to load: " .. tostring(err))) end
--
-- A space is a project: one named in ~/.config/omarchy-spaces/spaces.lua, the
-- ones the switcher (Super + P) shows, or any folder under ~/Work, which
-- o.spaces.switch takes as a space of the same name. Each space
-- gets its own named workspaces, "<name>:<N>", where N is the number Omarchy
-- gives that slot on that monitor: 1-10 on the laptop, 11-20 on the next
-- monitor (see default/hypr/monitor-workspaces.lua). Named workspaces have
-- negative ids, so Omarchy's per-monitor bookkeeping leaves them alone.
--
-- Home is Omarchy's ordinary numbered workspaces. Super + 1-0 go to a slot of
-- whichever space the focused monitor shows, so the number keys mean the same
-- thing in every project. Switching space flips every monitor at once and
-- returns each one to the slot it was on.
--
-- State lives in ~/.local/state/omarchy-spaces: state.lua is read back after a
-- config reload, and state.json carries the same for the shell's bar widget and
-- switcher.
--
-- The first visit to a space in a session runs ~/.config/omarchy-spaces/boot/<name>
-- or, failing that, boot/default, with the space name and folder as arguments.
--
-- From outside: hyprctl dispatch 'o.spaces.switch("Acme")', o.spaces.home(),
-- o.spaces.back(), o.spaces.focus(3), o.spaces.send_window("Acme").

local M = {}

local HOME = os.getenv("HOME") or ""
local ROOT = HOME .. "/Work"
local STATE_DIR = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/omarchy-spaces"
local CONFIG_DIR = (os.getenv("XDG_CONFIG_HOME") or (HOME .. "/.config")) .. "/omarchy-spaces"
local SLOTS = 10
local SWITCHER = "omarchy-shell shell toggle mikailbayram.project-spaces"

-- current/previous: space names, "" for home.
-- home: monitor name -> numbered workspace it showed when it last left home.
-- spaces: name -> { dir, lastUsed, lastSlot, slots = { monitor name -> slot } }
-- attention: space name ("" for home) -> true while a window there wants you.
-- merged: a space's workspace that left an unplugged monitor's block -> where
-- it came from (see "Monitors coming and going").
local state = { current = "", previous = "", home = {}, spaces = {}, attention = {}, merged = {} }

-- ---------------------------------------------------------------------------
-- Persistence

local function lua_literal(value)
  local kind = type(value)
  if kind == "string" then
    return string.format("%q", value)
  elseif kind == "number" or kind == "boolean" then
    return tostring(value)
  elseif kind == "table" then
    local keys = {}
    for key in pairs(value) do
      keys[#keys + 1] = key
    end
    table.sort(keys, function(left, right) return tostring(left) < tostring(right) end)

    local parts = {}
    for _, key in ipairs(keys) do
      parts[#parts + 1] = "[" .. lua_literal(key) .. "]=" .. lua_literal(value[key])
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return "nil"
end

local JSON_ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function json(value)
  local kind = type(value)
  if kind == "string" then
    return '"' .. (value:gsub('[%c"\\]', function(char)
      return JSON_ESCAPES[char] or string.format("\\u%04x", char:byte())
    end)) .. '"'
  elseif kind == "number" then
    local integer = math.tointeger(value)
    return integer and tostring(integer) or string.format("%.17g", value)
  elseif kind == "boolean" then
    return tostring(value)
  elseif kind == "table" then
    local parts = {}
    if #value > 0 then
      for _, item in ipairs(value) do
        parts[#parts + 1] = json(item)
      end
      return "[" .. table.concat(parts, ",") .. "]"
    end

    local keys = {}
    for key in pairs(value) do
      keys[#keys + 1] = tostring(key)
    end
    table.sort(keys)

    for _, key in ipairs(keys) do
      parts[#parts + 1] = json(key) .. ":" .. json(value[key])
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return "null"
end

local written = {}

-- Write through a temporary file and rename it over, so a reader never sees half
-- a file. Skipped when nothing changed.
local function write(path, content)
  if written[path] == content then
    return
  end

  local temporary = path .. ".tmp"
  local file = io.open(temporary, "w")
  if not file then
    os.execute("mkdir -p " .. o.shell_quote(STATE_DIR))
    file = io.open(temporary, "w")
  end
  if not file then
    return
  end

  file:write(content)
  file:close()
  if os.rename(temporary, path) then
    written[path] = content
  end
end

local function save()
  write(STATE_DIR .. "/state.lua", "return " .. lua_literal(state) .. "\n")

  local exported = {
    version = 1, current = state.current, previous = state.previous, spaces = {}, attention = state.attention,
  }
  for name, space in pairs(state.spaces) do
    exported.spaces[name] = {
      dir = space.dir, lastSlot = space.lastSlot or 1, lastUsed = space.lastUsed or 0, pinned = space.pinned,
      color = space.color, icon = space.icon, image = space.image,
    }
  end
  write(STATE_DIR .. "/state.json", json(exported) .. "\n")
end

local function load()
  local chunk = loadfile(STATE_DIR .. "/state.lua", "t", {})
  if not chunk then
    return
  end

  local ok, data = pcall(chunk)
  if not ok or type(data) ~= "table" then
    return
  end

  state.current = type(data.current) == "string" and data.current or ""
  state.previous = type(data.previous) == "string" and data.previous or ""
  state.home = type(data.home) == "table" and data.home or {}
  state.spaces = type(data.spaces) == "table" and data.spaces or {}
  state.attention = type(data.attention) == "table" and data.attention or {}
  state.merged = type(data.merged) == "table" and data.merged or {}
end

load()

-- ---------------------------------------------------------------------------
-- Workspaces

local function bare(name)
  return (tostring(name or ""):gsub("^name:", ""))
end

-- The space a workspace belongs to and its number there; nil for home.
local function space_of(workspace)
  if not workspace or workspace.special or workspace.id >= 0 then
    return nil
  end

  local name, number = bare(workspace.name):match("^(.+):(%d+)$")
  if name then
    return name, tonumber(number)
  end
  return nil
end

local function slot_of(number)
  return (number - 1) % SLOTS + 1
end

-- Something usable as a workspace name, and as a folder name under ~/Work.
local function valid(name)
  return type(name) == "string" and name ~= "" and #name <= 64 and not name:find("[%c:/]")
    and not name:find("^special") and name ~= "." and name ~= ".."
end

local function monitors()
  local list = {}
  for _, monitor in ipairs(hl.get_monitors()) do
    if not monitor.is_mirror then
      list[#list + 1] = monitor
    end
  end
  return list
end

local function selector(name, monitor, slot)
  return "name:" .. name .. ":" .. o.workspaces.workspace_id(monitor, slot)
end

local function block_of(monitor)
  return (o.workspaces.workspace_id(monitor, 1) - 1) // SLOTS
end

local function entry(name, dir)
  local space = state.spaces[name]
  if not space then
    space = {}
    state.spaces[name] = space
  end
  space.dir = dir or space.dir or (ROOT .. "/" .. name)
  space.slots = space.slots or {}
  return space
end

-- A card colour: "#rrggbb", or the name of a theme colour ("blue").
local function color_of(value)
  if type(value) == "string" and #value <= 32 and (value:match("^#%x%x%x%x%x%x$") or value:match("^%l[%l_]*$")) then
    return value
  end
  return nil
end

-- A card icon: a glyph or two, such as a Nerd Font icon or an emoji.
local function icon_of(value)
  if type(value) == "string" and value ~= "" and #value <= 16 and not value:find("%c") then
    return value
  end
  return nil
end

-- A card and bar image: an absolute path, "~/...", or a path inside the
-- project folder, such as "public/favicon.png".
local function image_of(value, dir)
  if type(value) ~= "string" or value == "" or #value > 4096 or value:find("%c") then
    return nil
  end
  if value == "~" or value:sub(1, 2) == "~/" then
    return HOME .. value:sub(2)
  elseif value:sub(1, 1) == "/" then
    return value
  elseif dir then
    return dir .. "/" .. value
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Apps with a copy in each project
--
-- A project can run its own copy of an app, with its own data, beside the copy
-- you already had, which the rest share. A project's apps lists them; apps at
-- the top of spaces.lua gives every project, new ones too, a copy unless it
-- lists its own. bin/project-spaces-app starts copies:
-- Project Spaces points the app's launcher entries at it, and it gives the
-- copy that project's folders in place of the app's own. A recipe says where an
-- app keeps its data, so a copy can have its own:
--   class:   the app's window class
--   entries: the launcher entries that start it, by id (default: the app's id)
--   data:    its folders under ~/.config, ~/.cache, ~/.local/share and
--            ~/.local/state, which reach the copy through the XDG variables
--   homes:   other folders, each moved by a variable of the app's own
--   env:     more variables for the copy
--   seed:    files a new copy starts with, copied from yours

local SOURCE = (debug and debug.getinfo and debug.getinfo(1, "S").source) or ""
local PLUGIN = SOURCE:match("^@(.+)/hypr/[^/]+$") or (HOME .. "/.config/omarchy/plugins/mikailbayram.project-spaces")
local APP_SCRIPT = PLUGIN .. "/bin/project-spaces-app"

local KNOWN_APPS = {
  -- T3 Code keeps its window's data in ~/.config/t3code-v2 and the rest,
  -- threads included, in ~/.t3, which follows T3CODE_HOME. A copy starts with
  -- your settings and keybindings, but none of your threads or sign-ins, and
  -- leaves updating to the T3 Code you already had.
  t3code = {
    class = "com.t3tools.T3Code",
    entries = { "t3code" },
    data = { "~/.config/t3code-v2" },
    homes = { T3CODE_HOME = "~/.t3" },
    env = { T3CODE_DISABLE_AUTO_UPDATE = "1" },
    seed = {
      "~/.t3/userdata/settings.json",
      "~/.t3/userdata/client-settings.json",
      "~/.t3/userdata/keybindings.json",
      "~/.t3/userdata/keybindings-migrations",
      "~/.t3/userdata/desktop-settings.json",
      "~/.t3/userdata/cli-command-first-launch",
      "~/.t3/userdata/themes",
    },
  },
}

local VARIABLE = "^[%a_][%w_]*$"
local APP_ID = "^[%w][%w._-]*$"

-- id -> recipe, with paths spelled out; the ones in KNOWN_APPS and spaces.lua.
local recipes = {}

local function expand(path)
  if type(path) ~= "string" or path == "" or #path > 4096 or path:find("%c") then
    return nil
  elseif path:sub(1, 2) == "~/" then
    return HOME .. path:sub(2)
  elseif path:sub(1, 1) == "/" then
    return path
  end
  return nil
end

local function recipe_of(spec, id)
  if type(spec) ~= "table" or type(spec.class) ~= "string" or spec.class == "" then
    return nil
  end
  local function list(value)
    return type(value) == "table" and value or {}
  end

  local recipe = { class = spec.class, entries = {}, data = {}, homes = {}, env = {}, seed = {} }
  for _, entry_id in ipairs(type(spec.entries) == "table" and spec.entries or { id }) do
    if type(entry_id) == "string" and entry_id:match(APP_ID) then
      recipe.entries[#recipe.entries + 1] = entry_id
    end
  end
  for _, path in ipairs(list(spec.data)) do
    recipe.data[#recipe.data + 1] = expand(path)
  end
  for variable, path in pairs(list(spec.homes)) do
    if type(variable) == "string" and variable:match(VARIABLE) then
      recipe.homes[variable] = expand(path)
    end
  end
  for variable, value in pairs(list(spec.env)) do
    if type(variable) == "string" and variable:match(VARIABLE) and type(value) == "string" and not value:find("%c") then
      recipe.env[variable] = value
    end
  end
  for _, path in ipairs(list(spec.seed)) do
    recipe.seed[#recipe.seed + 1] = expand(path)
  end
  if #recipe.entries == 0 or (#recipe.data == 0 and next(recipe.homes) == nil) then
    return nil
  end
  return recipe
end

-- Spaces named in ~/.config/omarchy-spaces/spaces.lua: the ones the switcher
-- shows, in that order, with the colour and icon their cards take, and the
-- apps they have copies of. Any other name still works as a space through
-- o.spaces.switch, as a folder in ~/Work.
local function load_config()
  for _, space in pairs(state.spaces) do
    space.pinned = nil
    space.color = nil
    space.icon = nil
    space.image = nil
    space.apps = nil
  end
  recipes = {}
  for id, spec in pairs(KNOWN_APPS) do
    recipes[id] = recipe_of(spec, id)
  end

  local chunk = loadfile(CONFIG_DIR .. "/spaces.lua", "t", {})
  local ok, list = false, nil
  if chunk then
    ok, list = pcall(chunk)
  end
  if not ok or type(list) ~= "table" then
    return
  end

  local unknown, noted = {}, {}
  local function note(name)
    if not noted[name] then
      noted[name] = true
      unknown[#unknown + 1] = name
    end
  end

  -- Recipes written out in spaces.lua first, so any project can name them,
  -- whether in its own apps or in the apps at the top of the file.
  local function collect(apps)
    for _, app in ipairs(type(apps) == "table" and apps or {}) do
      if type(app) == "table" then
        local id = type(app.id) == "string" and app.id:match(APP_ID) and app.id
        local recipe = id and recipe_of(app, id)
        if recipe then
          recipes[id] = recipe
        else
          note(tostring(app.id or app.class or "?"))
        end
      end
    end
  end
  collect(list.apps)
  for _, item in ipairs(list) do
    if type(item) == "table" then
      collect(item.apps)
    end
  end

  local function ids_of(apps)
    local ids = {}
    for _, app in ipairs(apps) do
      local id = type(app) == "table" and app.id or app
      if type(id) == "string" and recipes[id] then
        ids[#ids + 1] = id
      elseif type(app) == "string" then
        note(app)
      end
    end
    return ids
  end
  -- The apps every project runs its own copy of, unless it lists its own.
  local defaults = type(list.apps) == "table" and ids_of(list.apps) or {}

  for index, item in ipairs(list) do
    if type(item) == "table" and valid(item.name) then
      local dir = type(item.dir) == "string" and (item.dir:gsub("^~", HOME)) or nil
      local space = entry(item.name, dir)
      space.dir = dir or space.dir
      space.pinned = index
      space.color = color_of(item.color)
      space.icon = icon_of(item.icon)
      space.image = image_of(item.image, space.dir)

      -- Its own list replaces the one at the top; apps = {} keeps it on the
      -- apps everywhere else shares.
      local apps = { table.unpack(defaults) }
      if item.apps ~= nil then
        apps = type(item.apps) == "table" and ids_of(item.apps) or {}
      end
      space.apps = #apps > 0 and apps or nil
    end
  end

  if #unknown > 0 then
    hl.exec_cmd(o.notify("Spaces: no recipe for " .. table.concat(unknown, ", ") .. "; see the README"))
  end
end

load_config()

-- Tell bin/project-spaces-app which projects have copies of which apps, and
-- have it point those apps' launcher entries at itself, or put them back.
local function save_apps()
  local spaces, used = {}, {}
  for name, space in pairs(state.spaces) do
    if space.pinned and space.apps then
      spaces[name] = space.apps
      for _, id in ipairs(space.apps) do
        used[id] = recipes[id]
      end
    end
  end
  write(STATE_DIR .. "/apps.json", json({ recipes = used, spaces = spaces }) .. "\n")
  hl.exec_cmd(o.shell_quote(APP_SCRIPT) .. " sync")
end

save_apps()

-- Which spaces have workspaces right now.
local function open_spaces()
  local open = {}
  for _, workspace in ipairs(hl.get_workspaces()) do
    local name = space_of(workspace)
    if name then
      open[name] = true
    end
  end
  return open
end

-- Show a workspace on a monitor, bringing it over from another monitor or
-- creating it there, as Omarchy's per-monitor workspaces do. Named workspaces
-- always go by "name:", since Hyprland reads a negative id as relative; but
-- set_workspace takes the workspace's own name, and does nothing with "name:".
local function show(monitor, target)
  local workspace = hl.get_workspace(target)

  if workspace and workspace.monitor and workspace.monitor.name ~= monitor.name then
    hl.dispatch(hl.dsp.workspace.move({ workspace = target, monitor = monitor.name }))
    workspace = hl.get_workspace(target)
  end

  if workspace then
    monitor:set_workspace({ workspace = workspace.name })
  else
    hl.dispatch(hl.dsp.focus({ monitor = monitor.name }))
    hl.dispatch(hl.dsp.focus({ workspace = target }))
  end
end

-- Note which slot a monitor shows, or which numbered workspace in home.
local function remember(monitor)
  local workspace = monitor and monitor.active_workspace
  if not workspace or workspace.special then
    return
  end

  local name, number = space_of(workspace)
  if name then
    local space = entry(name)
    space.slots[monitor.name] = slot_of(number)
    space.lastSlot = space.slots[monitor.name]
  elseif workspace.id > 0 then
    state.home[monitor.name] = workspace.id
  end
end

local function boot(name, dir)
  local quote = o.shell_quote
  local own = CONFIG_DIR .. "/boot/" .. name
  local default = CONFIG_DIR .. "/boot/default"
  local args = " " .. quote(name) .. " " .. quote(dir)

  hl.exec_cmd("if [ -x " .. quote(own) .. " ]; then exec " .. quote(own) .. args
    .. "; elif [ -x " .. quote(default) .. " ]; then exec " .. quote(default) .. args .. "; fi")
end

-- ---------------------------------------------------------------------------
-- Slide direction
--
-- Hyprland picks which way a workspace switch slides by comparing workspace
-- ids, and a named workspace gets whatever negative id is free when it is
-- made, so inside a space the slide went whichever way creation order said.
-- Hyprland won't renumber a named workspace, and Omarchy renumbers positive
-- ones, so each switch here forces the direction its numbers call for through
-- the workspacesIn/Out animations, then sets them back as the workspaces
-- animation has them. Switching spaces slides on the other axis, in their order
-- in the switcher with Home last, so it never looks like a move between a
-- space's workspaces. hyprctl can't answer from inside Hyprland's own Lua, so
-- that animation is fetched in the background after every config load.

local ANIMATION_FILE = STATE_DIR .. "/animation.json"
local animation = nil

local function fetch_animation()
  local file = o.shell_quote(ANIMATION_FILE)
  hl.exec_cmd("mkdir -p " .. o.shell_quote(STATE_DIR) .. " && hyprctl animations -j > " .. file .. ".tmp && mv -f "
    .. file .. ".tmp " .. file)
end

-- The workspaces animation as { enabled, speed, bezier, style }; nil until known.
local function workspaces_animation()
  if animation then
    return animation
  end

  local file = io.open(ANIMATION_FILE, "r")
  if not file then
    return nil
  end
  local text = file:read("a") or ""
  file:close()

  local entry = text:match('{[^{}]-"name"%s*:%s*"workspaces"%s*,[^{}]*}')
  if not entry then
    return nil
  end
  local enabled = entry:match('"enabled"%s*:%s*(%a+)')
  local speed = tonumber(entry:match('"speed"%s*:%s*([%d%.]+)') or "")
  local bezier = entry:match('"bezier"%s*:%s*"([^"]*)"')
  local style = entry:match('"style"%s*:%s*"([^"]*)"')
  if not (enabled and speed and bezier and style) then
    return nil
  end

  animation = { enabled = enabled == "true", speed = speed, bezier = bezier, style = style }
  return animation
end

-- A slide style forced forward (as to a higher number) or back, on the style's
-- own axis or, `across`, the other one; nil for a style that doesn't slide.
local function directed(style, forward, across)
  local kind = style:match("^(%a+)")
  if kind ~= "slide" and kind ~= "slidevert" and kind ~= "slidefade" and kind ~= "slidefadevert" then
    return nil
  end
  local vertical = kind:find("vert$") ~= nil
  if across then
    vertical = not vertical
  end
  local base = kind:find("^slidefade") and "slidefade" or "slide"
  local side = vertical and (forward and "bottom" or "top") or (forward and "right" or "left")
  local percent = style:match("(%d+%%)%s*$")
  return base .. (vertical and "vert" or "") .. " " .. side .. (percent and (" " .. percent) or "")
end

-- Run a switch that slides forward or back, whatever the ids say; `across`
-- slides on the other axis, as switching spaces does.
local function sliding(forward, fn, across)
  local current = workspaces_animation()
  local style = current and current.enabled and directed(current.style, forward, across)
  if not style then
    return fn()
  end

  local function set(value)
    for _, leaf in ipairs({ "workspacesIn", "workspacesOut" }) do
      hl.animation({ leaf = leaf, enabled = true, speed = current.speed, bezier = current.bezier, style = value })
    end
  end

  set(style)
  local ok, err = pcall(fn)
  set(current.style)
  if not ok then
    error(err, 0)
  end
end

-- A space's place in the switcher's order: the ones in spaces.lua in theirs,
-- any other after them, and Home last.
local function rank(name)
  if name == "" then
    return math.huge
  end
  local space = state.spaces[name]
  return (space and space.pinned) or 1000
end

fetch_animation()

-- ---------------------------------------------------------------------------
-- Tracking

local switching = false

-- While no monitor is connected Hyprland runs on a stand-in output, and it puts
-- a monitor that has just arrived on a workspace of its own choosing. Until
-- Omarchy has reconciled the monitors, what either shows is no switch of yours,
-- and the space you were in is the one to come back to. `settled` holds the
-- monitors as the last reconcile left them.
local STAND_IN = "FALLBACK"
local settled = {}
for _, monitor in ipairs(monitors()) do
  settled[monitor.name] = true
end

local function unsettled(monitor)
  return not monitor or monitor.name == STAND_IN or (next(settled) ~= nil and not settled[monitor.name])
end

-- Keep state in step with what's on screen, however it got there: a key, a
-- click in the bar, or a notification focusing a window in another space.
local function sync()
  if switching or unsettled(hl.get_active_monitor()) then
    return
  end

  for _, monitor in ipairs(monitors()) do
    remember(monitor)
  end

  local focused = hl.get_active_monitor()
  local current = (focused and space_of(focused.active_workspace)) or ""
  if current ~= state.current then
    state.previous = state.current
    state.current = current
    if current ~= "" then
      entry(current).lastUsed = os.time()
    end
  end
  state.attention[current] = nil

  save()
end

hl.on("workspace.active", sync)
hl.on("monitor.focused", sync)
hl.on("hyprland.start", sync)
hl.on("config.reloaded", sync)

-- ---------------------------------------------------------------------------
-- Switching

local function go(name, dir)
  local focused = hl.get_active_monitor()
  if not focused then
    return
  end

  local list = monitors()
  for _, monitor in ipairs(list) do
    remember(monitor)
  end

  local from = space_of(focused.active_workspace) or ""
  if name == from then
    return
  end

  switching = true
  local ok, err = pcall(sliding, rank(name) > rank(from), function()
    if name == "" then
      for _, monitor in ipairs(list) do
        local id = state.home[monitor.name]
        -- A number from another monitor's block, after a monitor change, isn't
        -- this monitor's any more.
        if not id or (id - 1) // SLOTS ~= block_of(monitor) then
          id = o.workspaces.workspace_id(monitor, 1)
        end
        show(monitor, tostring(id))
      end
    else
      -- Back to the slot each monitor was on, even in a space with nothing left
      -- open, where the boot hook then opens its windows.
      local space = entry(name, dir)
      local fresh = not open_spaces()[name]
      for _, monitor in ipairs(list) do
        show(monitor, selector(name, monitor, space.slots[monitor.name] or 1))
      end
      space.lastUsed = os.time()
      if fresh then
        boot(name, space.dir)
      end
    end

    local now = hl.get_active_monitor()
    if not now or now.name ~= focused.name then
      hl.dispatch(hl.dsp.focus({ monitor = focused.name }))
    end
  end, true)
  switching = false

  state.previous = from
  state.current = name
  state.attention[name] = nil
  save()

  if not ok then
    hl.exec_cmd(o.notify("Spaces: " .. tostring(err)))
  end
end

-- Bind actions return functions for hl.dispatch, as Omarchy's do, so
-- `hyprctl dispatch 'o.spaces.focus(3)'` runs the same thing as the key.
local function action(fn, expression)
  o.bind_expressions[fn] = expression
  return fn
end

function M.switch(name, dir)
  return function()
    if name == nil or name == "" then
      go("")
    elseif valid(name) then
      go(name, dir)
    else
      hl.exec_cmd(o.notify("Spaces: “" .. tostring(name) .. "” can't be a space name"))
    end
  end
end

function M.home()
  return action(function() go("") end, "o.spaces.home()")
end

function M.back()
  return action(function()
    local focused = hl.get_active_monitor()
    local here = (focused and space_of(focused.active_workspace)) or ""
    local target = state.previous
    if target == here then
      target = ""
    end
    if target == "" or valid(target) then
      go(target)
    end
  end, "o.spaces.back()")
end

-- Go to a slot of the space the focused monitor shows.
function M.focus(slot)
  local stock = o.workspaces.focus(slot)
  return action(function()
    local monitor = hl.get_active_monitor()
    local name, number = nil, nil
    if monitor then
      name, number = space_of(monitor.active_workspace)
    end
    if not name then
      return stock()
    end
    local target = o.workspaces.workspace_id(monitor, slot)
    sliding(target > number, function()
      hl.dispatch(hl.dsp.focus({ workspace = selector(name, monitor, slot) }))
    end)
  end, "o.spaces.focus(" .. slot .. ")")
end

-- Move the active window to a slot of the current space, following it unless
-- `follow` is false.
function M.move_window(slot, follow)
  local stock = o.workspaces.move_window(slot, follow)
  return action(function()
    local window = hl.get_active_window()
    local monitor = hl.get_active_monitor()
    local name, number = nil, nil
    if monitor then
      name, number = space_of(monitor.active_workspace)
    end
    if not name then
      return stock()
    end
    if window then
      sliding(o.workspaces.workspace_id(monitor, slot) > number, function()
        hl.dispatch(hl.dsp.window.move({
          workspace = selector(name, monitor, slot), follow = follow ~= false, window = "address:" .. window.address,
        }))
      end)
    end
  end, "o.spaces.move_window(" .. slot .. (follow == false and ", false" or "") .. ")")
end

-- Send the active window to another space ("" for home), staying here.
function M.send_window(name)
  return function()
    local window = hl.get_active_window()
    local monitor = hl.get_active_monitor()
    if not window or not monitor then
      return
    end

    local target
    if name == nil or name == "" then
      local id = state.home[monitor.name]
      if not id or (id - 1) // SLOTS ~= block_of(monitor) then
        id = o.workspaces.workspace_id(monitor, 1)
      end
      target = tostring(id)
    elseif valid(name) then
      target = selector(name, monitor, entry(name).slots[monitor.name] or 1)
    else
      return
    end

    hl.dispatch(hl.dsp.window.move({ workspace = target, follow = false, window = "address:" .. window.address }))
    save()
  end
end

-- Drop a space from the list, unless it's open.
function M.forget(name)
  return function()
    if not state.spaces[name] or open_spaces()[name] then
      return
    end
    state.spaces[name] = nil
    if state.previous == name then
      state.previous = ""
    end
    save()
  end
end

-- Step through the open workspaces of the current space on this monitor, or
-- through the numbered ones in home, instead of every workspace there is.
function M.cycle(step)
  return action(function()
    local monitor = hl.get_active_monitor()
    local active = monitor and monitor.active_workspace
    if not active then
      return
    end

    local here, here_number = space_of(active)
    local list = {}
    for _, workspace in ipairs(hl.get_workspaces()) do
      if not workspace.special and workspace.monitor and workspace.monitor.name == monitor.name then
        local name, number = space_of(workspace)
        if here and name == here then
          list[#list + 1] = { key = number, target = "name:" .. bare(workspace.name) }
        elseif not here and not name and workspace.id > 0 then
          list[#list + 1] = { key = workspace.id, target = tostring(workspace.id) }
        end
      end
    end
    table.sort(list, function(left, right) return left.key < right.key end)

    local key = here and here_number or active.id
    for index, item in ipairs(list) do
      if item.key == key and #list > 1 then
        local target = list[(index - 1 + step) % #list + 1].target
        if here then
          sliding(step > 0, function() hl.dispatch(hl.dsp.focus({ workspace = target })) end)
        else
          hl.dispatch(hl.dsp.focus({ workspace = target }))
        end
        return
      end
    end
  end, "o.spaces.cycle(" .. step .. ")")
end

-- A terminal in the focused terminal's folder, as Omarchy's does, but in a space
-- one opened from anything else starts in the project folder instead of home.
function M.terminal()
  local function launch()
    local window = hl.get_active_window()
    local monitor = hl.get_active_monitor()
    local name = monitor and space_of(monitor.active_workspace)
    local space = name and state.spaces[name]

    if not (space and space.dir) then
      if window and window.pid then
        hl.exec_cmd("omarchy-launch-terminal --pid=" .. window.pid)
      else
        hl.exec_cmd("omarchy-launch-terminal")
      end
      return
    end

    local dir = o.shell_quote(space.dir)
    local pid = (window and window.pid) and tostring(window.pid) or ""
    hl.exec_cmd("d=$(omarchy-cmd-terminal-cwd " .. pid .. " 2>/dev/null); "
      .. "{ [ -z \"$d\" ] || [ \"$d\" = \"$HOME\" ]; } && d=" .. dir .. "; "
      .. "[ -d \"$d\" ] || d=$HOME; "
      .. "exec setsid uwsm-app -- xdg-terminal-exec --dir=\"$d\"")
  end

  o.bind_commands[launch] = "omarchy-launch-terminal"
  return launch
end

-- Herdr, but in a space it attaches the space's own persistent session, started
-- in the project folder, so each project keeps its agents running apart.
function M.herdr()
  local function launch()
    local monitor = hl.get_active_monitor()
    local name = monitor and space_of(monitor.active_workspace)
    local space = name and state.spaces[name]

    if not (space and space.dir) then
      hl.exec_cmd("omarchy-launch-terminal herdr")
      return
    end

    local session = name:gsub("[^%w_.-]", "-")
    hl.exec_cmd("d=" .. o.shell_quote(space.dir) .. "; [ -d \"$d\" ] || d=$HOME; "
      .. "exec setsid uwsm-app -- xdg-terminal-exec --dir=\"$d\" herdr --session " .. o.shell_quote(session))
  end

  o.bind_commands[launch] = "omarchy-launch-terminal herdr"
  return launch
end

-- ---------------------------------------------------------------------------
-- Apps never pull you out of a space
--
-- Hyprland focuses a window that asks to be activated, wherever it is, so
-- opening an app that was already open, or a link, pulled you into whichever
-- space its window was in. Now a window in another space comes to you when you
-- asked for it: you picked its app in the launcher a moment ago, or focused it
-- with a launch-or-focus key, the dock or a script. It gets a workspace of its
-- own, so what you were looking at is never split. Otherwise it stays where it
-- is, and its space is marked for attention in the switcher and the bar until
-- you go there. Within a space, and for scratchpads, nothing changes.

-- Layers whose closing means you just launched something, and for how long
-- after that an app activating counts as you asking for it.
local LAUNCHERS = { ["omarchy-menu"] = true, ["omarchy-dock-apps"] = true }
local LAUNCH_SECONDS = 6
local launched_at = nil

hl.on("layer.closed", function(layer)
  if layer and LAUNCHERS[layer.namespace] then
    launched_at = os.time()
  end
end)

-- Where a window or the screen is: a space name, "" for home, nil for a
-- special workspace.
local function place(workspace)
  if not workspace or workspace.special then
    return nil
  end
  return space_of(workspace) or ""
end

-- Where Project Spaces moved a window and why, newest last, so a window that
-- turns up somewhere unexpected can be explained: placements.log in the state
-- folder, and the one before it in placements.log.1.
local PLACEMENTS = STATE_DIR .. "/placements.log"

local function short(path)
  if type(path) ~= "string" then
    return "?"
  elseif path == HOME or path:sub(1, #HOME + 1) == HOME .. "/" then
    return "~" .. path:sub(#HOME + 1)
  end
  return path
end

local function log(line)
  pcall(function()
    local file = io.open(PLACEMENTS, "a")
    if not file then
      return
    end
    file:write(os.date("%Y-%m-%d %H:%M:%S") .. "  " .. line .. "\n")
    local size = file:seek("end")
    file:close()
    if size and size > 65536 then
      os.rename(PLACEMENTS, PLACEMENTS .. ".1")
    end
  end)
end

-- `from` is where the window was, read before it moved: a window always says
-- where it is now.
local function trace(window, from, target, why)
  pcall(function()
    local title = tostring(window.title or ""):gsub("%c", " "):sub(1, 60)
    log(string.format("%s %q: %s -> %s, %s", tostring(window.class or "?"), title, bare(from or "?"), bare(target),
      why or "?"))
  end)
end

-- Move a window into the space in front of you, or home: onto the workspace
-- you're on if that's empty, or else the first empty one there, taking you with
-- it. Only with every slot taken does it join the workspace you're on.
local function bring(window, monitor)
  local from = window.workspace and window.workspace.name
  local workspace = monitor.active_workspace
  local name, number = space_of(workspace)
  local current = slot_of(number or workspace.id)
  local here = workspace.id < 0 and ("name:" .. bare(workspace.name)) or tostring(workspace.id)
  local address = "address:" .. window.address

  local function target_of(slot)
    if name then
      return selector(name, monitor, slot)
    end
    return tostring(o.workspaces.workspace_id(monitor, slot))
  end

  local slot = nil
  if (workspace.windows or 0) > 0 then
    for candidate = 1, SLOTS do
      local existing = hl.get_workspace(target_of(candidate))
      if not existing or (existing.windows or 0) == 0 then
        slot = candidate
        break
      end
    end
  end

  if not slot or target_of(slot) == here then
    hl.dispatch(hl.dsp.window.move({ workspace = here, follow = false, window = address }))
    trace(window, from, here, "asked for here")
    return
  end
  sliding(slot > current, function()
    hl.dispatch(hl.dsp.window.move({ workspace = target_of(slot), follow = true, window = address }))
  end)
  trace(window, from, target_of(slot), "asked for here")
end

-- The space a window is in, when that isn't where you are; nil otherwise.
local function elsewhere(window, monitor)
  if not window or not monitor then
    return nil
  end
  local there = place(window.workspace)
  local here = place(monitor.active_workspace)
  if there == nil or here == nil or there == here then
    return nil
  end
  return there
end

-- ---------------------------------------------------------------------------
-- Windows open where they were started
--
-- Something you started and then left opens where you left it, as if you'd
-- stayed, without taking focus: an app that a long command or an agent runs, or
-- a dialog it shows. A new window's process is followed back to the window it
-- was started from, a terminal or an app. A process that already has windows
-- places its next one itself, as a browser opening a new window does.
--
-- A browser that a program drives, as agents' browser tools do, never opens
-- where you're looking. It gets a workspace of its own in the agent's project,
-- never takes focus or asks for attention, and keeps drawing out of sight, so
-- the agent's screenshots still work.

local function read(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local data = file:read("a")
  file:close()
  return data
end

-- Flags a browser is started with when a program drives it: Playwright,
-- Puppeteer, Selenium and agents' browser tools each use one of them.
local DRIVEN = {
  "\0--remote-debugging-pipe", "\0--remote-debugging-port", "\0--enable-automation\0",
  "\0-marionette\0", "\0--marionette\0", "\0-juggler-pipe\0", "\0-juggler\0",
}

local function driven(pid)
  local cmdline = type(pid) == "number" and pid > 0 and read("/proc/" .. pid .. "/cmdline")
  if not cmdline then
    return false
  end
  cmdline = "\0" .. cmdline
  for _, flag in ipairs(DRIVEN) do
    if cmdline:find(flag, 1, true) then
      return true
    end
  end
  return false
end

-- Servers that run terminal panes apart from any window: a process started in
-- a pane has no window above it to go by.
local HOSTS = { herdr = true, ["tmux: server"] = true, zellij = true, SCREEN = true }

local function recency(window)
  local id = window.focus_history_id
  return (type(id) == "number" and id >= 0) and id or math.huge
end

-- The window a process was started from: the nearest process above it with a
-- window, and of that process's windows the one used last. Also whether a
-- pane's server came first.
local function origin_of(pid, windows)
  local owners = {}
  for _, window in ipairs(windows) do
    local owner = window.pid and owners[window.pid]
    if window.pid and (not owner or recency(window) < recency(owner)) then
      owners[window.pid] = window
    end
  end

  local current = pid
  for _ = 1, 64 do
    local status = read("/proc/" .. current .. "/status")
    local parent = status and tonumber(status:match("\nPPid:%s*(%d+)"))
    if not parent or parent <= 1 then
      return nil, false
    end
    if owners[parent] then
      return owners[parent], false
    end
    local comm = read("/proc/" .. parent .. "/comm")
    if comm and HOSTS[(comm:gsub("%s+$", ""))] then
      return nil, true
    end
    current = parent
  end
  return nil, false
end

-- The folder a process was started in, as the shell or program that started it
-- said.
local function folder_of(pid)
  local environ = read("/proc/" .. pid .. "/environ")
  return environ and ("\0" .. environ):match("\0PWD=([^\0]+)")
end

-- A path with its "." and ".." steps taken.
local function tidy(path)
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." then
      parts[#parts] = nil
    elseif part ~= "." then
      parts[#parts + 1] = part
    end
  end
  return "/" .. table.concat(parts, "/")
end

-- A folder in a git worktree checked out away from its repository, as T3 Code
-- checks out a thread's own branch under ~/.t3/worktrees, stands for the same
-- folder in the repository's own checkout.
local function checkout_of(dir)
  local path = dir
  while path do
    local file = io.open(path .. "/.git", "rb")
    if file then
      local text = file:read("a")
      file:close()
      local gitdir = text and text:match("^gitdir:%s*(.-)%s*$")
      if gitdir and gitdir ~= "" then
        if gitdir:sub(1, 1) ~= "/" then
          gitdir = tidy(path .. "/" .. gitdir)
        end
        local main = gitdir:match("^(.+)/%.git/worktrees/[^/]+/*$")
        if main then
          return main .. dir:sub(#path + 1)
        end
      end
      return dir
    end
    path = path:match("^(.+)/[^/]*$")
  end
  return dir
end

-- The listed space whose folder a process runs in, the innermost one. A space
-- whose folder is home itself doesn't count, since everything is in there.
local function folder_space(pid)
  local dir = folder_of(pid)
  if not dir then
    return nil
  end
  dir = checkout_of(dir)
  local best, length = nil, 0
  for name, space in pairs(state.spaces) do
    local root = space.pinned and space.dir
    if root and root ~= HOME and #root > length and (dir == root or dir:sub(1, #root + 1) == root .. "/") then
      best, length = name, #root
    end
  end
  return best
end

local function on_screen()
  local shown = {}
  for _, monitor in ipairs(hl.get_monitors()) do
    if monitor.active_workspace then
      shown[monitor.active_workspace.id] = true
    end
    if monitor.active_special_workspace then
      shown[monitor.active_special_workspace.id] = true
    end
  end
  return shown
end

-- A workspace as Hyprland takes it in a dispatch.
local function selector_of(workspace)
  if workspace.special then
    return bare(workspace.name)
  end
  return workspace.id < 0 and ("name:" .. bare(workspace.name)) or tostring(workspace.id)
end

-- The first empty workspace of a space, or of home (""), on a monitor, other
-- than one on screen.
local function free_workspace(name, monitor, shown)
  for slot = 1, SLOTS do
    local target = name ~= "" and selector(name, monitor, slot) or tostring(o.workspaces.workspace_id(monitor, slot))
    local existing = hl.get_workspace(target)
    if not existing or ((existing.windows or 0) == 0 and not shown[existing.id]) then
      return target
    end
  end
  return nil
end

-- The space and app bin/project-spaces-app started a process as a copy for. It
-- leaves a record for its own process, which becomes the app, with the
-- process's start time, so a reused pid doesn't count.
local function recorded(pid)
  if type(pid) ~= "number" or pid <= 1 then
    return nil
  end
  local record = read(STATE_DIR .. "/copies/" .. pid)
  local space, app, start = nil, nil, nil
  if record then
    space, app, start = record:match("^([^\t\n]+)\t([^\t\n]+)\t(%d+)")
  end
  if not space then
    return nil
  end
  local stat = read("/proc/" .. pid .. "/stat")
  local count, field = 0, nil
  for value in ((stat and stat:match("^.*%) (.*)$")) or ""):gmatch("%S+") do
    count = count + 1
    if count == 20 then
      field = value
      break
    end
  end
  if field ~= start then
    return nil
  end
  return space, app
end

-- The space and app of the project's copy a window belongs to: the copy's own
-- process, or a process it started that has the app's class, so what the
-- copy's programs open, such as an agent's browser, doesn't count.
local function copy_of(window)
  if not window or type(window.pid) ~= "number" then
    return nil
  end
  local space, app = recorded(window.pid)
  local own = space ~= nil
  local pid = window.pid
  for _ = 1, 8 do
    if space then
      break
    end
    local status = read("/proc/" .. pid .. "/status")
    pid = status and tonumber(status:match("\nPPid:%s*(%d+)"))
    if not pid or pid <= 1 then
      break
    end
    space, app = recorded(pid)
  end

  local recipe = app and recipes[app]
  if space and valid(space) and recipe and (own or window.class == recipe.class) then
    return space, app
  end
  return nil
end

local function has_copy(name, app)
  local space = name and state.spaces[name]
  if not (space and space.pinned and space.apps) then
    return false
  end
  for _, id in ipairs(space.apps) do
    if id == app then
      return true
    end
  end
  return false
end

-- The app a window is, when some project has a copy of it.
local function app_of(window)
  local space, app = copy_of(window)
  if space then
    return app
  end
  for id, recipe in pairs(recipes) do
    if window and window.class == recipe.class then
      for name in pairs(state.spaces) do
        if has_copy(name, id) then
          return id
        end
      end
    end
  end
  return nil
end

-- What asking for an app should get you where you are, when a project has a
-- copy of it: the copy of the project you're in, if it has one, or else the
-- app as you started it, which everywhere else shares. Returns the app, where
-- the window you want belongs (a space, or "" for the shared one) and that
-- window, if it's open; nil for an app without copies.
local function route(window, monitor)
  local app = app_of(window)
  local here = app and place(monitor.active_workspace)
  if not here then
    return nil
  end
  local wanted = has_copy(here, app) and here or ""
  local class = recipes[app].class
  local best = nil
  for _, other in ipairs(hl.get_windows()) do
    if other.workspace and (other.class == class or other.address == window.address)
        and (copy_of(other) or "") == wanted then
      if other.address == window.address then
        return app, wanted, other
      end
      if not best or recency(other) < recency(best) then
        best = other
      end
    end
  end
  return app, wanted, best
end

local function start(app, space)
  hl.exec_cmd("setsid uwsm-app -- " .. o.shell_quote(APP_SCRIPT) .. " --space " .. o.shell_quote(space)
    .. " " .. o.shell_quote(app))
end

-- Answer a request for a window that's in another space: bring it here, or, for
-- an app a project has a copy of, bring or start the one that belongs here.
-- Returns the window to focus, or nil while one starts.
local function serve(window, monitor)
  local app, wanted, target = route(window, monitor)
  if not app then
    bring(window, monitor)
    return window
  end
  if not target then
    start(app, wanted)
    return nil
  end
  if elsewhere(target, monitor) then
    bring(target, monitor)
  end
  return target
end

-- Hyprland's own focus dispatcher. Focusing a window through Lua is wrapped
-- further down, once: a reload finds the original under the wrapper it left.
local wrapped = rawget(_G, "__project_spaces_focus") or setmetatable({}, { __mode = "k" })
rawset(_G, "__project_spaces_focus", wrapped)
local focus = wrapped[hl.dsp.focus] or hl.dsp.focus

-- Keep a window from taking focus when it activates this once.
local function hold(window)
  local address = "address:" .. window.address
  hl.dispatch(hl.dsp.window.set_prop({ prop = "focus_on_activate", value = "0", window = address }))
  hl.timer(function()
    if hl.get_window(address) then
      hl.dispatch(hl.dsp.window.set_prop({ prop = "focus_on_activate", value = "unset", window = address }))
    end
  end, { type = "oneshot", timeout = 1 })
end

-- The project an agent's browser belongs to: for an agent in a project's own
-- copy of an app, that project, and otherwise the project whose folder the
-- agent works in. One working outside every project's folder belongs to none,
-- and its browser goes home, even when a window in a project started it: a
-- terminal you took to another folder, or the app everywhere else shares,
-- which runs every project's threads. Only a project whose folder is home
-- itself, and so takes in everything, keeps one started there.
local function agent_space(window, origin)
  local own = origin and copy_of(origin)
  if own then
    return own
  end
  local name = folder_space(window.pid)
  if name then
    return name
  end
  local there = origin and not app_of(origin) and place(origin.workspace)
  local space = there and state.spaces[there]
  if space and space.dir == HOME then
    return there
  end
  return ""
end

-- Where a new window that opened in front of you belongs instead: a workspace
-- and why, or nil to leave it.
local function destination(window, agent, shown)
  -- A project's copy opens in its project, on the workspace you were last on
  -- there.
  local own = copy_of(window)
  if own then
    if place(window.workspace) == own then
      return nil
    end
    local monitor = hl.get_active_monitor()
    local space = state.spaces[own]
    return selector(own, monitor, (space and space.slots and space.slots[monitor.name]) or 1), "its project's own copy"
  end

  local windows = hl.get_windows()
  local siblings = {}
  for _, other in ipairs(windows) do
    if other.pid == window.pid and other.address ~= window.address and other.workspace then
      siblings[#siblings + 1] = other
    end
  end

  if agent then
    -- With the browser's other windows, unless you're looking at one of them;
    -- else on a workspace of its own where the agent is.
    local latest = nil
    for _, other in ipairs(siblings) do
      if shown[other.workspace.id] then
        return nil
      end
      if not latest or recency(other) < recency(latest) then
        latest = other
      end
    end
    if latest then
      return selector_of(latest.workspace), "an agent's browser, with its other windows"
    end

    local origin = origin_of(window.pid, windows)
    local monitor = (origin and origin.monitor) or hl.get_active_monitor()
    return free_workspace(agent_space(window, origin), monitor, shown),
      "an agent's browser, working in " .. short(folder_of(window.pid))
  end

  if #siblings > 0 then
    return nil
  end
  local origin, hosted = origin_of(window.pid, windows)
  if origin then
    if origin.workspace and not shown[origin.workspace.id] then
      return selector_of(origin.workspace), "started from " .. tostring(origin.class or "a window") .. " there"
    end
    return nil
  end

  -- Started in a pane: the space its folder belongs to, on the workspace you
  -- were last on there.
  if hosted then
    local name = folder_space(window.pid)
    local monitor = hl.get_active_monitor()
    if name and name ~= place(monitor.active_workspace) then
      local space = state.spaces[name]
      return selector(name, monitor, (space.slots and space.slots[monitor.name]) or 1),
        "started in a terminal pane in " .. short(folder_of(window.pid))
    end
  end
  return nil
end

local warned = false

-- Hyprland announces a new window before it decides on focus, so it can still
-- go somewhere else without taking focus.
hl.on("window.open", function(window)
  if not window or type(window.pid) ~= "number" or window.pid <= 0 then
    return
  end

  local ok, err = pcall(function()
    local address = "address:" .. window.address
    local function prop(name, value)
      hl.dispatch(hl.dsp.window.set_prop({ prop = name, value = value, window = address }))
    end

    local agent = driven(window.pid)
    if agent then
      prop("focus_on_activate", "0")
      prop("render_unfocused", "1")
    end

    -- Only a window opening in front of you: a rule may have put it elsewhere.
    local shown = on_screen()
    local workspace = window.workspace
    if not workspace or not shown[workspace.id] then
      return
    end
    local target, why = destination(window, agent, shown)
    if not target and not agent then
      return
    end

    prop("no_focus", "1")
    -- Hyprland hides a window that opens under a fullscreen one, wherever it
    -- goes next, until it moves again.
    local hidden = target and workspace.has_fullscreen and not window.floating
    if target then
      prop("no_anim", "1")
      hl.dispatch(hl.dsp.window.move({ workspace = target, follow = false, window = address }))
      trace(window, workspace.name, target, why)
    end

    hl.timer(function()
      local placed = hl.get_window(address)
      if not placed then
        return
      end
      if hidden and placed.workspace then
        local there = selector_of(placed.workspace)
        hl.dispatch(hl.dsp.window.move({ workspace = "special:spaces-settle", follow = false, window = address }))
        hl.dispatch(hl.dsp.window.move({ workspace = there, follow = false, window = address }))
      end
      prop("no_focus", "unset")
      if target then
        prop("no_anim", "unset")
      end
    end, { type = "oneshot", timeout = 1 })
  end)

  if not ok and not warned then
    warned = true
    hl.exec_cmd(o.notify("Spaces: " .. tostring(err)))
  end
end)

-- Hyprland reports the activation before it decides to focus, so the window
-- can still be brought here, or kept from taking focus this once.
hl.on("window.urgent", function(window)
  -- A browser an agent drives never takes focus or asks for attention.
  if window and driven(window.pid) then
    hl.dispatch(hl.dsp.window.set_prop({ prop = "focus_on_activate", value = "0", window = "address:" .. window.address }))
    return
  end
  local monitor = hl.get_active_monitor()
  if switching or unsettled(monitor) then
    return
  end
  local there = elsewhere(window, monitor)
  if not there then
    return
  end

  -- A project's copy never leaves its project, so it isn't what you just asked
  -- for here.
  if launched_at and os.time() - launched_at <= LAUNCH_SECONDS and not copy_of(window) then
    launched_at = nil
    local ok, err = pcall(function()
      local target = serve(window, monitor)
      if not target or target.address ~= window.address then
        hold(window)
        if target then
          hl.dispatch(focus({ window = "address:" .. target.address }))
        end
      end
    end)
    if not ok then
      hl.exec_cmd(o.notify("Spaces: " .. tostring(err)))
    end
    return
  end

  hold(window)

  if not state.attention[there] then
    state.attention[there] = true
    save()
  end
end)

-- Focusing a window through Lua, as Omarchy's launch-or-focus keys, the dock
-- and scripts do, brings the window here first, or, for an app a project has
-- a copy of, the one that belongs here. Not while monitors come and go:
-- Omarchy then focuses the window you were on again, wherever it is.
local function focus_here(args)
  if not switching and type(args) == "table" and type(args.window) == "string" then
    local ok, instead = pcall(function()
      local monitor = hl.get_active_monitor()
      local window = hl.get_window(args.window)
      if unsettled(monitor) or not elsewhere(window, monitor) then
        return nil
      end
      local target = serve(window, monitor)
      if not target then
        return { monitor = monitor.name }
      elseif target.address ~= window.address then
        return { window = "address:" .. target.address }
      end
      return nil
    end)
    if ok and instead then
      args = instead
    end
  end
  return focus(args)
end
wrapped[focus_here] = focus
hl.dsp.focus = focus_here

-- ---------------------------------------------------------------------------
-- Monitors coming and going
--
-- Omarchy gives each monitor a block of ten workspace numbers. When a monitor
-- is unplugged, Hyprland moves its workspaces to another, and Omarchy
-- renumbers the numbered ones into that monitor's block, after its own,
-- remembering where each came from so it goes back under its old number when
-- that monitor returns (default/hypr/monitor-workspaces.lua). A space's
-- workspaces carry their number in their name, which Omarchy leaves alone, so
-- they kept the unplugged monitor's numbers: the bar listed them after the
-- monitor's own, numbered 1, 2, 3 a second time, and Super + 1 went to an
-- empty workspace instead of them. They now do as the numbered ones do,
-- renamed rather than renumbered. state.merged remembers where each came
-- from: its name there, that monitor's block, its id, which a rename keeps,
-- and the Hyprland session, since ids start over in the next one.

local SESSION = os.getenv("HYPRLAND_INSTANCE_SIGNATURE") or ""

local function number_block(number)
  return (number - 1) // SLOTS
end

-- The plugged-in monitor whose block this is.
local function owner(block, list)
  for _, monitor in ipairs(list) do
    if block_of(monitor) == block then
      return monitor
    end
  end
  return nil
end

local function workspace_by_id(id)
  for _, workspace in ipairs(hl.get_workspaces()) do
    if workspace.id == id then
      return workspace
    end
  end
  return nil
end

local function free(name)
  return hl.get_workspace("name:" .. name) == nil
end

-- Rename a space's workspace, carrying where it came from with it.
local function rename(workspace, name, why)
  local old = bare(workspace.name)
  hl.dispatch(hl.dsp.workspace.rename({ workspace = "name:" .. old, name = name }))
  state.merged[name] = state.merged[old]
  state.merged[old] = nil
  log(string.format("workspace %s -> %s, %s", old, name, why))
end

-- A space's workspace in a block: under its own slot there when that's free,
-- else the first free one. Nil when all ten are taken.
local function adopted(space, number, block)
  local own = space .. ":" .. (block * SLOTS + slot_of(number))
  if free(own) then
    return own
  end
  for slot = 1, SLOTS do
    local name = space .. ":" .. (block * SLOTS + slot)
    if free(name) then
      return name
    end
  end
  return nil
end

-- One past the highest a space has in a block, as Omarchy appends an unplugged
-- monitor's workspaces after another's, or any free one when the last is taken.
local function appended(space, block)
  local highest = block * SLOTS
  for _, workspace in ipairs(hl.get_workspaces()) do
    local name, number = space_of(workspace)
    if name == space and number_block(number) == block and number > highest then
      highest = number
    end
  end
  if highest < block * SLOTS + SLOTS then
    return space .. ":" .. (highest + 1)
  end
  return adopted(space, highest, block)
end

-- After Omarchy has reconciled the numbered workspaces: a space's workspaces
-- go back to their monitor when it returns, one on a plugged-in monitor other
-- than its own goes to its own or joins the block it's on, and one whose
-- monitor is unplugged joins the block of the monitor it waits on.
local function arrange(added, gone)
  local list, blocks = {}, {}
  for _, monitor in ipairs(monitors()) do
    if monitor.name ~= gone then
      list[#list + 1] = monitor
      blocks[monitor.name] = block_of(monitor)
    end
  end
  if #list == 0 then
    return
  end

  -- Back to their own monitor, under their old names when those are free. A
  -- record whose workspace has gone, or that a past session left, goes.
  local names = {}
  for name in pairs(state.merged) do
    names[#names + 1] = name
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local origin = state.merged[name]
    local workspace = hl.get_workspace("name:" .. name)
    if type(origin) ~= "table" or origin.session ~= SESSION or not workspace or workspace.id ~= origin.id
      or not space_of(workspace) then
      state.merged[name] = nil
    else
      local monitor = owner(origin.block, list)
      if monitor then
        state.merged[name] = nil
        if not workspace.monitor or workspace.monitor.name ~= monitor.name then
          hl.dispatch(hl.dsp.workspace.move({ workspace = "name:" .. name, monitor = monitor.name }))
        end
        local space, number = space_of(workspace)
        local was_space, was = tostring(origin.name):match("^(.+):(%d+)$")
        if was_space == space and number_block(tonumber(was)) == blocks[monitor.name] and free(origin.name) then
          rename(workspace, origin.name, "its monitor is back")
        elseif number_block(number) ~= blocks[monitor.name] then
          local target = adopted(space, number, blocks[monitor.name])
          if target then
            rename(workspace, target, "its monitor is back")
          end
        end
      end
    end
  end

  -- On a plugged-in monitor other than its own: back to its own when a monitor
  -- has just arrived, as that is one returning to what an unplug left
  -- elsewhere, and otherwise into the block of the monitor it's on, so its
  -- windows don't jump screens. An empty one is left to go away.
  for _, workspace in ipairs(hl.get_workspaces()) do
    local space, number = space_of(workspace)
    if space and (workspace.windows or 0) > 0 and workspace.monitor then
      local home = owner(number_block(number), list)
      if home and home.name ~= workspace.monitor.name then
        local here = blocks[workspace.monitor.name]
        local target = not added and here and adopted(space, number, here)
        if target then
          rename(workspace, target, "it was moved to " .. workspace.monitor.name)
        else
          local name = bare(workspace.name)
          hl.dispatch(hl.dsp.workspace.move({ workspace = "name:" .. name, monitor = home.name }))
          log(string.format("workspace %s -> %s, its monitor is back", name, home.name))
        end
      end
    end
  end

  -- Whose monitor is unplugged: into the block of the monitor it waits on,
  -- after the space's own there, remembering where it came from. One with no
  -- room left stays a visitor.
  local guests = {}
  for _, workspace in ipairs(hl.get_workspaces()) do
    local space, number = space_of(workspace)
    if space and (workspace.windows or 0) > 0 and workspace.monitor and blocks[workspace.monitor.name]
      and not owner(number_block(number), list) then
      guests[#guests + 1] = { workspace = workspace, space = space, number = number }
    end
  end
  table.sort(guests, function(left, right)
    if left.number ~= right.number then
      return left.number < right.number
    end
    return left.space < right.space
  end)
  for _, guest in ipairs(guests) do
    local old = bare(guest.workspace.name)
    local target = appended(guest.space, blocks[guest.workspace.monitor.name])
    if target then
      -- One merged before keeps the monitor it first came from.
      if not state.merged[old] then
        state.merged[old] = {
          name = old, block = number_block(guest.number), id = guest.workspace.id, session = SESSION,
        }
      end
      rename(guest.workspace, target, "its monitor was unplugged")
    end
  end

  save()
end

-- What a monitor shows once Omarchy has reconciled it: what it showed of a
-- space before, wherever a rename left that, or the space you're in when it
-- has just arrived or what it showed went elsewhere. Nil to leave it.
local function view_of(monitor, before, fresh, wanted)
  local showing = monitor.active_workspace
  local view = before and workspace_by_id(before)
  if view and view.monitor and view.monitor.name == monitor.name then
    if showing and showing.id == view.id then
      return nil
    end
    return "name:" .. bare(view.name)
  end
  if wanted == "" or not (before or fresh) or place(showing) == wanted then
    return nil
  end
  local space = state.spaces[wanted]
  return selector(wanted, monitor, (space and space.slots and space.slots[monitor.name]) or 1)
end

local arrange_warned = false

-- Omarchy reconciles the monitors whenever one comes or goes, and on every
-- config reload: it puts each on a numbered workspace of its own and focuses
-- the window you were on again. Neither is you going home or asking for that
-- window, so nothing here takes it as such. Afterwards the space's workspaces
-- are arranged, and each monitor goes back to what it showed of a space. The
-- events call through o.workspaces, so wrapping the function here reaches them.
local reconcile = o.workspaces.reconcile
o.workspaces.reconcile = function(added, gone)
  local views = {}
  for _, monitor in ipairs(hl.get_monitors()) do
    if monitor.name ~= gone and space_of(monitor.active_workspace) then
      views[monitor.name] = monitor.active_workspace.id
    end
  end
  local focused = hl.get_active_monitor()
  local wanted = valid(state.current) and state.current or ""
  local before = settled

  switching = true
  local ok, err = pcall(reconcile, added, gone)
  local arranged, problem = pcall(arrange, added, gone)

  pcall(function()
    -- The window you were on, which Omarchy focused again, stays in view.
    local window = hl.get_active_window()
    local kept = wanted ~= "" and window and window.workspace and place(window.workspace) == wanted
      and window.workspace.id
    local restored = false
    for _, monitor in ipairs(monitors()) do
      local showing = monitor.active_workspace
      if monitor.name ~= gone and monitor.name ~= STAND_IN and not (kept and showing and showing.id == kept) then
        local target = view_of(monitor, views[monitor.name], not before[monitor.name], wanted)
        if target then
          show(monitor, target)
          restored = true
        end
      end
    end
    if restored and focused and focused.name ~= gone and focused.name ~= STAND_IN and hl.get_monitor(focused.name) then
      hl.dispatch(hl.dsp.focus({ monitor = focused.name }))
    end
  end)

  settled = {}
  for _, monitor in ipairs(monitors()) do
    if monitor.name ~= gone then
      settled[monitor.name] = true
    end
  end
  switching = false
  sync()

  if not arranged and not arrange_warned then
    arrange_warned = true
    hl.exec_cmd(o.notify("Spaces: " .. tostring(problem)))
  end
  if not ok then
    error(err, 0)
  end
end

M.state = state

-- What a window counts as, for checking from outside: the space and app of a
-- project's copy, and what asking for its app gets you where you are (the app,
-- the space it should come from, "" for the shared one, and the window).
function M.copy_of(address)
  return copy_of(hl.get_window(address))
end

function M.route(address)
  local app, wanted, target = route(hl.get_window(address), hl.get_active_monitor())
  return app, wanted, target and target.address
end

o.spaces = M

-- ---------------------------------------------------------------------------
-- Keys. Last, so a mistake above leaves Omarchy's own bindings in place.

for slot = 1, SLOTS do
  local key = "code:" .. tostring(slot + 9)
  o.rebind("SUPER + " .. key, "Switch to slot " .. slot, M.focus(slot))
  o.rebind("SUPER + SHIFT + " .. key, "Move window to slot " .. slot, M.move_window(slot))
  o.rebind("SUPER + SHIFT + ALT + " .. key, "Move window silently to slot " .. slot, M.move_window(slot, false))
end

o.rebind("SUPER + TAB", "Next workspace", M.cycle(1))
o.rebind("SUPER + SHIFT + TAB", "Previous workspace", M.cycle(-1))
o.rebind("SUPER + mouse_down", "Scroll active workspace forward", M.cycle(1))
o.rebind("SUPER + mouse_up", "Scroll active workspace backward", M.cycle(-1))

o.rebind("SUPER + P", "Switch space", SWITCHER) -- was: Pseudo window
o.bind("SUPER + ALT + P", "Previous space", M.back())
o.rebind("SUPER + RETURN", "Terminal", M.terminal())
o.rebind("SUPER + CTRL + RETURN", "Herdr", M.herdr())

return M
