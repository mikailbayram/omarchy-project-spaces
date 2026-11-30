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
local state = { current = "", previous = "", home = {}, spaces = {}, attention = {} }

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
    local keys = {}
    for key in pairs(value) do
      keys[#keys + 1] = tostring(key)
    end
    table.sort(keys)

    local parts = {}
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

-- Spaces named in ~/.config/omarchy-spaces/spaces.lua: the ones the switcher
-- shows, in that order, with the colour and icon their cards take. Any other
-- name still works as a space through o.spaces.switch, as a folder in ~/Work.
local function load_config()
  for _, space in pairs(state.spaces) do
    space.pinned = nil
    space.color = nil
    space.icon = nil
    space.image = nil
  end

  local chunk = loadfile(CONFIG_DIR .. "/spaces.lua", "t", {})
  local ok, list = false, nil
  if chunk then
    ok, list = pcall(chunk)
  end
  if not ok or type(list) ~= "table" then
    return
  end

  for index, item in ipairs(list) do
    if type(item) == "table" and valid(item.name) then
      local dir = type(item.dir) == "string" and (item.dir:gsub("^~", HOME)) or nil
      local space = entry(item.name, dir)
      space.dir = dir or space.dir
      space.pinned = index
      space.color = color_of(item.color)
      space.icon = icon_of(item.icon)
      space.image = image_of(item.image, space.dir)
    end
  end
end

load_config()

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

-- Keep state in step with what's on screen, however it got there: a key, a
-- click in the bar, or a notification focusing a window in another space.
local function sync()
  if switching then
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

-- Move a window into the space in front of you, or home: onto the workspace
-- you're on if that's empty, or else the first empty one there, taking you with
-- it. Only with every slot taken does it join the workspace you're on.
local function bring(window, monitor)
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
    return
  end
  sliding(slot > current, function()
    hl.dispatch(hl.dsp.window.move({ workspace = target_of(slot), follow = true, window = address }))
  end)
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

-- Hyprland reports the activation before it decides to focus, so the window
-- can still be brought here, or kept from taking focus this once.
hl.on("window.urgent", function(window)
  if switching then
    return
  end
  local monitor = hl.get_active_monitor()
  local there = elsewhere(window, monitor)
  if not there then
    return
  end

  if launched_at and os.time() - launched_at <= LAUNCH_SECONDS then
    launched_at = nil
    local ok, err = pcall(bring, window, monitor)
    if not ok then
      hl.exec_cmd(o.notify("Spaces: " .. tostring(err)))
    end
    return
  end

  local address = "address:" .. window.address
  hl.dispatch(hl.dsp.window.set_prop({ prop = "focus_on_activate", value = "0", window = address }))
  hl.timer(function()
    if hl.get_window(address) then
      hl.dispatch(hl.dsp.window.set_prop({ prop = "focus_on_activate", value = "unset", window = address }))
    end
  end, { type = "oneshot", timeout = 1 })

  if not state.attention[there] then
    state.attention[there] = true
    save()
  end
end)

-- Focusing a window through Lua, as Omarchy's launch-or-focus keys, the dock
-- and scripts do, brings the window here first. Wrapped once: a reload finds
-- the original under the wrapper it left.
local wrapped = rawget(_G, "__project_spaces_focus") or setmetatable({}, { __mode = "k" })
rawset(_G, "__project_spaces_focus", wrapped)
local focus = wrapped[hl.dsp.focus] or hl.dsp.focus
local function focus_here(args)
  if not switching and type(args) == "table" and type(args.window) == "string" then
    pcall(function()
      local monitor = hl.get_active_monitor()
      local window = hl.get_window(args.window)
      if elsewhere(window, monitor) then
        bring(window, monitor)
      end
    end)
  end
  return focus(args)
end
wrapped[focus_here] = focus
hl.dsp.focus = focus_here

-- Omarchy puts every monitor back on a numbered workspace of its own whenever it
-- reconciles them, which includes every config reload. Put a monitor that was
-- showing a space back on it afterwards. The events call through o.workspaces,
-- so wrapping the function here reaches them.
local reconcile = o.workspaces.reconcile
o.workspaces.reconcile = function(added, gone)
  local views = {}
  for _, monitor in ipairs(hl.get_monitors()) do
    if monitor.name ~= gone and space_of(monitor.active_workspace) then
      views[monitor.name] = "name:" .. bare(monitor.active_workspace.name)
    end
  end
  local focused = hl.get_active_monitor()

  -- Reconciling puts each monitor on a numbered workspace for a moment. While a
  -- space is on screen that is no visit home, so it isn't tracked: otherwise it
  -- would become home's workspace, and the space we're in the previous one.
  if next(views) ~= nil then
    switching = true
  end
  local ok, err = pcall(reconcile, added, gone)

  local restored = false
  switching = true
  pcall(function()
    for name, target in pairs(views) do
      local monitor = hl.get_monitor(name)
      if monitor and (not monitor.active_workspace or "name:" .. bare(monitor.active_workspace.name) ~= target) then
        show(monitor, target)
        restored = true
      end
    end
    if restored and focused and hl.get_monitor(focused.name) then
      hl.dispatch(hl.dsp.focus({ monitor = focused.name }))
    end
  end)
  switching = false

  if not ok then
    error(err, 0)
  end
end

M.state = state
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
