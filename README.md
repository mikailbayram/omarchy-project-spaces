# Project Spaces for Omarchy

A set of workspaces for each project. Press **Super + P**, pick a project, and
every monitor flips to that project's own workspaces. **Super + 1…0** then move
between that project's workspaces, so the number keys mean the same thing in
every project. Press **Super + P** again and **Enter** to flip back.

![The Project Spaces switcher](preview.png)

- **A switcher you can see at a glance:** a card for each project, with its
  logo or in its own colour, and the apps open in it. Number keys jump straight
  to a project.
- **Workspaces per project:** each project keeps its own windows and remembers
  which workspace you were on, on every monitor.
- **Home stays as it was:** outside a project you have Omarchy's ordinary
  numbered workspaces.
- **The bar follows along:** it shows the current project's name, with its logo
  as a favicon, and its workspaces. Click the name to open the switcher.
- **Terminals start in the project folder**, and Herdr attaches a session of
  the project's own.
- **Apps of its own:** a project can run its own copy of an app that otherwise
  runs only once, such as T3 Code.

## Requirements

- Omarchy 4.5 or later: the Lua Hyprland config and the Omarchy shell. Tested
  on Omarchy 4.5.0.
- Nothing else. Herdr is optional and ships with Omarchy. Node is needed only
  to run the tests.

## Install

1. Add the plugin and enable it:

   ```sh
   omarchy plugin add https://github.com/mikailbayram/omarchy-project-spaces --enable
   ```

   Its bar widget takes the place of Omarchy's workspaces widget.

2. Load its Hyprland half. Add these lines to `~/.config/hypr/hyprland.lua`,
   below `require("default.hypr.toggles")`:

   ```lua
   -- Project Spaces (https://github.com/mikailbayram/omarchy-project-spaces)
   local spaces_ok, spaces_error = pcall(dofile, os.getenv("HOME") .. "/.config/omarchy/plugins/mikailbayram.project-spaces/hypr/spaces.lua")
   if not spaces_ok then
     hl.exec_cmd(o.notify("Project Spaces failed to load: " .. tostring(spaces_error)))
   end
   ```

   Nothing edits your config for you. If loading ever fails, you get a
   notification and Omarchy's own keys stay as they were.

3. List your projects:

   ```sh
   mkdir -p ~/.config/omarchy-spaces
   cp ~/.config/omarchy/plugins/mikailbayram.project-spaces/examples/spaces.lua ~/.config/omarchy-spaces/
   ```

   Edit `~/.config/omarchy-spaces/spaces.lua`, then run `hyprctl reload`.

4. Optional: open something the first time a project opens. Copy the example
   boot hook, which opens a terminal in the project folder:

   ```sh
   mkdir -p ~/.config/omarchy-spaces/boot
   cp ~/.config/omarchy/plugins/mikailbayram.project-spaces/examples/boot/default ~/.config/omarchy-spaces/boot/
   chmod +x ~/.config/omarchy-spaces/boot/default
   ```

   A project's first visit in a session runs `boot/<project name>` if it
   exists, or else `boot/default`, with the project's name and folder as
   arguments.

## Projects

`~/.config/omarchy-spaces/spaces.lua` returns the projects, in the order the
switcher shows them:

```lua
return {
  { name = "Acme Corp", dir = "~/Work/acme" },
  { name = "Orbit", dir = "~/Work/orbit", color = "magenta", image = "public/favicon.png" },
  { name = "Side Project", dir = "~/Work/side-project", icon = "󱓞" },
  { name = "Personal", dir = "~" },
}
```

