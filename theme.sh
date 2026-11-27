#!/usr/bin/env bash
# aco-theme: render the shared ACO theme into every component and reload them.
#
# Tokens come from defaults.conf, the user's choices (~/.config/aco/theme.conf),
# the palette of the chosen theme and mode, and the user's overrides
# (~/.config/aco/theme.local.conf), in that order.
# Every component ships templates in ~/.config/<component>/aco-theme/*.tpl;
# they are rendered to ~/.config/aco/theme/<component>/ and included from there.
# An optional ~/.config/<component>/aco-theme/reload.sh applies them live.
set -euo pipefail
shopt -u patsub_replacement 2>/dev/null || true

readonly ACCENTS="red orange yellow green cyan blue purple pink graphite"
self_dir=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
config_home=${XDG_CONFIG_HOME:-$HOME/.config}
state_dir=$config_home/aco
choices_file=$state_dir/theme.conf
local_file=$state_dir/theme.local.conf
out_dir=$state_dir/theme
# Tone (light/dark) of the wallpaper behind the bar, written by wallpaper.sh.
tone_file=${XDG_STATE_HOME:-$HOME/.local/state}/aco/wallpaper-tone
quiet=0
declare -A tok=()

die() { printf 'aco-theme: %s\n' "$*" >&2; exit 1; }
say() { ((quiet)) || printf '%s\n' "$*"; }

