# ACO theme

One theme for the whole ACO desktop: palettes, light/dark, accent colour, transparency, fonts and geometry.
Components never hard-code colours; they ship small templates that this tool renders.

```bash
aco-theme mode toggle            # dark <-> light (also Super + Shift + T)
aco-theme accent purple          # red orange yellow green cyan blue purple pink graphite, or #rrggbb
aco-theme transparency off       # opaque bar/launcher/terminals, no blur
aco-theme bar text auto           # bar text light or dark to suit the wallpaper (or: light, dark)
aco-theme bar opacity 0.25       # tint behind the bar, 0 (none) to 1 (solid)
# picker: settings hub > Erscheinungsbild (Super + I); toggles in the control centre (Super + U)
aco-theme edit                   # personal overrides, applied on save
aco-theme get accent             # resolved token, for scripts
aco-theme obsidian ~/Notes       # ACO colours in an Obsidian vault (CSS snippet "aco")
```

Package: `aco-arch-dotfiles-aco-theme`, command `aco-theme`. Every change re-renders all components and reloads the
running ones (Hyprland, Waybar, kitty, Ghostty, tmux, Neovim; new foot, Vim and yazi instances), and sets the GTK/portal
colour scheme, so GTK 4, Firefox and Electron apps follow light/dark too.

Terminals map the 16 ANSI colours to the palette and colour 12 (bright blue) to the **accent**. Shell prompts and other
CLI tools that only use palette colours (the zsh prompt does) therefore follow light/dark and the accent live, without
templates of their own.

## How it works

Tokens are merged in this order; later wins:

1. `defaults.conf` – fonts, geometry, opacity and the default choices
2. `~/.config/aco/theme.conf` – your choices, written by the commands above
3. `palettes/<theme>-<mode>.conf` – colours of the chosen theme and mode
4. `~/.config/aco/theme.local.conf` – your overrides; `dark.<key>` / `light.<key>` apply to one mode only

Each component keeps templates in `~/.config/<component>/aco-theme/` (`*.tpl`, also in subfolders). They are rendered to
`~/.config/aco/theme/<component>/` with the same relative path and included by the component's own config. An optional
`aco-theme/reload.sh` next to the templates applies the result live, an optional `aco-theme/session.sh` runs at
every login (`aco-theme session`), for example to sync themes that live outside `~/.config`.

Placeholders: `{{token}}` as is, `{{token:hex}}` `rrggbb`, `{{token:rgb}}` `r, g, b`,
`{{token:rgba}}` / `{{token:xa}}` with the surface opacity (1 when transparency is off),
`{{token:aNN}}` / `{{token:xNN}}` with a fixed opacity of NN %. Unknown tokens fail loudly.

Derived tokens: `clock_format` / `clock_qt` (strftime and Qt time format from the choice `clock = 24|12`, set with `aco-theme clock 24|12`), `vscode_base` (`vs-dark` or `vs`), `accent` (resolved colour), `accent_name`, `on_accent` (readable text on accent fills), `alpha`,
`chrome_alpha` (0.94 for native window chrome when transparency is on, 1 when off),
`term_alpha`, `bar_alpha`, `bar_fg` and `bar_tint` (bar text and tint; with `bar_text = auto` chosen from the
wallpaper tone that wallpaper.sh records in `~/.local/state/aco/wallpaper-tone`), `blur`, `color_scheme`, `gtk_theme`, `ansi_black`, `ansi_bright_black`, `ansi_white`, `ansi_bright_white`.

## Apps without a config repository

Obsidian keeps its settings per vault, so aco-theme renders the snippet itself (`aco-theme/obsidian.css.tpl`) and
`aco-theme obsidian <vault>` links it to `<vault>/.obsidian/snippets/aco.css`. Enable the snippet once under
*Settings > Appearance > CSS snippets* and set the base colour scheme to *Adapt to system*. The snippet always holds
the current colours; if an open Obsidian keeps the old ones after `aco-theme mode|accent`, toggle the snippet off and
on (or restart Obsidian). Firefox, Electron and GTK 4 apps follow the light/dark preference
that `aco-theme session` sets.

## Profiles

| Profile | Character |
| --- | --- |
| `aco` | graphite / paper, the default |
| `graphit` | neutral greys without a tint |
| `kuehl` | cool blue-grey |
| `warm` | sandy, warm greys |

Each exists in dark and light; switch with `aco-theme use <profile>` or in *Einstellungen > Darstellung*.

## Add a theme

Copy `palettes/aco-dark.conf` and `palettes/aco-light.conf` to `<name>-dark.conf` / `<name>-light.conf`, keep every
key, then `aco-theme use <name>`.

Dependencies: bash, gawk, glib2 (`gsettings`), adwaita-fonts, ttf-jetbrains-mono-nerd. The theme is a CLI only;
the graphical picker lives in the settings hub of aco-hypr, so the theme layer depends on no UI tool.
Details: [PACKAGING.md](PACKAGING.md). [MIT licence](LICENSE).