| Field | |
|---|---|
| `name` | What the project is called. No `:` or `/`. |
| `dir` | The folder its terminals and Herdr session start in. Agents working in it count as the project's. |
| `color` | Optional. A theme colour (`blue`, `magenta`, `green`, `orange`, `cyan`, `red`, `yellow`, `brown`, `bright_blue`, …) or `#rrggbb`. Without one, projects take the theme's colours in turn, and follow theme changes. |
| `icon` | Optional. A glyph shown on the card instead of the project's initial: a Nerd Font icon or an emoji. |
| `image` | Optional. A logo for the project: PNG, SVG, WebP, JPEG or ICO. The card shows it in place of the coloured cover, and the bar shows it as a favicon beside the project's name. Crop away empty space around the logo: the card shows the image as it is. Give an absolute path, `~/…`, or a path inside the project's folder, such as `public/favicon.png`. If it can't be read, the card falls back to the icon or the initial. Qt draws SVGs with its SVG Tiny renderer, which skips some features, such as an `<svg>` inside another; if a logo looks wrong, use a PNG. |
| `apps` | Optional. Apps the project runs its own copy of, such as `{ "t3code" }`. Without it, the project gets the `apps` at the top of the file, if any; `{}` gives it none. See [A project's own copy of an app](#a-projects-own-copy-of-an-app). |

Changes take effect on the next `hyprctl reload`.

## Keys

| Key | |
|---|---|
| Super + P | Open the switcher. Replaces Omarchy's *Pseudo window*. |
| Super + Alt + P | Back to the previous project. |
| Super + 1…0 | Go to workspace 1…10 of the current project. At Home, Omarchy's workspaces as usual. |
| Super + Shift + 1…0 | Move the window to that workspace, and follow it. |
| Super + Shift + Alt + 1…0 | Move the window there, and stay. |
| Super + Tab, Super + Shift + Tab, Super + scroll | Step through the current project's open workspaces. |
| Super + Return | Terminal. In a project, it starts in the project folder. |
| Super + Ctrl + Return | Herdr. In a project, it attaches that project's own session. |

In the switcher:

| Key | |
|---|---|
| ← → or Tab | Move between cards. |
| 1–9 | Switch to that project. |
| 0 | Switch to Home. |
| Typing | Jump to the best match. |
| Enter | Switch to the card under the cursor. The cursor starts on where you came from. |
| Esc | Close. |

## Apps stay out of your way

Hyprland normally jumps to any window that asks for focus, wherever it is. With
Project Spaces, apps never pull you out of the project you're in:

- Launch an app that's already open in another project or at Home, from the
  app launcher, the dock or a launch-or-focus key, and its window comes into
  your project on a workspace of its own: the one you're on if that's empty,
  or else the first empty one. You go with it, and what you were looking at
  stays as it was.
- When an app raises itself, say a link opening in a browser window elsewhere,
  it stays where it is. Its project's card, or Home's, gets a red dot in the
  switcher, and the bar shows one too, until you go there.
- A window opens where it was started, even after you've moved on. Start a
  long command or an agent in one project, go and work in another, and what it
  opens appears beside the terminal it came from, as if you'd stayed, without
  taking focus.
- A browser that an agent drives never opens where you're looking. Agents'
  browser tools start it with remote-control flags, which is how Project Spaces
  tells it from yours. It gets a workspace of its own in the project whose
  folder the agent works in, or at Home when that folder is no project's, even
  if a window in a project started the agent. A git worktree of a project's
  repository counts as the project's folder. The browser never takes focus or
  asks for attention, and keeps drawing out of sight, so the agent's
  screenshots still work.

Inside a project, and for scratchpads, nothing changes. An app with one window
still has one window: it lives in the project you last brought it to, unless a
project has its own copy (see below). An app that already has a window opens
its next one in front of you, as a browser's new window does. An agent in a
Herdr or tmux pane has no window to trace back to, so what it opens goes to the
project whose folder it runs in.

If a window turns up somewhere you didn't expect,
`~/.local/state/omarchy-spaces/placements.log` lists each window Project Spaces
moved, where to, and why.

## A project's own copy of an app

Some apps only ever run once, with a single window, T3 Code among them. A
project can run its own copy of such an app, with its own data, beside the one
you already have, which everywhere else shares. List the app under the
project's `apps`:

```lua
{ name = "Orbit", dir = "~/Work/orbit", apps = { "t3code" } },
```

To give every project its own copy, new ones too, list the app at the top of
`spaces.lua` instead. A project that lists its own `apps` gets those in its
place, so `apps = {}` keeps a project on the app you already had:

```lua
return {
  apps = { "t3code" },
  { name = "Orbit", dir = "~/Work/orbit" },
  { name = "Acme Corp", dir = "~/Work/acme" },
  { name = "Personal", dir = "~", apps = {} },
}
```

- Launching the app in that project, from the app launcher, the dock or a
  launch-or-focus key, opens the project's copy, starting it if it isn't
  running. Anywhere else you get the app you already had, as before.
- The copy's windows open in its project, even if you moved on while it was
  starting, and never leave it. Asking for the app somewhere else gets you the
  copy that belongs there.
- Each copy keeps its data in `~/.local/share/omarchy-spaces/apps/<app>/<project>`.
  The app finds that data in its usual folders, so it starts as a second copy
  instead of handing over to the one already running.

To make this work, Project Spaces points the app's launcher entry at
`bin/project-spaces-app`, keeping the original command in the entry. It puts
the entry back when no project lists the app. If you remove Project Spaces
first, the entry still starts the app as before.

Project Spaces knows how to copy T3 Code (`t3code`). A new copy starts with
your settings and keybindings, but none of your threads, and isn't signed in to
your T3 account until you sign in there. `t3code://` links open in the T3 Code
you already had, and that one updates the app for all of them.

For another app, give its recipe in place of its name:

```lua
local obsidian = { id = "obsidian", class = "obsidian", data = { "~/.config/obsidian" } }

return {
  { name = "Orbit", dir = "~/Work/orbit", apps = { "t3code", obsidian } },
}
```

| Field | |
|---|---|
| `id` | The app's launcher entry, without `.desktop`. |
| `class` | Its window class, as `hyprctl clients` shows it. |
| `data` | The folders it keeps its data in under `~/.config`, `~/.cache`, `~/.local/share` or `~/.local/state`. A copy gets its own through `XDG_CONFIG_HOME` and the like, with links back to everything else there, so the programs it runs still find their own settings. |
| `homes` | Folders it keeps elsewhere in your home, each with the variable the app moves it by, such as `{ T3CODE_HOME = "~/.t3" }`. |
| `env` | More variables for the copy. |
| `seed` | Files and folders a new copy starts with, copied from yours. |
| `entries` | Its launcher entries, if not just `id`. |

An app that keeps itself to one copy through the session's message bus
(D-Bus), as most GNOME and KDE apps and 1Password do, can't run a second copy
this way.

## How it works

Each project gets its own Hyprland named workspaces, `<project>:<N>`, where `N`
is the number Omarchy gives that slot on that monitor. Omarchy's per-monitor
workspaces leave named workspaces alone, so projects and Home never mix.
Switching moves every monitor at once and returns each to the workspace it was
on. Projects slide up and down, in the switcher's order, while a project's
workspaces slide sideways, so the two never look alike.

Docking and undocking keep you in the project you were in. When a monitor is
unplugged, its project workspaces move to a remaining monitor and are numbered
after that monitor's own. Omarchy does the same for Home. When the monitor comes
back, they return to it under their old numbers.

The Hyprland half keeps its state in `~/.local/state/omarchy-spaces/`. The shell
half reads it there, along with the theme's colours, and switches by running
`hyprctl dispatch` with a fixed `o.spaces.*` call. It uses no network.

You can drive it from scripts too:

```sh
hyprctl dispatch 'o.spaces.switch("Acme Corp")'
hyprctl dispatch 'o.spaces.home()'
hyprctl dispatch 'o.spaces.back()'
hyprctl dispatch 'o.spaces.send_window("Orbit")'   # send the active window there
```

## Limitations

- Omarchy's workspace layout toggle (Super + L) doesn't work on a project's
  workspaces.
- Workspace 10 shows as 0 in the bar, as it does on the keyboard.

## Remove

1. Switch Home (Super + P, then 0) and close or move the windows you have in
   projects. Afterwards, windows on a project's workspaces stay there until you
   close them.
2. Remove the plugin. This puts Omarchy's workspaces widget back in the bar:

   ```sh
   omarchy plugin remove mikailbayram.project-spaces
   ```

3. Delete the Project Spaces lines from `~/.config/hypr/hyprland.lua` and run
   `hyprctl reload`. Omarchy's own keys come back.
4. Optional: delete your projects, state and apps' copies with
   `rm -rf ~/.config/omarchy-spaces ~/.local/state/omarchy-spaces ~/.local/share/omarchy-spaces`.
   To put the launcher entries of apps with copies back exactly as they were,
   take every `apps` out of `spaces.lua` and run `hyprctl reload` before step 2.

## Development

```sh
node --test tests/
```

To look at the switcher without it taking the keyboard, open a preview with
made-up projects, then run the same command again to close it:

```sh
omarchy-shell shell toggle mikailbayram.project-spaces '{"preview":true,"demo":true}'
```

Add `"wallpaper":false` for a plain backdrop. The preview at the top of this
page was made that way.

## License

MIT. See [LICENSE](LICENSE). `Workspaces.qml` is adapted from Omarchy's
workspaces widget, also MIT.