# load_conf FILE [MODE]: read "key = value" lines into tok. Keys prefixed with
# "<mode>." only apply when MODE matches (prefix stripped); others are skipped.
load_conf() {
    local file=$1 mode=${2:-} key value
    [[ -f $file ]] || return 0
    while IFS='=' read -r key value || [[ -n $key ]]; do
        key=${key//[[:space:]]/}
        [[ -z $key || $key == \#* ]] && continue
        [[ $key =~ ^([a-z]+\.)?[a-z0-9_]+$ ]] || die "$file: invalid key '$key'"
        value=${value#"${value%%[![:space:]]*}"}
        value=${value%"${value##*[![:space:]]}"}
        if [[ $key == *.* ]]; then
            [[ -n $mode && ${key%%.*} == "$mode" ]] || continue
            key=${key#*.}
        fi
        tok[$key]=$value
    done <"$file"
}

is_color() { [[ $1 =~ ^#[0-9a-fA-F]{6}$ ]]; }

# Perceived brightness of a colour, 0-255.
brightness() {
    local hex=${1#\#}
    echo $(((299 * 16#${hex:0:2} + 587 * 16#${hex:2:2} + 114 * 16#${hex:4:2}) / 1000))
}

derive() {
    local accent=${tok[accent]}
    if ! is_color "$accent"; then
        [[ " $ACCENTS " == *" $accent "* ]] || die "unknown accent '$accent' (one of: $ACCENTS, or #rrggbb)"
        accent=${tok[$accent]}
    fi
    tok[accent_name]=${tok[accent]}
    tok[accent]=$accent

    case ${tok[transparency]} in
        on)
            tok[alpha]=${tok[opacity]} tok[chrome_alpha]=0.94
            tok[term_alpha]=${tok[term_opacity]} tok[bar_alpha]=${tok[bar_opacity]} tok[blur]=true ;;
        off)
            tok[alpha]=1 tok[chrome_alpha]=1
            tok[term_alpha]=1 tok[bar_alpha]=1 tok[blur]=false ;;
        *) die "transparency must be on or off, got '${tok[transparency]}'" ;;
    esac

    # Clocks: strftime (bar, lock screen, scripts) and Qt (login screen) formats.
    case ${tok[clock]} in
        24) tok[clock_format]=%H:%M tok[clock_qt]=HH:mm ;;
        12) tok[clock_format]='%I:%M %p' tok[clock_qt]='h:mm AP' ;;
        *) die "clock must be 24 or 12, got '${tok[clock]}'" ;;
    esac

    # Text on accent-coloured fills is the darkest or lightest palette colour.
    # Terminal greys: "black" must stay readable on light backgrounds as well.
    local dark light
    if [[ ${tok[mode]} == dark ]]; then
        dark=${tok[bg]} light=${tok[text]} tok[color_scheme]=prefer-dark tok[gtk_theme]=Adwaita-dark tok[vscode_base]=vs-dark
        tok[ansi_black]=${tok[surface_alt]} tok[ansi_bright_black]=${tok[muted]}
        tok[ansi_white]=${tok[subtext]} tok[ansi_bright_white]=${tok[text]}
    else
        dark=${tok[text]} light=${tok[surface]} tok[color_scheme]=prefer-light tok[gtk_theme]=Adwaita tok[vscode_base]=vs
        tok[ansi_black]=${tok[text]} tok[ansi_bright_black]=${tok[subtext]}
        tok[ansi_white]=${tok[muted]} tok[ansi_bright_white]=${tok[border]}
    fi
    if (($(brightness "$accent") > 170)); then tok[on_accent]=$dark; else tok[on_accent]=$light; fi
    derive_bar
}

# Bar text and tint. "auto" uses the tone of the wallpaper's top edge that
# wallpaper.sh records (`aco-theme bar tone`), and the light/dark mode until
# one is known. With transparency off the bar is solid in the normal colours.
derive_bar() {
    local style=${tok[bar_text]} tone
    case $style in auto | light | dark) ;; *) die "bar_text must be auto, light or dark, got '$style'" ;; esac
    if [[ ${tok[transparency]} == off ]]; then
        tok[bar_fg]=${tok[text]} tok[bar_tint]=${tok[bg_alt]}
        return
    fi
    if [[ $style == auto ]]; then
        tone=$(cat "$tone_file" 2>/dev/null || true)
        [[ $tone == light || $tone == dark ]] || tone=${tok[mode]}
        # Dark wallpaper -> light text and the other way round.
        if [[ $tone == dark ]]; then style=light; else style=dark; fi
    fi
    tok[bar_style]=$style
    tok[bar_fg]=${tok[bar_${style}_fg]} tok[bar_tint]=${tok[bar_${style}_tint]}
}

resolve() {
    load_conf "$self_dir/defaults.conf"
    load_conf "$choices_file"
    load_conf "$local_file"
    local mode=${tok[mode]}
    local palette=$self_dir/palettes/${tok[theme]}-$mode.conf
    [[ $mode == dark || $mode == light ]] || die "mode must be dark or light, got '$mode'"
    [[ -f $palette ]] || die "unknown theme '${tok[theme]}' (see: aco-theme list)"
    load_conf "$palette"
    load_conf "$local_file" "$mode"
    derive
}

alpha_byte() { awk -v a="$1" 'BEGIN { printf "%d", a * 255 + 0.5 }'; }

# format VALUE FILTER: print a token in the form a template asks for.
#   (none) as is   :hex rrggbb   :rgb r, g, b   :rgba rgba(r, g, b, alpha)
#   :xa rrggbbAA with alpha      :aNN rgba(r, g, b, 0.NN)   :xNN rrggbbAA at NN %
format() {
    local value=$1 filter=$2 hex r g b
    if [[ -z $filter ]]; then
        printf '%s' "$value"
        return
    fi
    is_color "$value" || die "filter ':$filter' needs a colour, got '$value'"
    hex=${value#\#}
    hex=${hex,,}
    r=$((16#${hex:0:2})) g=$((16#${hex:2:2})) b=$((16#${hex:4:2}))
    case $filter in
        hex) printf '%s' "$hex" ;;
        rgb) printf '%d, %d, %d' "$r" "$g" "$b" ;;
        rgba) printf 'rgba(%d, %d, %d, %s)' "$r" "$g" "$b" "${tok[alpha]}" ;;
        xa) printf '%s%02x' "$hex" "$(alpha_byte "${tok[alpha]}")" ;;
        a[0-9][0-9]) printf 'rgba(%d, %d, %d, 0.%s)' "$r" "$g" "$b" "${filter:1}" ;;
        x[0-9][0-9]) printf '%s%02x' "$hex" "$(alpha_byte "0.${filter:1}")" ;;
        *) die "unknown filter ':$filter'" ;;
    esac
}

