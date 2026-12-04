-- Your projects: Super + P shows these, in this order, with number keys 1-9 to
-- jump to them (0 is Home). Copy this file to ~/.config/omarchy-spaces/spaces.lua.
--   name:  what the space is called (no ":" or "/")
--   dir:   the folder its terminals and Herdr session start in; agents
--          working in it count as the project's
--   color: optional; a theme colour ("blue", "magenta", "green", "orange",
--          "cyan", "red", "yellow", "brown", "bright_blue", ...) or "#rrggbb".
--          Without one, each project takes the theme's next colour in turn.
--   icon:  optional; a glyph shown on the card instead of the initial, such as
--          a Nerd Font icon ("󱓞") or an emoji
--   image: optional; a logo (PNG, SVG, WebP, JPEG or ICO) for the card, and as
--          a favicon beside the name in the bar. An absolute path, "~/...", or
--          a path inside the project folder, such as "public/favicon.png".
--   apps:  optional; apps the project runs its own copy of, such as
--          { "t3code" }, beside the one everywhere else shares (see the README).
--          Without it, the project gets the apps at the top, if any; {} for none.
-- Saving this file takes effect on the next Hyprland reload (hyprctl reload).
return {
  -- apps = { "t3code" },  -- every project gets its own copy of these apps
  { name = "Acme Corp", dir = "~/Work/acme" },
  { name = "Orbit", dir = "~/Work/orbit", color = "magenta", image = "public/favicon.png" },
  { name = "Side Project", dir = "~/Work/side-project", icon = "󱓞" },
  { name = "Personal", dir = "~" },
}
