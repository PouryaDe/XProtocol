#!/usr/bin/env bash
# XProtocol: installer and management tool for the panel.
# Ubuntu 22.04 or newer.
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/PouryaDe/XProtocol/main/install.sh)
#
# On a new server it asks what it needs and installs the panel. On a server that
# already has XProtocol it opens a menu. After installing, the same menu is the
# "xprotocol-manage" command:
#
#   xprotocol-manage                 menu
#   xprotocol-manage status          what is running, versions, address
#   xprotocol-manage update          install the newest release
#   xprotocol-manage password        set a new password for a panel admin
#   xprotocol-manage ssl             HTTPS certificate for the panel
#   xprotocol-manage local-node enable|disable   make this server a node of its own panel (or panel only)
#   xprotocol-manage logs [-f]       show (or follow) the log
#   xprotocol-manage backup          save the database and settings to one file
#   xprotocol-manage restart|start|stop
#   xprotocol-manage uninstall
#
# Everything the questions ask can be given as options instead:
#
#   --local-node            this server is also a node of the panel (default; same as --with-openvpn)
#   --no-local-node         panel only, it manages other nodes (same as --panel-only)
#   --port 2053             panel port (or XPROTOCOL_PORT / OVIRA_PORT)
#   --sub-port N            separate port for subscription links (or XPROTOCOL_SUB_PORT);
#                           default: the panel port
#   --ssl domain|ip|none    HTTPS with a Let's Encrypt certificate, or plain HTTP
#   --domain panel.example.com   --email you@example.com
#   --user admin            name of the first admin
#   --beta                  use the newest beta instead of the stable release
#   --binary ./xprotocol-linux-amd64   use a local release (with SHA256SUMS if available)
#   --release-url URL       override base release URL for binary downloads
#   --yes                   do not ask; use the options and defaults
#   --fresh                 after a removal that kept its data: start empty instead
#   --keep                  after a removal that kept its data: reuse it without asking
#   --purge                 with uninstall: delete data too
#
# The installer creates no inbounds: create them in the panel under Inbounds.
# --udp-port, --tcp-port and --tcp are still accepted but ignored.
#
# Running the installer again updates an existing installation.
# After "uninstall" (which keeps the data) it offers to reinstall with that data.
# shellcheck disable=SC2034
set -euo pipefail
# The binary asks this script to run its own commands; it must not call back.
export XPROTOCOL_MANAGE=1

# ------------------------------------------------------------------ constants
REPO="PouryaDe/XProtocol"
OWNER="PouryaDe"
SITE="github.com/PouryaDe/XProtocol"
RAW_BASE="${XPROTOCOL_REPO_RAW:-https://raw.githubusercontent.com/$REPO/main}"
RELEASE_URL="${XPROTOCOL_RELEASE_URL:-https://github.com/$REPO/releases/latest/download}"
BETA_RELEASE_URL="${XPROTOCOL_BETA_RELEASE_URL:-https://github.com/$REPO/releases/download/beta}"
# Optional release signing key (Ed25519, SPKI DER in base64).
RELEASE_PUB="${XPROTOCOL_RELEASE_PUB:-}"

SLUG="xprotocol"
CONFDIR="/etc/$SLUG"
CONFIG="${XPROTOCOL_CONFIG:-$CONFDIR/config.json}"
DATA="/var/lib/$SLUG"
NCONFDIR="/etc/$SLUG-node"
NCONFIG="$NCONFDIR/node.json"
NDATA="/var/lib/$SLUG-node"
BIN="${XPROTOCOL_BIN:-/usr/local/bin/$SLUG}"
XRAY_BIN="${XPROTOCOL_XRAY_BIN:-/usr/local/bin/${SLUG}-xray}"
LIBDIR="${XPROTOCOL_LIB_DIR:-/usr/local/lib/$SLUG}"
MANAGE="$LIBDIR/manage.sh"
MANAGE_BIN="/usr/local/bin/xprotocol-manage"
LOGFILE="/var/log/$SLUG-install.log"
UNITDIR="${XPROTOCOL_SYSTEMD_DIR:-/etc/systemd/system}"
SYSCTL_FILE="/etc/sysctl.d/99-$SLUG.conf"
RESTORE_UNITS_FILE="$CONFDIR/restore-units"
BACKUP_DIR="/root"
DISPATCH_MARK="XProtocol dispatcher"
SELF_MARK="XProtocol: installer and management tool for the panel"