render_template() {
    local tpl=$1 out=$2 text placeholder name filter value
    text=$(<"$tpl")
    while IFS= read -r placeholder; do
        name=${placeholder:2:-2} filter=
        if [[ $name == *:* ]]; then
            filter=${name#*:} name=${name%%:*}
        fi
        [[ -n ${tok[$name]+set} ]] || die "$tpl: unknown token '$name'"
        value=$(format "${tok[$name]}" "$filter") || die "$tpl: cannot render $placeholder"
        text=${text//"$placeholder"/"$value"}
    done < <(grep -oE '\{\{[a-z0-9_]+(:[a-z0-9]+)?\}\}' "$tpl" | sort -u)
    mkdir -p "${out%/*}"
    printf '%s\n' "$text" >"$out"
}

# Render into a fresh directory and swap it in, so removed templates leave no stale files.
render_all() {
    local next=$out_dir.next dir tpl rel component count=0
    rm -rf "$next"
    for dir in "$config_home"/*/aco-theme; do
        [[ -d $dir ]] || continue
        component=$(basename "$(dirname "$dir")")
        # Templates may sit in subfolders; the output keeps the same relative path.
        while IFS= read -r -d '' tpl; do
            rel=${tpl#"$dir"/}
            render_template "$tpl" "$next/$component/${rel%.tpl}"
            count=$((count + 1))
        done < <(find "$dir" -name '*.tpl' -type f -print0)
    done
    mkdir -p "$next"
    rm -rf "$out_dir"
    mv "$next" "$out_dir"
    say "aco-theme: ${tok[theme]} ${tok[mode]}, accent ${tok[accent_name]}, transparency ${tok[transparency]} ($count files)"
}

# Desktop-wide preferences read by GTK and, through the portal, Firefox and Electron apps.
desktop_prefs() {
    if command -v gsettings >/dev/null; then
        gsettings set org.gnome.desktop.interface color-scheme "${tok[color_scheme]}" 2>/dev/null || true
        gsettings set org.gnome.desktop.interface gtk-theme "${tok[gtk_theme]}" 2>/dev/null || true
        gsettings set org.gnome.desktop.interface font-name "${tok[ui_font]} ${tok[ui_size]}" 2>/dev/null || true
        gsettings set org.gnome.desktop.interface monospace-font-name "${tok[mono_font]} ${tok[mono_size]}" 2>/dev/null || true
    fi
}

# At login: desktop preferences, then every component's aco-theme/session.sh
# (for example syncing app themes that live outside ~/.config, like Obsidian vaults).
session_hooks() {
    local hook
    desktop_prefs
    for hook in "$config_home"/*/aco-theme/session.sh; do
        [[ -f $hook ]] || continue
        bash "$hook" >/dev/null 2>&1 || say "aco-theme: session hook failed: $hook"
    done
}

# reload_all [COMPONENT...]: run the reload hooks of all (or only the named) components.
reload_all() {
    local hook component
    (($#)) || desktop_prefs
    for hook in "$config_home"/*/aco-theme/reload.sh; do
        [[ -f $hook ]] || continue
        component=${hook%/aco-theme/reload.sh} component=${component##*/}
        (($#)) && [[ " $* " != *" $component "* ]] && continue
        bash "$hook" >/dev/null 2>&1 || say "aco-theme: reload failed: $hook"
    done
}

set_choice() {
    local key=$1 value=$2 tmp
    mkdir -p "$state_dir"
    tmp=$(mktemp "$choices_file.XXXXXX")
    {
        if [[ -f $choices_file ]]; then
            grep -vE "^[[:space:]]*${key}[[:space:]]*=" "$choices_file" || true
        else
            echo "# Written by aco-theme. Personal token overrides belong in theme.local.conf."
        fi
        printf '%s = %s\n' "$key" "$value"
    } >"$tmp"
    mv -f "$tmp" "$choices_file"
}

# choose KEY VALUE CURRENT ON OFF: set KEY, where "toggle" (or nothing) flips ON/OFF.
choose() {
    local key=$1 value=$2 current=$3 on=$4 off=$5
    if [[ -z $value || $value == toggle ]]; then
        if [[ $current == "$on" ]]; then value=$off; else value=$on; fi
    fi
    [[ $value == "$on" || $value == "$off" ]] || die "$key must be $on, $off or toggle"
    set_choice "$key" "$value"
}

apply() {
    tok=()
    resolve
    render_all
    reload_all "$@"
}

# bar text auto|light|dark | bar opacity 0..1 | bar tone light|dark (from wallpaper.sh)
bar_command() {
    local what=${1:-} value=${2:-}
    case $what in
        text)
            [[ $value == auto || $value == light || $value == dark ]] || die "usage: aco-theme bar text auto|light|dark"
            set_choice bar_text "$value" && apply waybar ;;
        opacity)
            [[ $value =~ ^(0(\.[0-9]+)?|1(\.0+)?)$ ]] || die "usage: aco-theme bar opacity <0..1>"
            set_choice bar_opacity "$value" && apply waybar ;;
        tone)
            [[ $value == light || $value == dark ]] || die "usage: aco-theme bar tone light|dark"
            [[ $(cat "$tone_file" 2>/dev/null) == "$value" ]] && return 0
            mkdir -p "${tone_file%/*}"
            printf '%s\n' "$value" >"$tone_file"
            resolve
            # Only an automatic bar changes with the wallpaper.
            [[ ${tok[bar_text]} == auto ]] && apply waybar
            return 0 ;;
        *) die "usage: aco-theme bar text|opacity|tone <value>" ;;
    esac
}

themes() {
    local f
    for f in "$self_dir"/palettes/*-dark.conf; do
        f=${f##*/}
        printf '%s\n' "${f%-dark.conf}"
    done
}

