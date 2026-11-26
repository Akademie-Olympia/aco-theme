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
        on) tok[alpha]=${tok[opacity]} tok[term_alpha]=${tok[term_opacity]} tok[blur]=true ;;
        off) tok[alpha]=1 tok[term_alpha]=1 tok[blur]=false ;;
        *) die "transparency must be on or off, got '${tok[transparency]}'" ;;
    esac

    # Text on accent-coloured fills is the darkest or lightest palette colour.
    # Terminal greys: "black" must stay readable on light backgrounds as well.
    local dark light
    if [[ ${tok[mode]} == dark ]]; then
        dark=${tok[bg]} light=${tok[text]} tok[color_scheme]=prefer-dark tok[gtk_theme]=Adwaita-dark
        tok[ansi_black]=${tok[surface_alt]} tok[ansi_bright_black]=${tok[muted]}
        tok[ansi_white]=${tok[subtext]} tok[ansi_bright_white]=${tok[text]}
    else
        dark=${tok[text]} light=${tok[surface]} tok[color_scheme]=prefer-light tok[gtk_theme]=Adwaita
        tok[ansi_black]=${tok[text]} tok[ansi_bright_black]=${tok[subtext]}
        tok[ansi_white]=${tok[muted]} tok[ansi_bright_white]=${tok[border]}
    fi
    if (($(brightness "$accent") > 170)); then tok[on_accent]=$dark; else tok[on_accent]=$light; fi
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
    local next=$out_dir.next dir tpl component count=0
    rm -rf "$next"
    for dir in "$config_home"/*/aco-theme; do
        [[ -d $dir ]] || continue
        component=$(basename "$(dirname "$dir")")
        while IFS= read -r -d '' tpl; do
            render_template "$tpl" "$next/$component/$(basename "${tpl%.tpl}")"
            count=$((count + 1))
        done < <(find "$dir" -maxdepth 1 -name '*.tpl' -type f -print0)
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

reload_all() {
    local hook
    desktop_prefs
    for hook in "$config_home"/*/aco-theme/reload.sh; do
        [[ -f $hook ]] || continue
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
    reload_all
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

menu() {
    pkill -x fuzzel && exit 0
    resolve
    local pick
    pick=$(printf '%s\n' \
        "󰔎  Hell / Dunkel umschalten" \
        "󰂵  Transparenz an / aus" \
        "󰏘  Akzentfarbe (${tok[accent_name]})" \
        "󰉼  Theme (${tok[theme]})" \
        "󰷈  Eigene Anpassungen bearbeiten" |
        fuzzel --dmenu --hide-prompt --lines=5 --width=34) || exit 0
    case $pick in
        *Hell*) choose mode toggle "${tok[mode]}" dark light ;;
        *Transparenz*) choose transparency toggle "${tok[transparency]}" on off ;;
        *Akzent*)
            pick=$(tr ' ' '\n' <<<"$ACCENTS" | fuzzel --dmenu --prompt="Akzent  " --lines=9 --width=24) || exit 0
            set_choice accent "$pick" ;;
        *Theme*)
            pick=$(themes | fuzzel --dmenu --prompt="Theme  " --width=24) || exit 0
            set_choice theme "$pick" ;;
        *Anpassungen*) edit_overrides; return ;;
        *) exit 0 ;;
    esac
    apply
}

usage() {
    cat <<'EOF'
usage: aco-theme [-q] <command>
  apply                         render all components and reload running apps
  render                        render only (Hyprland does this when the output is missing)
  session                       set the desktop colour scheme and fonts (run at login)
  mode [dark|light|toggle]      switch light/dark (default: toggle)
  accent <name|#rrggbb>         red orange yellow green cyan blue purple pink graphite
  transparency [on|off|toggle]  translucent bar, launcher and terminals with blur
  use <theme>                   switch theme family (see: list)
  get <token>                   print a resolved token, e.g. aco-theme get accent
  status | list | menu | edit   show state, list themes, picker, edit overrides
EOF
}

if [[ ${1:-} == -q || ${1:-} == --quiet ]]; then
    quiet=1
    shift
fi
command=${1:-status}
shift || true
case $command in
    apply) apply ;;
    render) resolve && render_all ;;
    session) resolve && desktop_prefs ;;
    mode) resolve && choose mode "${1:-}" "${tok[mode]}" dark light && apply ;;
    transparency) resolve && choose transparency "${1:-}" "${tok[transparency]}" on off && apply ;;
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
    menu) menu ;;
    edit) edit_overrides ;;
    -h | --help | help) usage ;;
    *) usage >&2; exit 2 ;;
esac