SCRIPT_SOURCE="${BASH_SOURCE[0]:-}"
SCRIPT_DIR=""
REPO_ROOT=""
if [[ -n "$SCRIPT_SOURCE" && "$SCRIPT_SOURCE" != /dev/fd/* && "$SCRIPT_SOURCE" != /proc/* && -f "$SCRIPT_SOURCE" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_SOURCE")" && pwd)"
  REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
fi

ARGS=()
BINARY=""
BETA=0
YES=0
PURGE=0
FRESH=0
KEEP=0
FORCE=0
FOLLOW=0
CUSTOM_RELEASE_URL=0
TAG=""
TMP=""
TMP_OWNER=""
SIGNED=0
SUM_OK=0

# ----------------------------------------------------------------- look & feel
# Colour and box drawing only on a terminal; NO_COLOR and non-UTF-8 locales
# get plain text and ASCII shapes. Every state is also written as a word.

UI_FD=""         # descriptor the user's keys come from; empty when nobody can answer
UI_ROWS=24
UI_COLS=80
UI_KEY=""
UI_PAUSED=1      # 0 once a screen printed something the user has not dismissed
MENU_PID=0       # PID of the menu loop while it runs
MENU_IDLE=0      # 1 while the menu itself, not a screen, owns the terminal
CANCEL_NOTE="Cancelled."
UTF=0
COLOR=0
VER_CACHE=""
ACC=""; BOLD=""; DIM=""; RST=""; GRN=""; TEAL=""; PURPLE=""; GRAY=""; YEL=""; RED=""; SEL_BG=""
LOGO_TINT=("" "" "" "" "")
G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"; G_V="|"; G_H="-"; G_LT="+"; G_SEC="*"
G_OK="+"; G_ERR="x"; G_ON="*"; G_OFF="o"; G_HALF="~"; G_ARR=">"; G_SEL=">"; G_MID="-"
G_COPY="(c)"; G_UP="^"; G_DN="v"; G_UD="Up/Down"; G_FLOW="->"
SPIN=('|' '/' '-' '\')

ui_style() {
  if (( COLOR )); then
    if [[ "${COLORTERM:-}" == *truecolor* || "${COLORTERM:-}" == *24bit* ]]; then ACC=$'\033[38;2;196;248;42m'; else ACC=$'\033[38;5;154m'; fi
    BOLD=$'\033[1m'; DIM=$'\033[2m'; RST=$'\033[0m'
    GRN=$'\033[38;5;84m'; TEAL=$'\033[38;5;44m'; PURPLE=$'\033[38;5;141m'; GRAY=$'\033[38;5;245m'
    YEL=$'\033[38;5;220m'; RED=$'\033[38;5;203m'; SEL_BG=$'\033[48;5;237m'
    LOGO_TINT=($'\033[38;5;154m' $'\033[38;5;118m' $'\033[38;5;84m' $'\033[38;5;79m' $'\033[38;5;44m')
    [[ "$ACC" == *'38;2;'* ]] && LOGO_TINT[0]=$ACC
  else
    ACC=""; BOLD=""; DIM=""; RST=""; GRN=""; TEAL=""; PURPLE=""; GRAY=""; YEL=""; RED=""; SEL_BG=""
    LOGO_TINT=("" "" "" "" "")
  fi
  if (( UTF )); then
    G_TL="╭"; G_TR="╮"; G_BL="╰"; G_BR="╯"; G_V="│"; G_H="─"; G_LT="├"; G_SEC="◆"
    G_OK="✓"; G_ERR="✗"; G_ON="●"; G_OFF="○"; G_HALF="◐"; G_ARR="›"; G_SEL="❯"; G_MID="·"
    G_COPY="©"; G_UP="▲"; G_DN="▼"; G_UD="↑/↓"; G_FLOW="→"
    SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  else
    G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"; G_V="|"; G_H="-"; G_LT="+"; G_SEC="*"
    G_OK="+"; G_ERR="x"; G_ON="*"; G_OFF="o"; G_HALF="~"; G_ARR=">"; G_SEL=">"; G_MID="-"
    G_COPY="(c)"; G_UP="^"; G_DN="v"; G_UD="Up/Down"; G_FLOW="->"
    SPIN=('|' '/' '-' '\')
  fi
}

ui_init() { # after the options are read: style, and where answers come from
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) UTF=1 ;; esac
  if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != dumb ]]; then COLOR=1; fi
  ui_style
  UI_FD=""
  if (( YES == 0 )); then
    if [[ -t 0 ]]; then
      UI_FD=0
    elif [[ -r /dev/tty && -w /dev/tty ]] && { : < /dev/tty; } 2>/dev/null; then
      # A script piped into bash has no keyboard on stdin; ask on the terminal.
      exec 3< /dev/tty
      UI_FD=3
    fi
  fi
  trap handle_interrupt INT
  trap cleanup EXIT
}

ui_has_input() { [[ -n "$UI_FD" ]]; }
ui_rich() { [[ -n "$UI_FD" && -t 1 ]]; }   # cursor-addressed menus and pickers

cleanup() {
  ui_restore_terminal
  if [[ -n "$TMP" && "$TMP_OWNER" == "$BASHPID" ]]; then rm -rf "$TMP"; fi
}

# Undo what menus and pickers change: hidden cursor, line wrap, key echo.
ui_restore_terminal() {
  if [[ -t 1 ]]; then printf '\033[?25h\033[?7h'; fi
  if [[ -n "$UI_FD" ]]; then stty echo icanon <&"$UI_FD" 2>/dev/null || true; fi
}

# Ctrl+C: on the idle menu, leave with the goodbye line; in a screen (its own
# subshell), end only that screen; anywhere else cancel the command.
handle_interrupt() {
  if (( MENU_PID && BASHPID == MENU_PID )); then
    (( MENU_IDLE )) || return 0
    menu_goodbye
  fi
  trap '' INT
  ui_restore_terminal
  [[ -n "$CANCEL_NOTE" ]] && printf '\n  %s%s %s%s\n' "$YEL" "$G_ERR" "$CANCEL_NOTE" "$RST" >&2
  exit 130
}

ok()   { printf '  %s%s%s %s\n' "$GRN" "$G_OK" "$RST" "$*"; UI_PAUSED=0; }
err()  { printf '  %s%s %s%s\n' "$RED" "$G_ERR" "$*" "$RST" >&2; UI_PAUSED=0; }
warn() { printf '  %s!%s %s\n' "$YEL" "$RST" "$*"; UI_PAUSED=0; }
info() { printf '  %s%s%s %s\n' "$TEAL" "$G_ARR" "$RST" "$*"; UI_PAUSED=0; }
die()  { err "$*"; exit 1; }

# ui_line <width> [char]: a horizontal line.
ui_line() {
  local w=$1 line
  (( w < 0 )) && w=0
  printf -v line '%*s' "$w" ''
  printf '%s' "${line// /${2:-$G_H}}"
}
rule() { printf '  %s%s%s\n' "$DIM$TEAL" "$(ui_line "${1:-46}")" "$RST"; }

ui_term_size() {
  local size=""
  [[ -n "$UI_FD" ]] && size=$(stty size <&"$UI_FD" 2>/dev/null || true)
  UI_ROWS=${size%% *}
  UI_COLS=${size##* }
  [[ "$UI_ROWS" =~ ^[0-9]+$ ]] && (( UI_ROWS > 0 )) || UI_ROWS=${LINES:-24}
  [[ "$UI_COLS" =~ ^[0-9]+$ ]] && (( UI_COLS > 0 )) || UI_COLS=${COLUMNS:-80}
}

# Width of boxes and rules: the terminal minus margins, between 40 and 72 columns.
ui_width() {
  local w=$(( UI_COLS - 4 ))
  (( w > 72 )) && w=72
  (( w < 40 )) && w=40
  printf '%d' "$w"
}

app_version() { # v2.7.5, or nothing when no binary is installed
  if [[ -z "$VER_CACHE" && -x $BIN ]]; then VER_CACHE=$("$BIN" version 2>/dev/null | awk '{print $2}' || true); fi
  [[ -n "$VER_CACHE" ]] && printf 'v%s' "${VER_CACHE#v}"
  return 0
}

copyright_line() { printf '  %s%s %s %s %s%s\n' "$GRAY" "$G_COPY" "$OWNER" "$G_MID" "$SITE" "$RST"; }

# Compact title bar at the top of every screen.
ui_title_bar() {
  local w inner title="XProtocol" tag="${TAGLINE_SHORT:-}" version pad
  w=$(ui_width); inner=$(( w - 2 ))
  version=$(app_version)
  # The row is "  <diamond> " + title + "  " + tag + padding + version + "  ".
  pad=$(( inner - 4 - ${#title} - 2 - ${#tag} - ${#version} - 2 ))
  (( pad < 1 )) && pad=1
  printf '  %s%s%s%s%s\n' "$DIM$TEAL" "$G_TL" "$(ui_line "$inner")" "$G_TR" "$RST"
  printf '  %s%s%s  %s%s %s%s  %s%s%s%*s%s%s%s  %s%s%s\n' \
    "$DIM$TEAL" "$G_V" "$RST" "$BOLD$ACC" "$G_SEC" "$title" "$RST" "$PURPLE" "$tag" "$RST" \
    "$pad" "" "$GRAY" "$version" "$RST" "$DIM$TEAL" "$G_V" "$RST"
  printf '  %s%s%s%s%s\n' "$DIM$TEAL" "$G_BL" "$(ui_line "$inner")" "$G_BR" "$RST"
}

# Large logo for the main menu and the start of an install on a roomy terminal.
ui_logo() {
  # shellcheck disable=SC1003  # the backslashes are part of the art
  local -a art=(
    '__  __ ____                _                        _ '
    '\ \/ /|  _ \  _ __   ___  | |_   ___    ___   ___  | |'
    ' \  / | |_) || '\''__| / _ \ | __| / _ \  / __| / _ \ | |'
    ' /  \ |  __/ | |   | (_) || |_ | (_) || (__ | (_) || |'
    '/_/\_\|_|    |_|    \___/  \__| \___/  \___| \___/ |_|'
  )
  local i version; version=$(app_version)
  for i in "${!art[@]}"; do
    printf '  %s%s%s\n' "$BOLD${LOGO_TINT[i]}" "${art[i]}" "$RST"
  done
  printf '  %s%s%s%s\n' "$PURPLE" "${TAGLINE:-}" "$RST" "${version:+  $GRAY$G_MID$RST  $version}"
  copyright_line
}

# ui_header [big]: the top of a screen. Clears the screen only inside the menu.
ui_header() {
  if ui_rich; then
    ui_term_size
    (( MENU_PID )) && printf '\033[H\033[2J\033[3J'
  fi
  if [[ "${1:-}" == big ]] && ui_rich && (( UI_ROWS >= 30 && UI_COLS >= 58 )); then
    echo; ui_logo
  else
    ui_title_bar
  fi
  UI_PAUSED=0
}

section() {
  printf '\n  %s%s %s%s\n' "$BOLD$PURPLE" "$G_SEC" "$1" "$RST"
  printf '  %s%s%s\n' "$DIM$TEAL" "$(ui_line "$(ui_width)")" "$RST"
  UI_PAUSED=0
}

step() { # step N TOTAL "Title"
  printf '\n  %s%s Step %s/%s %s %s%s\n' "$BOLD$PURPLE" "$G_SEC" "$1" "$2" "$G_MID" "$3" "$RST"
  printf '  %s%s%s\n' "$DIM$TEAL" "$(ui_line "$(ui_width)")" "$RST"
  UI_PAUSED=0
}

# ui_kv <label> <value> [colour]: one "label  value" row inside a card.
ui_kv() {
  printf '  %s%s%s  %s%-14s%s %s%s%s\n' "$DIM$TEAL" "$G_V" "$RST" "$GRAY" "$1" "$RST" "${3:-}" "$2" "$RST"
  UI_PAUSED=0
}
card_top() {
  local pad=$(( $(ui_width) - ${#1} - 4 )); (( pad < 1 )) && pad=1
  printf '\n  %s%s%s %s%s%s %s%s%s\n' "$DIM$TEAL" "$G_TL" "$G_H" "$BOLD$ACC" "$1" "$RST" "$DIM$TEAL" "$(ui_line "$pad")" "$RST"
  UI_PAUSED=0
}
card_sep() {
  local pad=$(( $(ui_width) - ${#1} - 4 )); (( pad < 1 )) && pad=1
  printf '  %s%s%s %s %s%s\n' "$DIM$TEAL" "$G_LT" "$G_H" "$1" "$(ui_line "$pad")" "$RST"
  UI_PAUSED=0
}
card_text() { printf '  %s%s%s  %s\n' "$DIM$TEAL" "$G_V" "$RST" "$1"; UI_PAUSED=0; }
card_end() { printf '  %s%s%s%s\n' "$DIM$TEAL" "$G_BL" "$(ui_line $(( $(ui_width) - 1 )))" "$RST"; UI_PAUSED=0; }
# A value on a line of its own, with nothing around it, so it copies cleanly.
card_copy() { printf '\n  %s%s%s\n\n' "$BOLD$ACC" "$1" "$RST"; UI_PAUSED=0; }

# ui_state_row <running|stopped|failed|missing|starting> <label> [detail]
ui_state_row() {
  local dot word colour
  case "$1" in
    running)  dot=$G_ON;   word="running";  colour=$GRN ;;
    starting) dot=$G_HALF; word="starting"; colour=$YEL ;;
    failed)   dot=$G_ON;   word="failed";   colour=$RED ;;
    missing)  dot=$G_OFF;  word="missing";  colour=$GRAY ;;
    *)        dot=$G_OFF;  word="stopped";  colour=$RED ;;
  esac
  printf '  %s%s%s %-13s %s%-9s%s %s\n' "$colour" "$dot" "$RST" "$2" "$colour" "$word" "$RST" "${3:-}"
  UI_PAUSED=0
}
# ui_item <glyph> <label> <value> [colour]: a status row that is not a service.
ui_item() { printf '  %s%s%s %-13s %s\n' "${4:-$PURPLE}" "$1" "$RST" "$2" "$3"; UI_PAUSED=0; }

# The "~" that ends keys such as Home and Page Up.
ui_drop_key() { IFS= read -rsn1 -t 0.05 _ <&"$UI_FD" || true; }

# ui_read_key: wait up to a second for one key and store it in UI_KEY as
# up, down, home, end, pgup, pgdn, enter, esc, backspace, other, or the character.
# Returns 1 at the end of input and 2 when no key was pressed.
ui_read_key() {
  local key="" rest="" status
  UI_KEY=""
  IFS= read -rsn1 -t 1 key <&"$UI_FD"
  status=$?
  (( status > 128 )) && return 2
  (( status == 0 )) || return 1
  case "$key" in
    "") UI_KEY="enter"; return 0 ;;
    $'\177'|$'\b') UI_KEY="backspace"; return 0 ;;
    $'\033') ;;
    *) UI_KEY="$key"; return 0 ;;
  esac
  IFS= read -rsn2 -t 0.05 rest <&"$UI_FD" || true
  case "$rest" in
    '[A'|'OA') UI_KEY="up" ;;
    '[B'|'OB') UI_KEY="down" ;;
    '[H'|'OH') UI_KEY="home" ;;
    '[F'|'OF') UI_KEY="end" ;;
    '[1'|'[7') UI_KEY="home"; ui_drop_key ;;
    '[4'|'[8') UI_KEY="end"; ui_drop_key ;;
    '[5') UI_KEY="pgup"; ui_drop_key ;;
    '[6') UI_KEY="pgdn"; ui_drop_key ;;
    '') UI_KEY="esc" ;;
    *) UI_KEY="other"; ui_drop_key ;;
  esac
  return 0
}

# ui_choose <var> <default index> <option>...: arrow-key picker drawn in place.
# Stores the chosen index (0-based) in <var>; returns 1 when the user backs out.
# Without a terminal it asks for a number; with nobody to ask it takes the default.
ui_choose() {
  local -n __uc_out="$1"
  local __uc_sel="$2" __uc_i __uc_n __uc_drawn=0 __uc_w __uc_pad __uc_line __uc_frame __uc_ans __uc_status
  shift 2
  local -a __uc_opts=("$@")
  __uc_n=${#__uc_opts[@]}
  (( __uc_sel >= 0 && __uc_sel < __uc_n )) || __uc_sel=0
  if [[ -z "$UI_FD" ]]; then __uc_out=$__uc_sel; return 0; fi

  if ! ui_rich; then
    for __uc_i in "${!__uc_opts[@]}"; do printf '    [%d] %s\n' $(( __uc_i + 1 )) "${__uc_opts[__uc_i]}"; done
    while :; do
      printf '  Select 1-%d [%d]: ' "$__uc_n" $(( __uc_sel + 1 ))
      IFS= read -r __uc_ans <&"$UI_FD" || return 1
      __uc_ans=${__uc_ans:-$(( __uc_sel + 1 ))}
      if [[ "$__uc_ans" =~ ^[0-9]+$ ]] && (( __uc_ans >= 1 && __uc_ans <= __uc_n )); then break; fi
    done
    __uc_out=$(( __uc_ans - 1 ))
    return 0
  fi

  ui_term_size
  __uc_w=$(ui_width)
  for __uc_i in "${!__uc_opts[@]}"; do (( ${#__uc_opts[__uc_i]} + 8 > __uc_w )) && __uc_w=$(( ${#__uc_opts[__uc_i]} + 8 )); done
  (( __uc_w > UI_COLS - 3 )) && __uc_w=$(( UI_COLS - 3 ))
  # Hide the cursor and turn off line wrap, so every option is exactly one line to redraw.
  printf '\033[?25l\033[?7l'
  stty -echo <&"$UI_FD" 2>/dev/null || true
  while :; do
    __uc_frame=""
    (( __uc_drawn )) && __uc_frame+=$'\033'"[${__uc_drawn}A"$'\r'
    for __uc_i in "${!__uc_opts[@]}"; do
      if (( __uc_i == __uc_sel )); then
        __uc_pad=$(( __uc_w - 8 - ${#__uc_opts[__uc_i]} ))
        (( __uc_pad < 1 )) && __uc_pad=1
        printf -v __uc_line '  %s%s%s %s %d  %s%*s%s' "$ACC" "$G_SEL" "$RST" "$SEL_BG$BOLD" \
          $(( __uc_i + 1 )) "${__uc_opts[__uc_i]}" "$__uc_pad" "" "$RST"
      else
        printf -v __uc_line '     %s%d%s  %s' "$GRAY" $(( __uc_i + 1 )) "$RST" "${__uc_opts[__uc_i]}"
      fi
      __uc_frame+="${__uc_line}"$'\033[K\n'
    done
    __uc_frame+="  ${DIM}${GRAY}${G_UD} move ${G_MID} Enter select ${G_MID} q back${RST}"$'\033[K\n'
    printf '%s' "$__uc_frame"
    __uc_drawn=$(( __uc_n + 1 ))

    __uc_status=0
    ui_read_key || __uc_status=$?
    case $__uc_status in
      1) UI_KEY="esc" ;;
      2) continue ;;
    esac
    case "$UI_KEY" in
      up|k) (( __uc_sel = (__uc_sel - 1 + __uc_n) % __uc_n )) ;;
      down|j|$'\t') (( __uc_sel = (__uc_sel + 1) % __uc_n )) ;;
      home|pgup) __uc_sel=0 ;;
      end|pgdn) __uc_sel=$(( __uc_n - 1 )) ;;
      [1-9]) (( UI_KEY <= __uc_n )) && __uc_sel=$(( UI_KEY - 1 )) ;;
      enter) break ;;
      esc|q|Q)
        printf '\033[%dA\r\033[J\033[?7h\033[?25h' "$__uc_drawn"
        stty echo <&"$UI_FD" 2>/dev/null || true
        printf '  %s%s Back%s\n' "$DIM$GRAY" "$G_ARR" "$RST"
        return 1
        ;;
    esac
  done
  printf '\033[%dA\r\033[J\033[?7h\033[?25h' "$__uc_drawn"
  stty echo <&"$UI_FD" 2>/dev/null || true
  printf '  %s%s%s %s\n' "$GRN" "$G_OK" "$RST" "${__uc_opts[__uc_sel]}"
  __uc_out="$__uc_sel"
  return 0
}

# pick_yesno "Question" y|n: arrow-key Yes/No; returns 0 for yes.
pick_yesno() {
  local a def=0 d=${2:-n}
  [[ "${d,,}" == y* ]] || def=1
  ui_has_input || { (( def == 0 )); return; }
  printf '\n  %s%s%s\n' "$BOLD" "$1" "$RST"
  ui_choose a "$def" "Yes" "No" || return 1
  (( a == 0 ))
}

# ask VAR "question" [default]: read one line (with line editing on a terminal).
ask() {
  local -n __ask_out="$1"
  local __ask_q="$2" __ask_def="${3-}" __ask_line="" __ask_p __so=$'\001' __sc=$'\002'
  if [[ -z "$UI_FD" ]]; then __ask_out=$__ask_def; return 0; fi
  if [[ "$UI_FD" == 0 && -t 1 ]]; then
    # \001 and \002 mark the colour codes so readline measures the prompt correctly.
    __ask_p="  ${__so}${BOLD}${ACC}${__sc}?${__so}${RST}${__sc} ${__ask_q}"
    [[ -n "$__ask_def" ]] && __ask_p+=" ${__so}${GRAY}${__sc}[${__ask_def}]${__so}${RST}${__sc}"
    read -e -r -p "${__ask_p}: " __ask_line || __ask_line=""
  else
    printf '  %s?%s %s' "$BOLD$ACC" "$RST" "$__ask_q"
    [[ -n "$__ask_def" ]] && printf ' %s[%s]%s' "$GRAY" "$__ask_def" "$RST"
    printf ': '
    IFS= read -r __ask_line <&"$UI_FD" || __ask_line=""
  fi
  __ask_out=${__ask_line:-$__ask_def}
}

ask_secret() { # ask_secret VAR "question": no echo
  local -n __sec_out="$1"
  local __sec_line=""
  if [[ -z "$UI_FD" ]]; then __sec_out=""; return 0; fi
  printf '  %s?%s %s: ' "$BOLD$ACC" "$RST" "$2"
  IFS= read -r -s __sec_line <&"$UI_FD" || __sec_line=""
  printf '\n'
  __sec_out=$__sec_line
}

# ask_port VAR "question" default tcp|udp [avoid...]: asks again on a bad or busy port.
ask_port() {
  local -n __ap_out="$1"
  local __ap_q=$2 __ap_def=$3 __ap_proto=$4 __ap_v __ap_a __ap_bad
  shift 4
  while :; do
    ask __ap_v "$__ap_q" "$__ap_def"
    __ap_bad=""
    if ! valid_port "$__ap_v"; then __ap_bad="Not a port number (1-65535): $__ap_v"
    elif port_busy "$__ap_proto" "$__ap_v"; then __ap_bad="Port $__ap_v/$__ap_proto is already in use on this server."
    else
      for __ap_a in "$@"; do [[ -n "$__ap_a" && "$__ap_a" == "$__ap_v" ]] && __ap_bad="Port $__ap_v is reserved or already chosen for something else."; done
    fi
    [[ -z "$__ap_bad" ]] && break
    if ! ui_has_input; then die "$__ap_bad"; fi
    warn "$__ap_bad Pick another."
  done
  __ap_out=$__ap_v
}

pause() { # press any key
  UI_PAUSED=1
  ui_has_input || return 0
  printf '\n  %s%s Press any key to continue%s ' "$DIM$GRAY" "$G_BL$G_H" "$RST"
  IFS= read -rsn1 _ <&"$UI_FD" || true
  while IFS= read -rsn1 -t 0.02 _ <&"$UI_FD"; do :; done
  printf '\n'
  return 0
}

# Run one menu screen in its own subshell, so Ctrl+C or a failure inside it
# ends only that screen.
run_screen() {
  local status=0
  MENU_IDLE=0
  ui_restore_terminal
  (
    trap 'handle_interrupt' INT
    UI_PAUSED=1
    CANCEL_NOTE="Cancelled."
    screen_status=0
    "$@" || screen_status=$?
    (( UI_PAUSED )) || pause
    exit "$screen_status"
  ) || status=$?
  MENU_IDLE=1
  (( status == 130 )) && sleep 0.4
  return 0
}

spin_wait() { # spin_wait PID "message"
  local pid=$1 msg=$2 i=0
  while kill -0 "$pid" 2>/dev/null; do
    printf '\r  %s%s%s %s' "$ACC" "${SPIN[i % ${#SPIN[@]}]}" "$RST" "$msg"
    i=$((i + 1)); sleep 0.1
  done
  printf '\r\033[K'
}

run() { # run "message" command args...: show a spinner, keep the output in the log
  local msg=$1 rc=0; shift
  mkdir -p "$(dirname "$LOGFILE")" 2>/dev/null || true
  echo "== $msg" >> "$LOGFILE" 2>/dev/null || true
  if [[ -t 1 ]]; then
    "$@" >> "$LOGFILE" 2>&1 &
    local pid=$!
    spin_wait "$pid" "$msg"
    wait "$pid" || rc=$?
  else
    "$@" >> "$LOGFILE" 2>&1 || rc=$?
  fi
  if [[ $rc -eq 0 ]]; then ok "$msg"; else
    err "$msg failed"; tail -n 12 "$LOGFILE" | sed 's/^/      /' >&2; echo "      (full log: $LOGFILE)" >&2
  fi
  return $rc
}

# ------------------------------------------------------------------- main menu
# Arrow keys (or j/k) move, Enter opens, digits jump to an item, q quits.

MENU_ROWS=()        # "id|number|label|hint", "#SECTION", or "" for a gap
MENU_DANGER=" "     # ids whose number is drawn in red
MENU_N=0
MENU_SEL=1          # index in MENU_ROWS of the highlighted item
MENU_TOP=0          # first list row on screen when the list scrolls
MENU_CHOICE=""
MENU_STATUS=""      # status lines, rebuilt each time the menu is shown
MENU_RESIZED=0
MENU_HEAD=()        # logo or title bar plus the status lines, for the current size

menu_reset() { MENU_ROWS=(); MENU_N=0; }
menu_section() { [[ ${#MENU_ROWS[@]} -gt 0 ]] && MENU_ROWS+=(""); MENU_ROWS+=("#$1"); }
menu_add() { MENU_N=$(( MENU_N + 1 )); MENU_ROWS+=("$1|$MENU_N|$2|$3"); }
menu_add_exit() { MENU_ROWS+=("" "exit|0|Exit|Close the menu. Run 'xprotocol-manage' to open it again."); }

menu_is_item() {
  local row="${MENU_ROWS[$1]}"
  [[ -n "$row" && "$row" != \#* ]]
}

menu_move() {
  local n=${#MENU_ROWS[@]} i=$MENU_SEL step
  for (( step = 0; step < n; step++ )); do
    i=$(( (i + $1 + n) % n ))
    if menu_is_item "$i"; then MENU_SEL=$i; return 0; fi
  done
}

menu_jump() {
  local i row num
  for i in "${!MENU_ROWS[@]}"; do
    menu_is_item "$i" || continue
    row="${MENU_ROWS[i]#*|}"; num="${row%%|*}"
    if [[ "$num" == "$1" ]]; then MENU_SEL=$i; return 0; fi
  done
  return 1
}

menu_sel_id() {
  local i row
  for i in "${!MENU_ROWS[@]}"; do
    menu_is_item "$i" || continue
    row="${MENU_ROWS[i]}"
    if [[ "${row%%|*}" == "$1" ]]; then MENU_SEL=$i; return 0; fi
  done
  return 0
}

menu_has_longer() {
  local i row num
  for i in "${!MENU_ROWS[@]}"; do
    menu_is_item "$i" || continue
    row="${MENU_ROWS[i]#*|}"; num="${row%%|*}"
    [[ "$num" == "$1"?* ]] && return 0
  done
  return 1
}

menu_prepare() {
  local -a brand status
  mapfile -t status <<< "$MENU_STATUS"
  (( UI_ROWS < 32 && ${#status[@]} > 2 )) && status=("${status[@]:0:2}")
  if (( UI_ROWS >= 8 + 1 + ${#status[@]} + 1 + ${#MENU_ROWS[@]} + 4 && UI_COLS >= 58 )); then
    mapfile -t brand < <(ui_logo)
  else
    mapfile -t brand < <(ui_title_bar)
  fi
  MENU_HEAD=("${brand[@]}" "" "${status[@]}" "")
}

menu_draw() {
  local digits="${1:-}" w n list_h cap top i row id num label hint title pad colour fill frame=""
  local -a lines=()
  w=$(ui_width)
  n=${#MENU_ROWS[@]}
  lines=("${MENU_HEAD[@]}")

  list_h=$(( UI_ROWS - ${#MENU_HEAD[@]} - 4 ))
  (( list_h < 5 )) && list_h=5
  if (( n <= list_h )); then
    top=0; cap=$n
  else
    cap=$(( list_h - 2 ))
    top=$MENU_TOP
    (( MENU_SEL < top )) && top=$MENU_SEL
    (( MENU_SEL >= top + cap )) && top=$(( MENU_SEL - cap + 1 ))
    if (( top > 0 && top == MENU_SEL )) && [[ "${MENU_ROWS[top - 1]}" == \#* ]]; then top=$(( top - 1 )); fi
    (( top > n - cap )) && top=$(( n - cap ))
    (( top < 0 )) && top=0
    MENU_TOP=$top
    if (( top > 0 )); then lines+=("  ${DIM}${GRAY}${G_UP} more${RST}"); else lines+=(""); fi
  fi

  for (( i = top; i < top + cap && i < n; i++ )); do
    row="${MENU_ROWS[i]}"
    if [[ -z "$row" ]]; then
      lines+=("")
    elif [[ "$row" == \#* ]]; then
      title="${row#\#}"
      pad=$(( w - ${#title} - 1 )); (( pad < 1 )) && pad=1
      printf -v fill '%*s' "$pad" ''
      lines+=("  ${BOLD}${PURPLE}${title}${RST} ${DIM}${TEAL}${fill// /$G_H}${RST}")
    else
      IFS='|' read -r id num label hint <<< "$row"
      colour="$ACC"
      [[ "$MENU_DANGER" == *" ${id} "* ]] && colour="$RED"
      [[ "$id" == "exit" ]] && colour="$GRAY"
      (( ${#num} < 2 )) && num=" ${num}"
      if (( i == MENU_SEL )); then
        pad=$(( w - 7 - ${#label} )); (( pad < 1 )) && pad=1
        printf -v fill '%*s' "$pad" ''
        lines+=("  ${BOLD}${ACC}${G_SEL}${RST} ${SEL_BG}${BOLD}${colour} ${num}${RST}${SEL_BG}${BOLD}  ${label}${fill}${RST}")
      else
        lines+=("     ${colour}${num}${RST}  ${label}")
      fi
    fi
  done

  if (( n > list_h )); then
    if (( top + cap < n )); then lines+=("  ${DIM}${GRAY}${G_DN} more${RST}"); else lines+=(""); fi
  fi

  IFS='|' read -r _ _ _ hint <<< "${MENU_ROWS[MENU_SEL]}"
  lines+=("  ${DIM}${TEAL}$(ui_line "$w")${RST}")
  lines+=("  ${ACC}${G_ARR}${RST} ${hint}")
  if [[ -n "$digits" ]]; then
    lines+=("  ${DIM}${GRAY}${G_UD} move ${G_MID} Enter open ${G_MID} q quit${RST}   ${BOLD}${YEL}#${digits}${RST}")
  else
    lines+=("  ${DIM}${GRAY}${G_UD} move ${G_MID} Enter open ${G_MID} 0-${MENU_N} jump ${G_MID} q quit${RST}")
  fi

  for row in "${lines[@]}"; do frame+="${row}"$'\033[K\n'; done
  printf '\033[H%s\033[J' "$frame"
}

menu_select() {
  local digits="" last_digit=0 now status

  if ! ui_rich; then menu_select_plain; return; fi

  ui_term_size
  menu_prepare
  printf '\033[?25l\033[?7l\033[H\033[2J'
  stty -echo <&"$UI_FD" 2>/dev/null || true
  while :; do
    menu_draw "$digits"
    status=0
    ui_read_key || status=$?
    if (( status == 1 )); then MENU_CHOICE="exit"; break; fi
    now="${EPOCHREALTIME//[!0-9]/}"
    [[ -n "$now" ]] || now=$(( SECONDS * 1000000 ))
    if (( status == 2 )); then
      if (( MENU_RESIZED )); then
        MENU_RESIZED=0; ui_term_size; menu_prepare; printf '\033[H\033[2J'
      fi
      if [[ -n "$digits" ]] && (( now - last_digit > 1500000 )); then digits=""; fi
      continue
    fi
    case "$UI_KEY" in
      up|k) menu_move -1 ;;
      down|j|$'\t') menu_move 1 ;;
      home) MENU_SEL=0; menu_move 1 ;;
      end) MENU_SEL=$(( ${#MENU_ROWS[@]} - 1 )) ;;
      pgup) for _ in 1 2 3 4 5; do menu_move -1; done ;;
      pgdn) for _ in 1 2 3 4 5; do menu_move 1; done ;;
      [0-9])
        if [[ -n "$digits" ]] && (( now - last_digit < 1500000 )) && menu_jump "${digits}${UI_KEY}"; then
          digits+="$UI_KEY"
        else
          digits="$UI_KEY"
          menu_jump "$digits" || digits=""
        fi
        last_digit=$now
        if [[ -n "$digits" ]] && ! menu_has_longer "$digits"; then digits=""; fi
        ;;
      backspace) digits="" ;;
      enter|' ')
        IFS='|' read -r MENU_CHOICE _ <<< "${MENU_ROWS[MENU_SEL]}"
        break ;;
      q|Q|esc) MENU_CHOICE="exit"; break ;;
    esac
  done
  printf '\033[?7h\033[?25h'
  stty echo <&"$UI_FD" 2>/dev/null || true
}

menu_select_tui() { menu_select "$@"; }

menu_select_plain() {
  local row id num label answer
  printf '%s\n' "$MENU_STATUS"
  for row in "${MENU_ROWS[@]}"; do
    if [[ "$row" == \#* ]]; then
      printf '\n  %s\n' "${row#\#}"
    elif [[ -n "$row" ]]; then
      IFS='|' read -r id num label _ <<< "$row"
      printf '  [%2s] %s\n' "$num" "$label"
    fi
  done
  printf '\n  Select an option [0-%s]: ' "$MENU_N"
  if ! IFS= read -r answer <&"$UI_FD"; then MENU_CHOICE="exit"; return; fi
  MENU_CHOICE=""
  if menu_jump "$answer"; then IFS='|' read -r MENU_CHOICE _ <<< "${MENU_ROWS[MENU_SEL]}"; fi
}

menu_goodbye() {
  ui_restore_terminal
  if [[ -t 1 ]]; then printf '\033[H\033[2J'; fi
  printf '\n  %sXProtocol closed.%s Run %sxprotocol-manage%s to open the menu again.\n' "$ACC" "$RST" "$BOLD" "$RST"
  copyright_line
  echo
  exit 0
}

# ------------------------------------------------------------------ small tools

need_root() { [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Run as root (sudo -i, then run the command again)."; }
need_systemd() { command -v systemctl >/dev/null 2>&1 || die "systemd is required."; }

tcp_busy() { ss -Hltn "sport = :$1" 2>/dev/null | grep -q .; }
udp_busy() { ss -Hlun "sport = :$1" 2>/dev/null | grep -q .; }
port_busy() { if [[ "$1" == udp ]]; then udp_busy "$2"; else tcp_busy "$2"; fi; }
valid_port() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= 65535 )); }
public_ip() {
  curl -4 -fsS --max-time 6 https://api.ipify.org 2>/dev/null || curl -4 -fsS --max-time 6 https://ifconfig.me 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}' || echo "127.0.0.1"
}
open_port() { # open_port port/proto [nat]
  local spec="$1"
  [[ "$spec" != */* ]] && spec="${spec}/${2:-tcp}"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
    ufw allow "$spec" >/dev/null 2>&1 || true
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd -q --permanent --add-port="$spec" || true
    [[ "${2:-}" == nat ]] && firewall-cmd -q --permanent --add-masquerade || true
    firewall-cmd -q --reload || true
  fi
}