edit_overrides() {
    mkdir -p "$state_dir"
    if [[ ! -f $local_file ]]; then
        cat >"$local_file" <<'EOF'
# Personal ACO theme overrides, loaded last. One "key = value" per line.
# Keys: see /usr/share/arch-dotfiles/aco-theme/defaults.conf and palettes/.
# Prefix a key with "dark." or "light." to change it in one mode only.
# Apply with: aco-theme apply
#
# radius = 6
# opacity = 0.9
# dark.bg = #101012
EOF
    fi
    if [[ -t 0 ]]; then
        "${EDITOR:-nvim}" "$local_file"
    else
        "${TERMINAL:-kitty}" -e "${EDITOR:-nvim}" "$local_file"
    fi
    apply
}

# Link the rendered Obsidian snippet into a vault. The link always points at
# the current colours; enabling the snippet stays a click in Obsidian.
link_obsidian() {
    local vault=${1:-} snippets
    [[ -d $vault/.obsidian ]] || die "not an Obsidian vault (no .obsidian folder): ${vault:-<missing>}"
    snippets=$vault/.obsidian/snippets
    mkdir -p "$snippets"
    ln -sfn "$out_dir/aco-theme/obsidian.css" "$snippets/aco.css"
    say "aco-theme: linked $snippets/aco.css"
    say "Enable it in Obsidian: Settings > Appearance > CSS snippets > aco; base colour scheme: Adapt to system."
}

usage() {
    cat <<'EOF'
usage: aco-theme [-q] <command>
  apply                         render all components and reload running apps
  render                        render only (Hyprland does this when the output is missing)
  session                       desktop colour scheme, fonts and component session hooks (run at login)
  mode [dark|light|toggle]      switch light/dark (default: toggle)
  accent <name|#rrggbb>         red orange yellow green cyan blue purple pink graphite
  transparency [on|off|toggle]  translucent bar, launcher and terminals with blur
  clock 24|12                   time format of every clock (bar, lock screen, login, apps)
  bar text auto|light|dark      bar text: matching the wallpaper, or always light/dark
  bar opacity <0..1>            tint behind the bar (0 = none, 1 = solid)
  use <theme>                   switch theme family (see: list)
  get <token>                   print a resolved token, e.g. aco-theme get accent
  obsidian <vault>              use the ACO colours in an Obsidian vault (CSS snippet)
  status | list | edit          show state, list themes, edit overrides
EOF
}

if [[ ${1:-} == -q || ${1:-} == --quiet ]]; then
    quiet=1
    shift
fi
command=${1:-status}
shift || true
case $command in
    apply) apply "$@" ;;
    bar) bar_command "$@" ;;
    render) resolve && render_all ;;
    session) resolve && session_hooks ;;
    mode) resolve && choose mode "${1:-}" "${tok[mode]}" dark light && apply ;;
    transparency) resolve && choose transparency "${1:-}" "${tok[transparency]}" on off && apply ;;
    clock)
        [[ ${1:-} == 24 || ${1:-} == 12 ]] || die "usage: aco-theme clock 24|12"
        set_choice clock "$1" && apply ;;
    accent)
        is_color "${1:-}" || [[ -n ${1:-} && " $ACCENTS " == *" $1 "* ]] ||
            die "usage: aco-theme accent <$(tr ' ' '|' <<<"$ACCENTS")|#rrggbb>"
        set_choice accent "$1" && apply ;;
    use)
        [[ -f $self_dir/palettes/${1:-}-dark.conf ]] || die "unknown theme '${1:-}' (see: aco-theme list)"
        set_choice theme "$1" && apply ;;
    get)
        resolve
        [[ -n ${tok[${1:-}]+set} ]] || die "unknown token '${1:-}'"
        printf '%s\n' "${tok[$1]}" ;;
    status)
        resolve
        printf 'theme %s, mode %s, accent %s (%s), transparency %s\n' \
            "${tok[theme]}" "${tok[mode]}" "${tok[accent_name]}" "${tok[accent]}" "${tok[transparency]}" ;;
    list)
        printf 'themes:  %s\naccents: %s\n' "$(themes | paste -sd ' ' -)" "$ACCENTS" ;;
    edit) edit_overrides ;;
    obsidian) link_obsidian "${1:-}" ;;
    -h | --help | help) usage ;;
    *) usage >&2; exit 2 ;;
esac
