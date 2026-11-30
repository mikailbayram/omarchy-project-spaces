-- Your projects: Super + P shows these, in this order, with number keys 1-9 to
-- jump to them (0 is Home). Copy this file to ~/.config/omarchy-spaces/spaces.lua.
--   name:  what the space is called (no ":" or "/")
--   dir:   the folder its terminals and Herdr session start in
--   color: optional; a theme colour ("blue", "magenta", "green", "orange",
--          "cyan", "red", "yellow", "brown", "bright_blue", ...) or "#rrggbb".
--          Without one, each project takes the theme's next colour in turn.
--   icon:  optional; a glyph shown on the card instead of the initial, such as
--          a Nerd Font icon ("󱓞") or an emoji
-- Saving this file takes effect on the next Hyprland reload (hyprctl reload).
return {
  { name = "Acme Corp", dir = "~/Work/acme" },
  { name = "Orbit", dir = "~/Work/orbit", color = "magenta" },
  { name = "Side Project", dir = "~/Work/side-project", icon = "󱓞" },
  { name = "Personal", dir = "~" },
}