svc_state() { # unit -> running|starting|failed|stopped|missing
  local u=$1 s
  if ! systemctl cat "$u" >/dev/null 2>&1; then echo missing; return; fi
  s=$(systemctl is-active "$u" 2>/dev/null || true)
  case "$s" in active) echo running ;; activating|reloading) echo starting ;; failed) echo failed ;; *) echo stopped ;; esac
}
installed_version() { [[ -x $BIN ]] && "$BIN" version 2>/dev/null | awk '{print $2}' || true; }
val() { local v=${1#*:}; printf "%s" "${v# }" | sed "s/^ *//"; }
panel_cmd() { XPROTOCOL_CONFIG="$CONFIG" "$BIN" "$@"; }

# ------------------------------------------------------------------------ state
IS_PANEL=0; IS_NODE=0; LEFT_PANEL=0; LEFT_NODE=0
detect_state() {
  IS_PANEL=0; IS_NODE=0; LEFT_PANEL=0; LEFT_NODE=0
  if [[ -f $CONFIG && -f $UNITDIR/$SLUG.service && -x $BIN ]]; then IS_PANEL=1
  elif [[ -f $CONFIG || -f $DATA/$SLUG.db || -d $DATA || -d $CONFDIR ]]; then LEFT_PANEL=1; fi
  if [[ -f $NCONFIG && -f $UNITDIR/$SLUG-node.service && -x $BIN ]]; then IS_NODE=1
  elif [[ -f $NCONFIG || -d $NDATA/openvpn ]]; then LEFT_NODE=1; fi
  return 0
}

# ------------------------------------------------------------ release download

latest_tag() {
  local t="" to=${LATEST_TIMEOUT:-15}
  if (( BETA )); then
    t=$(curl -fsSL --max-time "$to" "https://api.github.com/repos/$REPO/releases?per_page=10" 2>/dev/null | grep -m1 '"tag_name"' | cut -d'"' -f4 || true)
  else
    t=$(curl -fsSIL --max-time "$to" -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest" 2>/dev/null | sed -n 's|.*/tag/||p' || true)
  fi
  printf '%s' "$t"
}

mktmp() {
  [[ -n "$TMP" && -d "$TMP" ]] && return 0
  TMP=$(mktemp -d); TMP_OWNER=$BASHPID
  trap cleanup EXIT
}

set_release_base() {
  local tag=$1
  if (( CUSTOM_RELEASE_URL )); then
    GH_BASE="$RELEASE_URL"
  elif [[ -n "$tag" ]]; then
    GH_BASE="https://github.com/$REPO/releases/download/$tag"
  elif (( BETA )); then
    GH_BASE="$BETA_RELEASE_URL"
  else
    GH_BASE="$RELEASE_URL"
  fi
}

fetch() { # fetch NAME
  curl -fsSL --retry 2 --max-time 300 -o "$TMP/$1" "$GH_BASE/$1"
}

verify_ed25519_sig() {
  local manifest="$1" sig="$2" pub_b64="$3"
  [[ -z "$pub_b64" ]] && return 0
  openssl version 2>/dev/null | grep -qE "^OpenSSL ([3-9]|[1-9][0-9]+)\." || {
    err "OpenSSL 3 or newer is required to verify releases. Upgrade OpenSSL before installing."; return 1; }
  local pub_der="$TMP/pub.der" pub_pem="$TMP/pub.pem" sig_bin="$TMP/sig.bin"
  echo "$pub_b64" | base64 -d > "$pub_der" 2>/dev/null &&
    openssl pkey -pubin -inform DER -in "$pub_der" -out "$pub_pem" 2>/dev/null &&
    base64 -d "$sig" > "$sig_bin" 2>/dev/null &&
    openssl pkeyutl -verify -pubin -inkey "$pub_pem" -rawin -in "$manifest" -sigfile "$sig_bin" >/dev/null 2>&1 || {
      err "The release signature could not be verified. Refusing to install."; return 1; }
  SIGNED=1
}

verify_sha256() {
  local file="$1" manifest="$2" asset_name="$3" sum_file
  sum_file="$(mktemp "${TMP:-/tmp}/asset.sum.XXXXXX")"
  awk -v name="$asset_name" '
    { sub(/\r$/, "", $0) }
    length($1) == 64 && tolower($1) ~ /^[0-9a-f]+$/ && ($2 == name || $2 == "*" name) { print $1 "  " name; found++ }
    END { if (found != 1) exit 1 }
  ' "$manifest" > "$sum_file" || { rm -f "$sum_file"; err "$asset_name is missing or duplicated in SHA256SUMS. Refusing to install."; return 1; }
  local expected actual
  expected="$(awk '{print $1}' "$sum_file")"
  actual="$(sha256sum "$file" | awk '{print $1}')"
  rm -f "$sum_file"
  if [[ "${actual,,}" != "${expected,,}" ]]; then
    err "$asset_name does not match its checksum. Refusing to install."; return 1
  fi
  SUM_OK=1
}

verify_manifest() {
  verify_ed25519_sig "$TMP/SHA256SUMS" "$TMP/SHA256SUMS.sig" "$RELEASE_PUB"
}

verify_assets() {
  local a
  for a in "$@"; do
    verify_sha256 "$TMP/$a" "$TMP/SHA256SUMS" "$a" || return 1
  done
}

# get_binary: leaves the verified new executable at $BIN.new.
get_binary() {
  local arch goarch asset local_binary=$BINARY local_dir base
  arch=$(uname -m)
  case "$arch" in x86_64|amd64) goarch=amd64 ;; aarch64|arm64) goarch=arm64 ;; *) die "Unsupported CPU: $arch" ;; esac
  asset="xprotocol-linux-$goarch"
  SIGNED=0; SUM_OK=0
  mktmp
  if [[ -z "$local_binary" && -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/$asset" ]]; then
    local_binary="$SCRIPT_DIR/$asset"
  fi
  if [[ -n "$local_binary" ]]; then
    [[ -f "$local_binary" ]] || die "Specified binary does not exist: $local_binary"
    local_dir=$(dirname -- "$local_binary")
    base=$(basename -- "$local_binary")
    install -m 0600 -- "$local_binary" "$TMP/$base" || die "Could not stage the local release."
    if [[ -n "$RELEASE_PUB" ]]; then
      [[ -f "$local_dir/SHA256SUMS" && -f "$local_dir/SHA256SUMS.sig" ]] ||
        die "Keep the official binary, SHA256SUMS and SHA256SUMS.sig from the same release together."
      install -m 0600 -- "$local_dir/SHA256SUMS" "$local_dir/SHA256SUMS.sig" "$TMP/" ||
        die "Could not stage the local release checksums."
      verify_manifest && verify_assets "$base" || die "Could not verify the local release."
    elif [[ -f "$local_dir/SHA256SUMS" ]]; then
      install -m 0600 -- "$local_dir/SHA256SUMS" "$TMP/" || die "Could not stage SHA256SUMS."
      verify_assets "$base" || die "Could not verify the local release."
    fi
    asset="$base"
  else
    if (( CUSTOM_RELEASE_URL == 0 )); then
      TAG=${TAG:-$(latest_tag)}
    fi
    set_release_base "$TAG"
    run "Downloading XProtocol ${TAG:-latest} for $goarch" fetch "$asset" || die "Download failed from $GH_BASE."
    if fetch SHA256SUMS 2>/dev/null; then
      if [[ -n "$RELEASE_PUB" ]]; then
        fetch SHA256SUMS.sig 2>/dev/null || die "Could not download SHA256SUMS.sig."
        verify_manifest || die "Could not verify the download signature."
      elif fetch SHA256SUMS.sig 2>/dev/null; then
        warn "SHA256SUMS.sig found but no pinned RELEASE_PUB is configured; verifying SHA-256 checksum only."
      fi
      verify_assets "$asset" || die "Could not verify the download checksum."
    elif (( CUSTOM_RELEASE_URL == 0 )); then
      die "Could not download SHA256SUMS from $GH_BASE. Refusing to install an unverified binary."
    else
      warn "SHA256SUMS not published at $GH_BASE; skipping checksum verification."
    fi
  fi
  if (( SIGNED )); then ok "Signature verified"; elif (( SUM_OK )); then ok "Checksum verified"; fi
  install -m 0755 -- "$TMP/$asset" "$BIN.new" || die "Could not stage the binary."
  "$BIN.new" version >/dev/null 2>&1 || { rm -f "$BIN.new"; die "The binary does not run on this machine."; }

  local xray_asset="xprotocol-xray-linux-$goarch"
  rm -f "$XRAY_BIN.new"
  manifest_has_asset() {
    awk -v name="$1" '{ sub(/\r$/, "", $0) } length($1) == 64 && ($2 == name || $2 == "*" name) { found = 1; exit } END { exit (found ? 0 : 1) }' "$2"
  }
  if [[ -n "$local_binary" ]]; then
    if [[ -f "$local_dir/$xray_asset" ]]; then
      install -m 0600 -- "$local_dir/$xray_asset" "$TMP/$xray_asset" || die "Could not stage local Xray binary."
      if [[ -f "$TMP/SHA256SUMS" ]] && manifest_has_asset "$xray_asset" "$TMP/SHA256SUMS"; then
        verify_sha256 "$TMP/$xray_asset" "$TMP/SHA256SUMS" "$xray_asset" || die "Could not verify local Xray binary."
      fi
      install -m 0755 -- "$TMP/$xray_asset" "$XRAY_BIN.new" && "$XRAY_BIN.new" version >/dev/null 2>&1 || rm -f "$XRAY_BIN.new"
    fi
  elif [[ -f "$TMP/SHA256SUMS" ]] && manifest_has_asset "$xray_asset" "$TMP/SHA256SUMS"; then
    if fetch "$xray_asset" 2>/dev/null; then
      if verify_sha256 "$TMP/$xray_asset" "$TMP/SHA256SUMS" "$xray_asset"; then
        install -m 0755 -- "$TMP/$xray_asset" "$XRAY_BIN.new" || rm -f "$XRAY_BIN.new"
        if [[ -f "$XRAY_BIN.new" ]] && ! "$XRAY_BIN.new" version >/dev/null 2>&1; then
          warn "Downloaded Xray engine could not run; keeping existing engine if present."
          rm -f "$XRAY_BIN.new"
        fi
      else
        warn "Downloaded Xray engine checksum failed; keeping existing engine if present."
      fi
    fi
  fi
}

place_binary() {
  mv -f "$BIN.new" "$BIN"
  chmod 0755 "$BIN"
  if [[ -f "$XRAY_BIN.new" ]]; then
    mv -f "$XRAY_BIN.new" "$XRAY_BIN"
    chmod 0755 "$XRAY_BIN"
  fi
  VER_CACHE=""
}

# install_self ASSET DEST: persist this script for xprotocol-manage.
install_self() {
  local asset=$1 dest=$2 new="$2.new"
  mkdir -p "$LIBDIR"
  if [[ -n "$SCRIPT_SOURCE" && "$SCRIPT_SOURCE" != /dev/fd/* && "$SCRIPT_SOURCE" != /proc/* && -f "$SCRIPT_SOURCE" && "$SCRIPT_SOURCE" != "$dest" ]] && grep -qF "$SELF_MARK" "$SCRIPT_SOURCE" 2>/dev/null; then
    install -m 0755 "$SCRIPT_SOURCE" "$new"
  elif [[ -n "${TMP:-}" && -n "${GH_BASE:-}" ]] && fetch "$asset" 2>/dev/null && grep -qF "$SELF_MARK" "$TMP/$asset" 2>/dev/null; then
    if [[ ! -f "$TMP/SHA256SUMS" && "$CUSTOM_RELEASE_URL" -eq 0 ]]; then
      fetch SHA256SUMS 2>/dev/null || true
    fi
    if [[ -f "$TMP/SHA256SUMS" ]]; then
      if [[ -n "$RELEASE_PUB" ]]; then
        if [[ ! -f "$TMP/SHA256SUMS.sig" ]]; then
          fetch SHA256SUMS.sig 2>/dev/null || { warn "Could not download SHA256SUMS.sig to verify $asset; skipping menu save."; return 1; }
        fi
        verify_manifest || { warn "Downloaded $asset signature failed verification; keeping existing menu if present."; return 1; }
      fi
      verify_assets "$asset" || { warn "Downloaded $asset failed checksum verification; keeping existing menu if present."; return 1; }
    elif (( CUSTOM_RELEASE_URL == 0 )); then
      warn "Could not download SHA256SUMS to verify $asset; skipping menu save."
      return 1
    fi
    install -m 0755 "$TMP/$asset" "$new"
  elif [[ -f "$dest" ]] && grep -qF "$SELF_MARK" "$dest" 2>/dev/null; then
    return 0
  elif [[ -z "$BINARY" ]] && { mktmp; curl -fsSL --max-time 30 -o "$TMP/$asset.dl" "$RAW_BASE/install.sh" 2>/dev/null; } && grep -qF "$SELF_MARK" "$TMP/$asset.dl" 2>/dev/null; then
    install -m 0755 "$TMP/$asset.dl" "$new"
  else
    warn "Could not save the management menu; xprotocol-manage will still need panel.sh."
    return 1
  fi
  mv -f "$new" "$dest"
}

write_dispatcher() {
  mkdir -p "$LIBDIR"
  if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/manage.sh" && "$SCRIPT_DIR/manage.sh" != "$MANAGE" ]]; then
    install -m 0755 "$SCRIPT_DIR/manage.sh" "$MANAGE.new"
  else
    cat > "$MANAGE.new" <<DISPATCH
#!/usr/bin/env bash
# $DISPATCH_MARK: runs the management script of what is installed on this server.
set -euo pipefail
export XPROTOCOL_MANAGE=1
LIB_DIR="\${XPROTOCOL_LIB_DIR:-$LIBDIR}"
SYSTEMD_DIR="\${XPROTOCOL_SYSTEMD_DIR:-$UNITDIR}"
if [[ -f "\$SYSTEMD_DIR/$SLUG.service" && -f "\$LIB_DIR/panel.sh" ]]; then exec bash "\$LIB_DIR/panel.sh" "\$@"; fi
if [[ -f "\$SYSTEMD_DIR/$SLUG-node.service" && -f "\$LIB_DIR/node.sh" ]]; then exec bash "\$LIB_DIR/node.sh" "\$@"; fi
echo "XProtocol is not installed on this server." >&2
exit 1
DISPATCH
    chmod 0755 "$MANAGE.new"
  fi
  mv -f "$MANAGE.new" "$MANAGE"
  ln -sf "$MANAGE" "$MANAGE_BIN"
}

# ------------------------------------------------------------------ packages

OS_FAMILY=""
OS_NAME=""
detect_os() {
  [[ -r /etc/os-release ]] || die "Cannot tell which system this is."
  # shellcheck disable=SC1091
  . /etc/os-release
  local id=${ID:-} ver=${VERSION_ID:-} major
  major=${ver%%.*}
  if [[ $id == ubuntu && $major =~ ^[0-9]+$ ]] && (( 10#$major >= 22 )); then
    OS_FAMILY=debian
  else
    if (( IS_PANEL || IS_NODE )); then
      warn "XProtocol supports Ubuntu 22.04 or newer. This system is ${PRETTY_NAME:-${id:-unknown}}; continuing anyway."
    else
      die "XProtocol supports Ubuntu 22.04 or newer. This system is ${PRETTY_NAME:-${id:-unknown}}."
    fi
    case "${ID_LIKE:-$id}" in
      *debian*|*ubuntu*) OS_FAMILY=debian ;;
      *rhel*|*fedora*|*centos*) OS_FAMILY=rhel ;;
      *) die "Unsupported distribution: ${id:-unknown}. XProtocol supports Ubuntu 22.04 or newer." ;;
    esac
  fi
  OS_NAME=${PRETTY_NAME:-$ID}
}

pkg_install() {
  case "$OS_FAMILY" in
    debian)
      export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
      apt-get -o DPkg::Lock::Timeout=300 update -qq && apt-get -o DPkg::Lock::Timeout=300 install -y -qq "$@" >/dev/null ;;
    rhel)
      local pm=yum; command -v dnf >/dev/null 2>&1 && pm=dnf
      $pm install -y -q epel-release >/dev/null 2>&1 || true
      $pm install -y -q "$@" >/dev/null ;;
  esac
}

ensure_openvpn() {
  run "Installing OpenVPN and tools ($OS_NAME)" pkg_install openvpn iptables curl ca-certificates openssl || die "Package installation failed."
  local ovpn ver major rest minor
  ovpn=$(command -v openvpn)
  ver=$("$ovpn" --version | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
  major=${ver%%.*}; rest=${ver#*.}; minor=${rest%%.*}
  if (( major < 2 || (major == 2 && minor < 5) )); then
    if [[ "$OS_FAMILY" == debian ]]; then
      info "OpenVPN $ver is too old; adding the OpenVPN community repository"
      # shellcheck disable=SC1091
      . /etc/os-release
      command -v curl >/dev/null && command -v gpg >/dev/null || die "OpenVPN $ver is too old and curl or gpg is missing."
      curl -fsSL https://swupdate.openvpn.net/repos/repo-public.gpg | gpg --batch --yes --dearmor -o /usr/share/keyrings/openvpn.gpg || die "Could not download the OpenVPN repository key."
      echo "deb [signed-by=/usr/share/keyrings/openvpn.gpg] https://build.openvpn.net/debian/openvpn/stable ${VERSION_CODENAME} main" > /etc/apt/sources.list.d/openvpn.list
      run "Updating OpenVPN" bash -c 'apt-get -o DPkg::Lock::Timeout=300 update -qq && apt-get -o DPkg::Lock::Timeout=300 install -y -qq openvpn >/dev/null'
      ver=$("$ovpn" --version | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
      major=${ver%%.*}; rest=${ver#*.}; minor=${rest%%.*}
      if (( major < 2 || (major == 2 && minor < 5) )); then die "OpenVPN $ver found; XProtocol needs 2.5 or newer."; fi
    else
      die "OpenVPN $ver found; XProtocol needs 2.5 or newer."
    fi
  fi
  ok "OpenVPN $ver"
  systemctl disable --now openvpn.service openvpn-server@server.service 2>/dev/null || true
}

ensure_ocserv() {
  if ! command -v ocserv >/dev/null 2>&1; then
    run "Installing the OpenConnect server, ocserv ($OS_NAME)" pkg_install ocserv || die "Could not install ocserv. Your distribution may not offer it."
  fi
  local ver; ver=$(ocserv --version 2>&1 | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)
  ok "ocserv ${ver:-?}"
  local u
  for u in ocserv.service ocserv.socket; do
    if systemctl disable --now "$u" >/dev/null 2>&1; then
      systemctl reset-failed "$u" >/dev/null 2>&1 || true
    fi
  done
}

ensure_base_tools() {
  command -v curl >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1 && return 0
  run "Installing tools ($OS_NAME)" pkg_install curl ca-certificates openssl || die "Package installation failed."
}

enable_forwarding() {
  # IPv4 only: turning on IPv6 forwarding globally disables router
  # advertisements and can drop the server's own IPv6 address.
  if [[ -n "$REPO_ROOT" && -f "$REPO_ROOT/deploy/sysctl/99-xprotocol.conf" ]]; then
    install -m 0644 "$REPO_ROOT/deploy/sysctl/99-xprotocol.conf" "$SYSCTL_FILE"
  else
    cat > "$SYSCTL_FILE" <<'EOF'
# XProtocol kernel forwarding profile
# IPv6 forwarding is enabled dynamically per-instance at runtime to avoid breaking host Router Advertisements.
net.ipv4.ip_forward=1
EOF
    chmod 0644 "$SYSCTL_FILE"
  fi
  sysctl -q -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
}

warn_tun() {
  [[ -c /dev/net/tun ]] || warn "WireGuard requires /dev/net/tun. Enable TUN on this host or container before adding a WireGuard server."
}

# ------------------------------------------------- leftovers of a removed install

instance_units() {
  local p
  for p in "$@"; do
    systemctl list-units --all --plain --no-legend "${p}@*" 2>/dev/null | awk '$3 == "active" || $3 == "activating" || $3 == "failed" || $3 == "reloading" { print $1 }'
    systemctl list-unit-files --plain --no-legend --state=enabled "${p}@*" 2>/dev/null | awk '{ print $1 }'
  done | grep '@.\+\.service$' | sort -u || true
}

stop_instances() {
  local file=$1 u; shift
  local list; list=$(instance_units "$@")
  if [[ -n "$list" && -n "$file" ]]; then mkdir -p "$(dirname "$file")"; printf '%s\n' "$list" > "$file"; fi
  while IFS= read -r u; do [[ -n "$u" ]] && systemctl disable --now "$u" >/dev/null 2>&1 || true; done <<< "$list"
}

restore_instances() {
  local file=$1 u n=0
  [[ -f "$file" ]] || return 1
  while IFS= read -r u; do
    [[ -n "$u" ]] || continue
    if systemctl enable --now "$u" >/dev/null 2>&1; then n=$((n + 1)); else warn "Could not start $u; check: journalctl -u ${u%.service}"; fi
  done < "$file"
  rm -f "$file"
  ok "VPN servers started again: $n"
}

remove_aux_units() {
  local scope=$1 purge=${2:-0} pre=$SLUG other=$UNITDIR/$SLUG-node.service dir=$DATA f u net
  if [[ $scope == node ]]; then pre=$SLUG-node; other=$UNITDIR/$SLUG.service; dir=$NDATA; fi
  local -a units=()
  units+=("$pre-egress.service" "$pre-ipsec.service")
  for f in "$UNITDIR/$pre"-psiphon-*.service; do [[ -e $f ]] && units+=("${f##*/}"); done
  if [[ ! -f $other ]]; then
    units+=("$SLUG-smartdns.service")
    while IFS= read -r u; do [[ -n "$u" ]] && units+=("$u"); done < <(instance_units "$SLUG-mtproto")
    units+=("$SLUG-mtproto@.service")
  fi
  for u in "${units[@]}"; do
    if [[ -e $UNITDIR/$u || -d $UNITDIR/$u.d ]] || systemctl is-enabled "$u" >/dev/null 2>&1 || systemctl is-active "$u" >/dev/null 2>&1; then
      systemctl disable --now "$u" >/dev/null 2>&1 || true
      systemctl reset-failed "$u" >/dev/null 2>&1 || true
      rm -f "${UNITDIR:?}/$u"; rm -rf "${UNITDIR:?}/$u.d"
    fi
  done
  net=$dir/egress/run/net.json
  if [[ -x $BIN && -f $net ]]; then "$BIN" egress-net down "$net" >/dev/null 2>&1 || true; fi
  if [[ $purge -eq 1 && ! -f $other ]]; then rm -rf "/var/lib/$SLUG-mtproto"; fi
  systemctl daemon-reload >/dev/null 2>&1 || true
}

backup_leftover() {
  local label=$1 out d; shift
  local -a rel=()
  out="$BACKUP_DIR/$label-previous-$(date +%Y%m%d-%H%M%S).tar.gz"
  for d in "$@"; do [[ -e "$d" ]] && rel+=("${d#/}"); done
  if [[ ${#rel[@]} -gt 0 ]]; then
    (umask 077; tar -czf "$out" -C / "${rel[@]}") || { rm -f "$out"; die "Could not save the backup; nothing was deleted."; }
    chmod 600 "$out"
    ok "Backup of the previous data saved: $out"
    for d in "$@"; do rm -rf "${d:?}"; done
  fi
}

LEFT_ACTION=keep
leftover_choose() { # leftover_choose CONFIGFILE DATADIR
  local cfg=$1 dir=$2 pick=0
  local -a opts=() ids=()
  if [[ -f $cfg ]]; then
    opts+=("Reinstall and keep the previous data (clients, keys, settings)"); ids+=(keep)
  fi
  opts+=("Fresh install: delete the previous data (a backup is saved in /root)"); ids+=(fresh)
  opts+=("Cancel"); ids+=(cancel)
  if (( FRESH )); then LEFT_ACTION=fresh; return 0; fi
  if (( KEEP )) && [[ -f $cfg ]]; then LEFT_ACTION=keep; return 0; fi
  if [[ ! -f $cfg ]]; then
    warn "Data from an earlier installation is in $dir, but its settings file is gone, so it cannot be reused."
    LEFT_ACTION=fresh
    ui_has_input || return 0
  elif ! ui_has_input; then
    LEFT_ACTION=keep; return 0
  else
    warn "XProtocol was removed from this server earlier, but its data is still in $dir."
  fi
  printf '\n  %sWhat should the installer do?%s\n' "$BOLD" "$RST"
  ui_choose pick 0 "${opts[@]}" || pick=$(( ${#opts[@]} - 1 ))
  LEFT_ACTION=${ids[pick]}
  [[ $LEFT_ACTION != cancel ]]
}

brand_init() {
  TAGLINE="VPN Panel $G_MID OpenVPN $G_MID WireGuard $G_MID OpenConnect"
  TAGLINE_SHORT="VPN Panel"
}

# ---------------------------------------------------------------- arguments

CMD=""
PORT=""
SUB_PORT=""
IGNORED_OPT=0
SSL=""
DOMAIN=""
EMAIL=""
OPENVPN_HERE=""
ADMIN_USER="admin"
ORIG_ARGS=("$@")

run_node_script() {
  local script="$LIBDIR/node.sh"
  [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/node.sh" ]] && script="$SCRIPT_DIR/node.sh"
  if [[ ! -f "$script" ]]; then
    mkdir -p "$LIBDIR"
    if curl -fsSL --max-time 30 -o "$LIBDIR/node.sh.tmp" "$RELEASE_URL/node.sh" 2>/dev/null || curl -fsSL --max-time 30 -o "$LIBDIR/node.sh.tmp" "$RAW_BASE/scripts/node.sh" 2>/dev/null; then
      chmod 0755 "$LIBDIR/node.sh.tmp"
      mv -f "$LIBDIR/node.sh.tmp" "$LIBDIR/node.sh"
      script="$LIBDIR/node.sh"
    else
      rm -f "$LIBDIR/node.sh.tmp"
      die "Node management script not found at $script and could not be downloaded from $RELEASE_URL/node.sh."
    fi
  fi
  exec bash "$script" "$@"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    panel|install|update|upgrade|uninstall|status|info|start|stop|restart|logs|password|passwd|license|ssl|openvpn|local-node|ocserv|backup|menu|version|help|node)
      if [[ -z "$CMD" ]]; then CMD="$1"; else ARGS+=("$1"); fi; shift ;;
    --uninstall) CMD=uninstall; shift ;;
    --panel-only|--no-local-node) OPENVPN_HERE=0; shift ;;
    --with-openvpn|--local-node) OPENVPN_HERE=1; shift ;;
    --port) PORT="${2:-}"; shift 2 || shift ;;
    --sub-port) SUB_PORT="${2:-}"; shift 2 || shift ;;
    --udp-port|--tcp-port) IGNORED_OPT=1; shift 2 || shift ;;
    --tcp) IGNORED_OPT=1; shift ;;
    --ssl) SSL="${2:-}"; shift 2 || shift ;;
    --domain) DOMAIN="${2:-}"; shift 2 || shift ;;
    --email) EMAIL="${2:-}"; shift 2 || shift ;;
    --binary) [[ -n "${2:-}" && $2 != -* ]] || die "--binary requires a file path."; BINARY=$2; shift 2 ;;
    --release-url) [[ -n "${2:-}" && $2 != -* ]] || die "--release-url requires a URL."; RELEASE_URL=$2; CUSTOM_RELEASE_URL=1; shift 2 ;;
    --beta) BETA=1; shift ;;
    --yes|-y) YES=1; shift ;;
    --fresh) FRESH=1; shift ;;
    --keep) KEEP=1; shift ;;
    --user|--username) ADMIN_USER="${2:-admin}"; shift 2 || shift ;;
    --purge) PURGE=1; shift ;;
    --force) FORCE=1; shift ;;
    -f|--follow) FOLLOW=1; shift ;;
    --node|--panel-ip) run_node_script "${ORIG_ARGS[@]}" ;;
    -h|--help) CMD=help; shift ;;
    -v|--version) CMD=version; shift ;;
    -*) echo "unknown option: $1 (see: xprotocol-manage help)" >&2; exit 2 ;;
    *) if [[ -n "$CMD" ]]; then ARGS+=("$1"); else echo "unknown command: $1 (see: xprotocol-manage help)" >&2; exit 2; fi; shift ;;
  esac
done
PORT=${PORT:-${XPROTOCOL_PORT:-${OVIRA_PORT:-}}}
SUB_PORT=${SUB_PORT:-${XPROTOCOL_SUB_PORT:-${OVIRA_SUB_PORT:-}}}
ui_init
brand_init
(( IGNORED_OPT )) && printf '  %s--udp-port, --tcp-port and --tcp are ignored: create inbounds in the panel under Inbounds.%s\n' "$DIM" "$RST"

# ------------------------------------------------------------ panel specifics

local_on() {
  local out
  if out=$(panel_cmd openvpn status 2>/dev/null); then
    [[ "$out" == *": yes"* || "$out" == *": on"* ]]
  else
    systemctl list-units --plain --no-legend "${SLUG}-ovpn@*" 2>/dev/null | grep -q running
  fi
}

PI_ADDR=""; PI_MID=""; PI_LIC=""
panel_info_load() {
  local line out
  PI_ADDR=""; PI_MID=""; PI_LIC=""
  out=$(panel_cmd info 2>/dev/null || true)
  while IFS= read -r line; do
    case "$line" in
      panel:*) PI_ADDR=$(val "$line") ;;
      machine*) PI_MID=$(val "$line") ;;
      license:*) PI_LIC=$(val "$line") ;;
    esac
  done <<< "$out"
  return 0
}
panel_port() { panel_cmd info 2>/dev/null | sed -n 's|^panel: *[a-z]*://[^/]*:\([0-9]*\)\(/.*\)\{0,1\}$|\1|p' | head -1; }

ensure_node_tools() {
  command -v iptables >/dev/null 2>&1 && return 0
  run "Installing network tools ($OS_NAME)" pkg_install iptables || die "Could not install network tools."
}

# ----------------------------------------------------------------- unit files

install_unit_file() {
  local name="$1" target="$UNITDIR/$1"
  if [[ -n "$REPO_ROOT" && -f "$REPO_ROOT/deploy/systemd/$name" ]]; then
    install -m 0644 "$REPO_ROOT/deploy/systemd/$name" "$target"
    return 0
  fi
  local ovpn
  ovpn=$(command -v openvpn || echo /usr/sbin/openvpn)
  case "$name" in
    xprotocol.service)
      cat > "$target" <<UNIT
[Unit]
Description=XProtocol VPN Panel
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$BIN serve -config $CONFIG
Restart=always
RestartSec=2
LimitNOFILE=65535
Environment=XPROTOCOL_CONFIG=$CONFIG

[Install]
WantedBy=multi-user.target
UNIT
      ;;
    xprotocol-ovpn@.service)
      cat > "$target" <<UNIT
[Unit]
Description=XProtocol OpenVPN instance %i
After=network-online.target ${SLUG}.service
Wants=network-online.target

[Service]
Type=simple
Environment=XPROTOCOL_CONFIG=$CONFIG
ExecStartPre=-$BIN nat up %i
ExecStart=$ovpn --suppress-timestamps --config $DATA/openvpn/%i.conf
ExecStopPost=-$BIN nat down %i
Restart=on-failure
RestartSec=3
LimitNPROC=infinity
DeviceAllow=/dev/net/tun rw

[Install]
WantedBy=multi-user.target
UNIT
      ;;
    xprotocol-oc@.service)
      cat > "$target" <<UNIT
[Unit]
Description=XProtocol OpenConnect instance %i
After=network-online.target ${SLUG}.service
Wants=network-online.target

[Service]
Type=simple
Environment=XPROTOCOL_CONFIG=$CONFIG
ExecStartPre=-$BIN nat up %i
ExecStart=$BIN oc run %i
ExecReload=/bin/kill -HUP \$MAINPID
ExecStopPost=-$BIN nat down %i
Restart=on-failure
RestartSec=3
TimeoutStopSec=20
LimitNPROC=infinity
LimitNOFILE=65535
DeviceAllow=/dev/net/tun rw

[Install]
WantedBy=multi-user.target
UNIT
      ;;
    xprotocol-wg@.service)
      cat > "$target" <<UNIT
[Unit]
Description=XProtocol WireGuard instance %i
After=network-online.target ${SLUG}.service
Wants=network-online.target

[Service]
Type=simple
Environment=XPROTOCOL_CONFIG=$CONFIG
ExecStartPre=-$BIN nat up %i
ExecStart=$BIN wg run %i
ExecStopPost=-$BIN nat down %i
Restart=on-failure
RestartSec=3
TimeoutStopSec=20
LimitNPROC=infinity
LimitNOFILE=65535
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
DeviceAllow=/dev/net/tun rw

[Install]
WantedBy=multi-user.target
UNIT
      ;;
    xprotocol-ipsec.service)
      cat > "$target" <<UNIT
[Unit]
Description=XProtocol managed IPsec host
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=120
StartLimitBurst=5

[Service]
Type=notify
NotifyAccess=main
TimeoutStartSec=90
Environment=XPROTOCOL_CONFIG=$CONFIG
ExecStart=$BIN ipsec run $DATA/ipsec/host.json
Restart=on-failure
RestartSec=3
TimeoutStopSec=30
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
UNIT
      ;;
  esac
  chmod 0644 "$target"
}

write_panel_units() {
  warn_tun
  mkdir -p "$UNITDIR"
  install_unit_file "xprotocol.service"
  install_unit_file "xprotocol-ovpn@.service"
  install_unit_file "xprotocol-oc@.service"
  install_unit_file "xprotocol-wg@.service"
  install_unit_file "xprotocol-ipsec.service"
  systemctl daemon-reload
}

install_manager() {
  install_self install.sh "$LIBDIR/panel.sh" || true
  if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/node.sh" && "$SCRIPT_DIR/node.sh" != "$LIBDIR/node.sh" ]]; then
    install -m 0755 "$SCRIPT_DIR/node.sh" "$LIBDIR/node.sh.new" && mv -f "$LIBDIR/node.sh.new" "$LIBDIR/node.sh" || true
  fi
  write_dispatcher panel
}

# ------------------------------------------------------------------- install

# Ports XProtocol itself uses: the node agent and outbound routing.
RESERVED_PORTS="62060 61080"
reserved_port() { [[ " $RESERVED_PORTS " == *" $1 "* ]]; }

check_sub_port() {
  if ! valid_port "$1"; then echo "Not a port number (1-65535): $1"
  elif [[ "$1" == "$PORT" ]]; then echo "The subscription port must differ from the panel port $PORT."
  elif reserved_port "$1"; then echo "Port $1 is used by XProtocol itself."
  elif tcp_busy "$1"; then echo "Port $1/tcp is already in use on this server."
  fi
}

panel_wizard() {
  local idx=2
  if ui_has_input; then
    printf '\n  %sEnter keeps the value in brackets. To see all options, run: xprotocol-manage help%s\n' "$DIM$GRAY" "$RST"
  fi

  step 1 4 "Panel"
  if [[ -n "$PORT" ]]; then
    valid_port "$PORT" || die "Not a port number: $PORT"
    reserved_port "$PORT" && die "Port $PORT is used by XProtocol itself; choose another panel port with --port."
    tcp_busy "$PORT" && die "Port $PORT/tcp is already in use; choose another panel port with --port."
  else
    ask_port PORT "Panel port" 2053 tcp $RESERVED_PORTS
  fi
  local bad=""
  if [[ -n "$SUB_PORT" ]]; then
    bad=$(check_sub_port "$SUB_PORT")
    [[ -n "$bad" ]] && die "$bad (--sub-port)"
  elif ui_has_input; then
    while :; do
      ask SUB_PORT "Separate port for subscription links (Enter = same as panel port)" ""
      [[ -z "$SUB_PORT" ]] && break
      bad=$(check_sub_port "$SUB_PORT")
      [[ -z "$bad" ]] && break
      warn "$bad Pick another, or press Enter for none."
    done
  fi

  step 2 4 "This server as a node"
  if [[ -z "$OPENVPN_HERE" ]]; then
    if ui_has_input; then
      printf '  %s  yes: this server also runs VPN inbounds and shows up in the Nodes list as the panel'"'"'s own node%s\n' "$DIM" "$RST"
      printf '  %s  no : panel only, it just manages other nodes (change it later from the menu)%s\n' "$DIM" "$RST"
      if pick_yesno "Use this server as a node too?" y; then OPENVPN_HERE=1; else OPENVPN_HERE=0; fi
    else
      OPENVPN_HERE=1
    fi
  fi

  step 3 4 "HTTPS"
  if [[ -z "$SSL" ]]; then
    if [[ -n "$DOMAIN" ]]; then
      SSL=domain
    elif ui_has_input; then
      printf '  %sThe panel can serve HTTPS with a free Let'"'"'s Encrypt certificate.%s\n' "$DIM" "$RST"
      ui_choose idx 2 "Certificate for a domain (the domain must point at this server)" \
        "Certificate for this server's IP (no domain needed)" "None: plain HTTP" || idx=2
      case "$idx" in 0) SSL=domain ;; 1) SSL=ip ;; *) SSL=none ;; esac
    else
      SSL=none
    fi
  fi
  case "$SSL" in domain|ip|none) ;; *) die "--ssl must be domain, ip or none." ;; esac
  if [[ "$SSL" == domain && -z "$DOMAIN" ]]; then
    while :; do
      ask DOMAIN "Domain for the panel (e.g. panel.example.com)" ""
      [[ -n "$DOMAIN" ]] && break
      ui_has_input || die "A domain is required for --ssl domain."
      warn "A domain is needed for this choice."
    done
  fi
  if [[ "$SSL" != none && -z "$EMAIL" ]]; then ask EMAIL "Email for certificate notices (optional)" ""; fi

  step 4 4 "Review"
  card_top "SUMMARY"
  ui_kv "Panel port" "$PORT/tcp"
  ui_kv "Subscription port" "$([[ -n "$SUB_PORT" ]] && echo "$SUB_PORT/tcp" || echo "same as panel")"
  ui_kv "Admin user" "$ADMIN_USER"
  ui_kv "Node here" "$([[ "$OPENVPN_HERE" == 1 ]] && echo yes || echo no)"
  ui_kv "Inbounds" "none yet: create them in the panel under Inbounds"
  case "$SSL" in
    domain) ui_kv "HTTPS" "Let's Encrypt for $DOMAIN" ;;
    ip) ui_kv "HTTPS" "Let's Encrypt for this server's IP" ;;
    *) ui_kv "HTTPS" "off (plain HTTP)" ;;
  esac
  ui_kv "Release" "$([[ -n "$BINARY" ]] && echo "local file" || { (( BETA )) && echo "newest beta" || echo "newest stable"; })"
  card_end
  if ui_has_input; then pick_yesno "Start installation?" y || return 1; fi
  return 0
}

ready_card_panel() { # ready_card_panel URL PASSWORD
  local v; v=$(app_version)
  card_top "READY $G_MID XProtocol ${v:-}"
  ui_kv "Username" "$ADMIN_USER" "$BOLD"
  if [[ "$OPENVPN_HERE" == 1 ]]; then
    ui_kv "Node" "this server is a node of this panel (add inbounds under Inbounds)"
    ui_kv "Cores" "OpenVPN, OpenConnect and IPsec are installed when an inbound needs them" "$DIM"
  else
    ui_kv "Panel only" "connect nodes under Nodes" "$DIM"
  fi
  card_sep "Panel address (open it in your browser)"
  card_copy "$1"
  card_sep "Password (shown once; change it in the panel)"
  card_copy "$2"
  card_sep "Quick guide"
  card_text "Keep the panel path secret; other paths on that port answer 404."
  card_text "Turn on two-factor sign-in under Settings $G_FLOW My account."
  card_text "Run ${BOLD}xprotocol-manage${RST} any time for the menu (status, update, logs)."
  card_text "Create your first inbound under Inbounds."
  card_text "To add a node, run the node command on another server."
  card_end
}

ready_card_kept() { # ready_card_kept URL
  local v; v=$(app_version)
  card_top "READY $G_MID XProtocol ${v:-}"
  ui_kv "Data" "kept: your clients, keys and settings are back"
  ui_kv "Sign-in" "your existing admin accounts (forgot it? xprotocol-manage password)"
  card_sep "Panel address (open it in your browser)"
  card_copy "$1"
  card_text "Run ${BOLD}xprotocol-manage${RST} any time for the menu."
  card_end
}

restore_from_db() {
  local db=$DATA/$SLUG.db rows="" kind name p n=0 q
  [[ -f "$db" ]] || return 1
  q="SELECT kind, name FROM instances WHERE enabled = 1 AND node_id = 0 AND COALESCE((SELECT enabled FROM nodes WHERE id = 0), 1) = 1"
  if command -v sqlite3 >/dev/null 2>&1; then
    rows=$(sqlite3 -separator ' ' "$db" "$q" 2>/dev/null || true)
  elif command -v python3 >/dev/null 2>&1; then
    rows=$(python3 - "$db" "$q" <<'PY' 2>/dev/null || true
import sqlite3, sys
for k, n in sqlite3.connect(sys.argv[1]).execute(sys.argv[2]):
    print(k, n)
PY
)
  fi
  [[ -n "$rows" ]] || return 1
  while read -r kind name; do
    [[ -n "$name" ]] || continue
    case "$kind" in ocserv) p=oc ;; wireguard) p=wg ;; *) p=ovpn ;; esac
    if systemctl enable --now "$SLUG-$p@$name.service" >/dev/null 2>&1; then n=$((n + 1)); else warn "Could not start $name; check: journalctl -u $SLUG-$p@$name"; fi
  done <<< "$rows"
  ok "VPN servers started again: $n"
}

config_tls_mode() {
  [[ -f "$CONFIG" ]] || { echo "none"; return; }
  sed -nE 's/.*"tlsMode"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$CONFIG" | head -1
}

cmd_install() {
  need_root; need_systemd
  local mode=install
  if (( IS_PANEL )); then mode=update; elif (( LEFT_PANEL )); then mode=leftover; fi
  (( IS_NODE && ! IS_PANEL )) && warn "This server already runs an XProtocol node. A panel is usually installed on its own server."
  ui_header big
  detect_os
  local wipe=0
  if [[ $mode == leftover ]]; then
    leftover_choose "$CONFIG" "$DATA" || { info "Nothing was changed."; return 0; }
    if [[ $LEFT_ACTION == fresh ]]; then mode=install; wipe=1; else mode=keep; fi
  fi

  if [[ $mode == install ]]; then
    panel_wizard || { info "Nothing was changed."; return 0; }
  fi

  echo
  case "$mode" in
    update) section "UPDATING XPROTOCOL"; OPENVPN_HERE=0; local_on && OPENVPN_HERE=1 ;;
    keep) section "REINSTALLING XPROTOCOL (KEEPING YOUR DATA)" ;;
    *) section "INSTALLING XPROTOCOL" ;;
  esac

  ensure_base_tools
  get_binary
  if (( wipe )); then
    echo; remove_aux_units panel 1; backup_leftover "$SLUG" "$CONFDIR" "$DATA"
  fi
  if [[ $mode != keep && "$OPENVPN_HERE" == 1 ]]; then ensure_node_tools; fi
  place_binary
  ok "Installed $("$BIN" version)"
  if [[ $mode == keep ]]; then
    OPENVPN_HERE=0; local_on && OPENVPN_HERE=1
    [[ "$OPENVPN_HERE" == 1 ]] && ensure_node_tools
  fi
  [[ "$OPENVPN_HERE" == 1 ]] && enable_forwarding
  write_panel_units
  install_manager

  if [[ $mode == update ]]; then
    local -a restart_units=("${SLUG}.service")
    local u
    while IFS= read -r u; do
      case "$u" in
        "${SLUG}-wg@"*.service|"${SLUG}-oc@"*.service|"${SLUG}-mtproto@"*.service|"${SLUG}-ipsec.service"|"${SLUG}-smartdns.service"|"${SLUG}-egress.service"|"${SLUG}-xray.service")
          restart_units+=("$u")
          ;;
      esac
    done < <(systemctl list-units --type=service --state=active --no-legend --plain "${SLUG}-*.service" 2>/dev/null | awk '{print $1}')
    systemctl restart "${restart_units[@]}" || die "Failed to restart ${restart_units[*]} (check journalctl -u ${SLUG})."
    echo; ok "XProtocol updated."
    panel_info_load; ui_item "$G_SEC" "Panel" "${PI_ADDR:-unknown}"; echo
    return 0
  fi

  if [[ $mode == keep ]]; then
    PORT=$(panel_port)
    valid_port "${PORT:-}" || die "Could not read the panel port from $CONFIG."
    tcp_busy "$PORT" && die "Port $PORT/tcp is in use by another program; free it and run the installer again."
    systemctl enable --now "${SLUG}.service" >/dev/null 2>&1 || die "The panel did not start; check: journalctl -u $SLUG"
    ok "Panel started"
    open_port "$PORT/tcp"
    SUB_PORT=$(sed -n 's/.*"subPort": *\([0-9][0-9]*\).*/\1/p' "$CONFIG" 2>/dev/null | head -1)
    if valid_port "${SUB_PORT:-}"; then open_port "$SUB_PORT/tcp"; fi
    if [[ "$OPENVPN_HERE" == 1 ]]; then
      restore_instances "$RESTORE_UNITS_FILE" || restore_from_db || warn "Start your VPN servers from Servers in the panel."
    fi
    panel_info_load
    ready_card_kept "${PI_ADDR/SERVER_IP/$(public_ip)}"
    after_install
    return 0
  fi

  local public pubhost out pass base scheme host
  public=$(public_ip)
  info "Public address: $public"
  mkdir -p "$CONFDIR" "$DATA"
  chmod 0750 "$CONFDIR"
  chmod 0711 "$DATA"  # OpenVPN (as nobody) must reach pki/crl.pem
  local local_flag="-local=true"; [[ "$OPENVPN_HERE" == 1 ]] || local_flag="-local=false"
  if [[ -n "$SUB_PORT" ]] && ! grep -q -- '-sub-port' <<<"$("$BIN" init -h 2>&1 || true)"; then
    warn "This release does not support a separate subscription port; set it later in Settings after updating."
    SUB_PORT=""
  fi
  local sub_flag=(); [[ -n "$SUB_PORT" ]] && sub_flag=(-sub-port "$SUB_PORT")
  pubhost=$public; [[ "$SSL" == domain ]] && pubhost=$DOMAIN
  out=$(XPROTOCOL_CONFIG="$CONFIG" "$BIN" init -config "$CONFIG" -data "$DATA" -port "$PORT" ${sub_flag[@]+"${sub_flag[@]}"} -public-host "$pubhost" -username "$ADMIN_USER" $local_flag) || die "Failed to initialize XProtocol database and configuration."
  pass=$(printf '%s\n' "$out" | sed -nE 's/^password:[[:space:]]*//p' | head -1)
  base=$(printf '%s\n' "$out" | sed -nE 's/^panel path:[[:space:]]*//p' | head -1)

  scheme=http; host=$public
  if [[ "$SSL" == domain || "$SSL" == ip ]]; then
    local name=$public; [[ "$SSL" == domain ]] && name=$DOMAIN
    info "Getting a Let's Encrypt certificate for $name"
    mkdir -p "$(dirname "$LOGFILE")" 2>/dev/null || true
    if XPROTOCOL_CONFIG="$CONFIG" "$BIN" ssl issue -mode "$SSL" -domain "$name" -email "$EMAIL" >> "$LOGFILE" 2>&1; then
      local mode_now
      mode_now=$(config_tls_mode)
      if [[ "$mode_now" == "domain" || "$mode_now" == "ip" || "$mode_now" == "custom" ]]; then
        scheme=https; host=$name; ok "HTTPS certificate issued for $name"
      else
        warn "No certificate yet; the panel starts on plain HTTP. Retry later with: xprotocol-manage ssl"
      fi
    else
      warn "No certificate yet; the panel starts on plain HTTP. Retry later with: xprotocol-manage ssl"
    fi
  fi

  systemctl enable --now "${SLUG}.service" >/dev/null 2>&1 || die "The panel did not start; check: journalctl -u $SLUG"
  open_port "$PORT/tcp"
  [[ -n "$SUB_PORT" ]] && open_port "$SUB_PORT/tcp"
  ok "Panel started"
  mkdir -p "$(dirname "$LOGFILE")" 2>/dev/null || true
  printf '[%s] Installed XProtocol port=%s subPort=%s ssl=%s localNode=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)" "$PORT" "${SUB_PORT:-0}" "$SSL" "$local_flag" >> "$LOGFILE" 2>/dev/null || true
  ready_card_panel "$scheme://$host:$PORT$base" "$pass"
  after_install
}

do_install_panel() { cmd_install "$@"; }

after_install() {
  ui_has_input || return 0
  local pick=0
  printf '\n  %sWhat next?%s\n' "$BOLD" "$RST"
  ui_choose pick 0 "Open the XProtocol menu" "Exit to the terminal" || pick=1
  if (( pick == 0 )); then
    detect_state
    (( IS_PANEL )) && main_menu
  else
    printf '\n  %s%s%s Done. Run %sxprotocol-manage%s any time to open the menu.\n' "$GRN" "$G_OK" "$RST" "$BOLD" "$RST"
    copyright_line
    echo
  fi
}

# ------------------------------------------------------------------ uninstall

release_license_for_uninstall() {
  local keep_flag=$1 out rc=0
  (( IS_PANEL )) && [[ -x $BIN ]] || return 0
  systemctl stop "$SLUG.service" 2>/dev/null || true
  out=$(XPROTOCOL_CONFIG="$CONFIG" timeout 45 "$BIN" license-release $keep_flag 2>&1) || rc=$?
  mkdir -p "$(dirname "$LOGFILE")" 2>/dev/null || true
  echo "== license-release (rc=$rc): $out" >> "$LOGFILE" 2>/dev/null || true
}

cmd_uninstall() {
  need_root; need_systemd
  detect_state
  if (( ! IS_PANEL && ! LEFT_PANEL )); then
    (( IS_NODE )) && run_node_script "${ORIG_ARGS[@]}"
    die "No XProtocol panel is installed on this server."
  fi
  local purge=$PURGE
  if [[ $YES -eq 0 ]] && ui_has_input; then
    ui_header
    echo
    printf '  %sRemove the XProtocol panel from this server?%s\n' "$BOLD" "$RST"
    printf '  %sKeeping the data means installing again picks up where you left off.%s\n' "$DIM$GRAY" "$RST"
    local pick=0 word=""; (( purge )) && pick=1
    ui_choose pick "$pick" "Remove, keep data (recommended)" \
      "Remove and delete all data (clients, keys, certificates)" "Cancel" || pick=2
    case $pick in
      0) purge=0 ;;
      1)
        purge=1
        warn "This deletes every client, key and certificate. It cannot be undone."
        ask word "Type delete to confirm" ""
        [[ "$word" == delete ]] || { info "Nothing was changed."; return 0; } ;;
      *) info "Nothing was changed."; return 0 ;;
    esac
  fi
  stop_panel_services() {
    stop_instances "$([[ $purge -eq 1 ]] && echo '' || echo "$RESTORE_UNITS_FILE")" "$SLUG-ovpn" "$SLUG-oc" "$SLUG-wg"
    systemctl disable --now "$SLUG.service" 2>/dev/null || true
    remove_aux_units panel "$purge"
  }
  mkdir -p "$CONFDIR"
  release_license_for_uninstall "$([[ $purge -eq 1 ]] && echo "" || echo --keep-key)"
  run "Stopping services" stop_panel_services
  rm -f "$UNITDIR/${SLUG}.service" "$UNITDIR/${SLUG}-ovpn@.service" "$UNITDIR/${SLUG}-oc@.service" "$UNITDIR/${SLUG}-wg@.service" "$UNITDIR/${SLUG}-ipsec.service"
  if [[ ! -f $UNITDIR/${SLUG}-node.service ]]; then
    rm -f "$BIN" "$XRAY_BIN" "$MANAGE_BIN" "$SYSCTL_FILE"; rm -rf "$LIBDIR"
  else
    rm -f "$LIBDIR/panel.sh"; write_dispatcher node
  fi
  systemctl daemon-reload
  if [[ $purge -eq 1 ]]; then
    rm -rf "${CONFDIR:?}" "${DATA:?}"; ok "XProtocol removed, including all data."
  else
    ok "XProtocol removed. Data kept in $DATA and $CONFDIR."
    info "Run the installer again to reinstall with it (or choose a fresh install)."
  fi
}

do_uninstall() { cmd_uninstall "$@"; }

# ------------------------------------------------------------------ management

require_installed() {
  if (( IS_PANEL )); then return 0; fi
  if (( LEFT_PANEL )); then
    die "XProtocol was removed from this server but its data is still here. Run the installer again to reinstall: bash <(curl -fsSL $RAW_BASE/install.sh)"
  fi
  die "XProtocol is not installed here. Run the installer without options to install it."
}

panel_status_lines() {
  local v st addr tls latest=${MENU_LATEST:-}
  v=$(installed_version); v="${v#v}"; st=$(svc_state "$SLUG.service")
  ui_state_row "$st" "Panel" "XProtocol ${v:-?}"
  addr=${PI_ADDR/SERVER_IP/${MENU_IP:-SERVER_IP}}
  ui_item "$G_SEC" "Address" "${addr:-unknown}"
  case "$PI_ADDR" in
    https://*) tls="on (Let's Encrypt certificate)" ;;
    *) tls="off (plain HTTP); turn it on with: xprotocol-manage ssl" ;;
  esac
  ui_item "$G_SEC" "HTTPS" "$tls"
  ui_item "$G_SEC" "License" "${PI_LIC:-unlimited (XProtocol)}"
  if (( ${MENU_LOCAL:-0} )); then
    ui_item "$G_SEC" "Node here" "yes: this server is a node of this panel"
  else
    ui_item "$G_SEC" "Node here" "no: panel only (connect nodes, or turn it on in the menu)"
  fi
  if [[ -z "$latest" ]]; then
    ui_item "$G_SEC" "Update" "could not check for a newer release"
  elif [[ -n "$v" && "$latest" != "v$v" ]]; then
    ui_item "$G_UP" "Update" "$latest is available $G_FLOW Update XProtocol (xprotocol-manage update)" "$YEL"
  else
    ui_item "$G_OK" "Update" "up to date" "$GRN"
  fi
}

cmd_status() {
  require_installed
  ui_header
  section "STATUS"
  MENU_LOCAL=0; local_on && MENU_LOCAL=1
  panel_info_load
  [[ -n "${MENU_IP:-}" ]] || MENU_IP=$(public_ip 2>/dev/null || true)
  MENU_LATEST=$(LATEST_TIMEOUT=6 latest_tag 2>/dev/null || true)
  panel_status_lines
  [[ -n "$PI_MID" ]] && ui_item "$G_SEC" "Machine ID" "$PI_MID"
  local u any=0
  while read -r u; do
    [[ -n "$u" ]] || continue
    (( any )) || { echo; any=1; }
    ui_state_row "$(svc_state "$u")" "${u%.service}"
  done < <(instance_units "$SLUG-ovpn" "$SLUG-oc" "$SLUG-wg")
  echo
}

cmd_info() {
  require_installed
  panel_cmd info
}

cmd_service() { # start|stop|restart
  require_installed; need_root
  local unit=$SLUG.service verb
  case "$1" in start) verb=Starting ;; stop) verb=Stopping ;; *) verb=Restarting ;; esac
  if [[ "$1" == stop && $YES -eq 0 ]] && (( MENU_PID )) && ui_has_input; then
    pick_yesno "Stop the panel? You cannot reach it until it is started again." n || { info "Nothing was changed."; return 0; }
  fi
  run "$verb ${unit%.service}" systemctl "$1" "$unit" || return 1
}

cmd_logs() {
  require_installed
  local unit=$SLUG.service target=${ARGS[0]:-}
  if [[ -n "$target" ]]; then
    unit="$SLUG-ovpn@$target.service"
    local alt
    for alt in oc wg; do
      if systemctl cat "$SLUG-$alt@$target.service" >/dev/null 2>&1 && ! systemctl cat "$unit" >/dev/null 2>&1; then unit="$SLUG-$alt@$target.service"; fi
    done
  fi
  CANCEL_NOTE=""
  if [[ $FOLLOW -eq 1 ]]; then journalctl -u "$unit" -n 50 -f --no-pager; else journalctl -u "$unit" -n 100 --no-pager; fi
}

cmd_update() {
  require_installed; need_root
  if [[ -n "$BINARY" ]]; then
    do_install_panel
    return
  fi
  local cur latest; cur=$(installed_version)
  latest=$(latest_tag)
  if [[ -n "$latest" && "$latest" == "v$cur" && $FORCE -eq 0 ]]; then
    ui_header
    ok "XProtocol $cur is the newest release."
    mktmp; [[ -f "$LIBDIR/panel.sh" ]] || { set_release_base "$latest"; install_manager; }
    return 0
  fi
  [[ -n "$latest" ]] && info "Installed $cur $G_FLOW $latest"
  TAG=$latest
  do_install_panel
}

cmd_password() {
  require_installed; need_root
  ui_header
  section "ADMIN PASSWORD"
  printf '  Panel admins:\n'
  panel_cmd admin list 2>/dev/null | sed 's/^/    /'
  echo
  local user pw out
  user=${ARGS[0]:-}
  if [[ -z "$user" ]]; then ask user "Which admin?" "$ADMIN_USER"; fi
  ask_secret pw "New password (Enter = make a strong random one)"
  if [[ -n "$pw" ]]; then
    out=$(panel_cmd admin passwd -username "$user" -password "$pw") || { err "$out"; return 1; }
  else
    out=$(panel_cmd admin passwd -username "$user") || { err "$out"; return 1; }
  fi
  echo
  if [[ "$out" == *"store wiring in"* ]]; then
    warn "Admin password reset CLI is not wired in this binary yet ($out)."
    return 1
  fi
  ok "Password changed. Other sessions of $user were signed out."
  card_top "PASSWORD"
  ui_kv "Username" "$user"
  card_sep "Password"
  if [[ -n "$pw" ]]; then card_text "(the one you typed)"; else card_copy "$(printf '%s\n' "$out" | sed -nE 's/^password:[[:space:]]*//p' | head -1)"; fi
  card_end
}

cmd_license() {
  require_installed
  ui_header
  section "STATUS"
  panel_info_load
  ui_item "$G_SEC" "License" "${PI_LIC:-unlimited (XProtocol)}"
  [[ -n "$PI_MID" ]] && ui_item "$G_SEC" "Machine ID" "$PI_MID"
  echo
}

cmd_ssl() {
  require_installed; need_root
  local sub=${ARGS[0]:-} pick=0
  if [[ -z "$sub" ]] && ui_has_input; then
    ui_header
    section "HTTPS CERTIFICATE"
    panel_cmd ssl status 2>/dev/null | sed 's/^/  /' || true
    echo
    ui_choose pick 3 "Certificate for a domain" "Certificate for this server's IP" "Turn HTTPS off (plain HTTP)" "Back" || pick=3
    case "$pick" in 0) sub=domain ;; 1) sub=ip ;; 2) sub=off ;; *) return 0 ;; esac
  fi
  case "${sub:-status}" in
    status) panel_cmd ssl status ;;
    off)
      local out mode_now
      out=$(panel_cmd ssl off) || die "Could not disable HTTPS: $out"
      mode_now=$(config_tls_mode)
      if [[ -z "$mode_now" || "$mode_now" == "none" ]]; then
        systemctl restart "$SLUG.service" && ok "HTTPS is off. The panel restarted on plain HTTP."
      else
        warn "HTTPS was not disabled in $CONFIG ($out)."
      fi ;;
    domain|ip|issue)
      local mode=$sub name=$DOMAIN
      [[ "$sub" == issue ]] && mode=${SSL:-ip}
      if [[ "$mode" == domain && -z "$name" ]]; then ask name "Domain (must point at this server)" ""; fi
      [[ "$mode" == domain && -z "$name" ]] && die "A domain is required."
      [[ "$mode" == ip ]] && name=$(public_ip)
      [[ -n "$EMAIL" ]] || ask EMAIL "Email for certificate notices (optional)" ""
      if panel_cmd ssl issue -mode "$mode" -domain "$name" -email "$EMAIL"; then
        local mode_now
        mode_now=$(config_tls_mode)
        if [[ "$mode_now" == "domain" || "$mode_now" == "ip" || "$mode_now" == "custom" ]]; then
          systemctl restart "$SLUG.service"; ok "HTTPS is on for $name. The panel restarted."
        else
          warn "The certificate was not issued yet; HTTPS remains off."
        fi
      else
        die "The certificate could not be issued."
      fi ;;
    *) die "Use: xprotocol-manage ssl [status|domain|ip|off]" ;;
  esac
}

cmd_openvpn() {
  require_installed; need_root
  local sub=${ARGS[0]:-status}
  case "$sub" in
    status) panel_cmd openvpn status ;;
    enable)
      local out
      ui_header
      detect_os
      ensure_node_tools
      enable_forwarding
      write_panel_units
      out=$(XPROTOCOL_MANAGE=1 panel_cmd openvpn enable) || die "Could not enable local node: $out"
      if [[ "$out" == *"wired in"* ]]; then
        warn "Local node CLI toggle is not wired in this binary yet ($out)."
        return 1
      fi
      run "Restarting the panel" systemctl restart "$SLUG.service"
      ok "This server is now a node of this panel. Create inbounds under Inbounds." ;;
    disable)
      local out
      if [[ $YES -eq 0 ]] && ui_has_input; then pick_yesno "Stop using this server as a node? Clients connected here are disconnected." n || { info "Nothing was changed."; return 0; }; fi
      out=$(XPROTOCOL_MANAGE=1 panel_cmd openvpn disable) || die "Could not disable local node: $out"
      if [[ "$out" == *"wired in"* ]]; then
        warn "Local node CLI toggle is not wired in this binary yet ($out)."
        return 1
      fi
      run "Restarting the panel" systemctl restart "$SLUG.service"
      ok "This server is panel only now. The panel and its other nodes keep working." ;;
    *) die "Use: xprotocol-manage local-node enable|disable|status" ;;
  esac
}

cmd_ocserv() {
  require_installed; need_root
  local sub=${ARGS[0]:-status}
  case "$sub" in
    status) panel_cmd ocserv status ;;
    install)
      detect_os
      ensure_ocserv
      write_panel_units
      ok "OpenConnect is ready. Add an OpenConnect server under Servers in the panel." ;;
    *) die "Use: xprotocol-manage ocserv install|status" ;;
  esac
}

cmd_backup() {
  require_installed; need_root
  local out=${ARGS[0]:-/root/$SLUG-backup-$(date +%Y%m%d-%H%M%S).tar.gz}
  mktmp
  local stage="$TMP/backup"; mkdir -p "$stage"
  local db="$DATA/$SLUG.db"
  [[ -f $db ]] || die "No database found at $db."
  if command -v sqlite3 >/dev/null 2>&1; then sqlite3 "$db" ".backup '$stage/$SLUG.db'"
  elif command -v python3 >/dev/null 2>&1; then python3 - "$db" "$stage/$SLUG.db" <<'PY'
import sqlite3, sys
s = sqlite3.connect(sys.argv[1]); d = sqlite3.connect(sys.argv[2]); s.backup(d); d.close(); s.close()
PY
  else
    systemctl stop "$SLUG.service"
    local cp_rc=0
    cp -a "$db" "$stage/" || cp_rc=$?
    systemctl start "$SLUG.service" || true
    (( cp_rc == 0 )) || die "Failed to copy database file $db."
  fi
  mkdir -p "$(dirname "$out")"
  cp -a "$CONFIG" "$stage/config.json"
  (umask 077; tar -czf "$out" -C "$stage" .)
  chmod 600 "$out"
  ui_header
  ok "Backup saved:"
  card_copy "$out"
  info "It holds the client list, keys and settings. Keep it private."
}

cmd_help() {
  ui_header
  cat <<HELP

  ${BOLD}Manage${RST}
    xprotocol-manage                 menu
    xprotocol-manage status          what is running, versions, address
    xprotocol-manage update          install the newest release (--beta for the beta channel)
    xprotocol-manage password [USER] set a new password for a panel admin
    xprotocol-manage ssl             HTTPS certificate for the panel
    xprotocol-manage local-node enable   make this server a node of its own panel too
    xprotocol-manage local-node disable | status
    xprotocol-manage ocserv install  install the OpenConnect (Cisco AnyConnect) server software
    xprotocol-manage ocserv status
    xprotocol-manage logs [-f]       show (or follow) the log
    xprotocol-manage backup [FILE]   save the database and settings to one file
    xprotocol-manage start|stop|restart
    xprotocol-manage uninstall [--purge]

  ${BOLD}Install the panel on a new server${RST}

    bash <(curl -fsSL $RAW_BASE/install.sh) [options]

    --local-node  --no-local-node  --port N  --sub-port N   (the panel creates no inbounds; add them under Inbounds)
    --ssl domain|ip|none  --domain D  --email E  --user NAME
    --beta  --binary FILE  --release-url URL  --yes  --fresh  --keep  --purge

HELP
  copyright_line
  echo
}

# ------------------------------------------------------------------------ menu

MENU_IP=""; MENU_LATEST=""; MENU_LATEST_DONE=0; MENU_LOCAL=0
SELF_SUM=""

menu_build() {
  local upd="Update XProtocol" v; v=$(installed_version); v="${v#v}"
  [[ -n "$MENU_LATEST" && -n "$v" && "$MENU_LATEST" != "v$v" ]] && upd="Update XProtocol ($MENU_LATEST available)"
  menu_reset
  menu_section "PANEL"
  menu_add status "Status & address" "Panel state, version, address and the running VPN servers."
  menu_add password "Change admin password" "Set a new password for a panel admin. Their other sessions are signed out."
  menu_add ssl "HTTPS certificate" "A free Let's Encrypt certificate for a domain or this server's IP."
  menu_section "SERVICES"
  menu_add restart "Restart the panel" "Restart the panel service."
  menu_add start "Start the panel" "Start the panel if it is stopped."
  menu_add stop "Stop the panel" "Stop the panel service. Asks first."
  menu_add logs "Live logs" "Follow the panel log. Ctrl+C comes back here."
  menu_section "THIS SERVER"
  if (( MENU_LOCAL )); then
    menu_add openvpn "This server as a node: ON (turn off)" "Stop this machine's inbounds and list it as panel only. Asks first."
  else
    menu_add openvpn "This server as a node: OFF (turn on)" "Also use the panel's own machine as a node, so inbounds can run here."
  fi
  menu_add ocserv "Install OpenConnect" "Install the OpenConnect (AnyConnect) server software."
  (( IS_NODE )) && menu_add node "Node on this server" "Open the menu of the node that is installed here."
  menu_section "MAINTENANCE"
  menu_add update "$upd" "Download and install the newest release. Servers stay up."
  menu_add backup "Back up the database" "Save the database and settings to one private file in /root."
  menu_add uninstall "Uninstall XProtocol" "Remove the panel. You choose whether to keep the data. Asks first."
  menu_add_exit
  MENU_DANGER=" stop uninstall "
}

menu_refresh() {
  if ui_rich; then printf '\033[H\033[2J\n  %s%s Loading...%s' "$TEAL" "$G_ARR" "$RST"; fi
  detect_state
  panel_info_load
  [[ -n "$MENU_IP" ]] || MENU_IP=$(public_ip 2>/dev/null || true)
  if (( ! MENU_LATEST_DONE )); then MENU_LATEST=$(LATEST_TIMEOUT=4 latest_tag 2>/dev/null || true); MENU_LATEST_DONE=1; fi
  MENU_LOCAL=0; local_on && MENU_LOCAL=1
  MENU_STATUS=$(panel_status_lines)
  menu_build
}

screen_ssl() { ARGS=(); cmd_ssl; }
screen_backup() { ARGS=(); cmd_backup; }
screen_openvpn() { if (( MENU_LOCAL )); then ARGS=(disable); else ARGS=(enable); fi; cmd_openvpn; }
screen_ocserv() { ARGS=(install); cmd_ocserv; }
screen_logs() { ARGS=(); FOLLOW=1; cmd_logs; }

main_menu() {
  ui_has_input || { cmd_status; return 0; }
  MENU_PID=$BASHPID; MENU_IDLE=1; MENU_SEL=1
  SELF_SUM=$([[ -f "$0" ]] && cksum < "$0" 2>/dev/null || true)
  trap 'MENU_RESIZED=1' WINCH
  local last=""
  while :; do
    menu_refresh
    [[ -n "$last" ]] && menu_sel_id "$last"
    menu_select
    last=$MENU_CHOICE
    case "$MENU_CHOICE" in
      status) run_screen cmd_status ;;
      password) ARGS=(); run_screen cmd_password ;;
      ssl) run_screen screen_ssl ;;
      restart|start|stop) run_screen cmd_service "$MENU_CHOICE" ;;
      logs) run_screen screen_logs ;;
      openvpn) run_screen screen_openvpn ;;
      ocserv) run_screen screen_ocserv ;;
      node) run_screen bash "$LIBDIR/node.sh" menu ;;
      update)
        run_screen cmd_update
        MENU_LATEST_DONE=0; VER_CACHE=""
        if [[ "$0" == "$LIBDIR/panel.sh" && -n "$SELF_SUM" && "$(cksum < "$0" 2>/dev/null || true)" != "$SELF_SUM" ]]; then
          ui_restore_terminal
          exec bash "$LIBDIR/panel.sh" menu
        fi ;;
      backup) run_screen screen_backup ;;
      uninstall)
        run_screen do_uninstall
        detect_state
        (( IS_PANEL )) || { ui_restore_terminal; copyright_line; echo; exit 0; } ;;
      exit) menu_goodbye ;;
      *) ;;
    esac
  done
}

# ------------------------------------------------------------------------ main

case "$CMD" in
  help) cmd_help; exit 0 ;;
  version) if [[ -x $BIN ]]; then "$BIN" version; else echo "xprotocol (not installed)"; fi; exit 0 ;;
esac

need_root
detect_state
case "$CMD" in
  install|panel) cmd_install ;;
  uninstall) cmd_uninstall ;;
  node) run_node_script ${ARGS[@]+"${ARGS[@]}"} ;;
  menu|"")
    if (( IS_PANEL )); then
      [[ -f "$LIBDIR/panel.sh" ]] || { mktmp; install_manager 2>/dev/null || true; }
      main_menu
    elif (( IS_NODE && ! LEFT_PANEL )); then
      run_node_script menu
    else
      cmd_install
    fi ;;
  *)
    if (( ! IS_PANEL )) && (( IS_NODE )); then run_node_script "${ORIG_ARGS[@]}"; fi
    case "$CMD" in
      status) cmd_status ;;
      info) cmd_info ;;
      start|stop|restart) cmd_service "$CMD" ;;
      logs) cmd_logs ;;
      update|upgrade) cmd_update ;;
      password|passwd) cmd_password ;;
      license) cmd_license ;;
      ssl) cmd_ssl ;;
      openvpn|local-node) cmd_openvpn ;;
      ocserv) cmd_ocserv ;;
      backup) cmd_backup ;;
    esac ;;
esac
