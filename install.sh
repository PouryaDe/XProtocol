#!/usr/bin/env bash
set -euo pipefail

# XProtocol Panel Installer & Interactive Management Script
# Aligned with docs/re/01-installer-and-cli.md (no commercial license caps)

export XPROTOCOL_MANAGE=1

SLUG="xprotocol"
BIN="${XPROTOCOL_BIN:-/usr/local/bin/xprotocol}"
MANAGE_BIN="/usr/local/bin/xprotocol-manage"
CONFDIR="/etc/xprotocol"
CONFIG="${XPROTOCOL_CONFIG:-$CONFDIR/config.json}"
DATA="/var/lib/xprotocol"
LIBDIR="${XPROTOCOL_LIB_DIR:-/usr/local/lib/xprotocol}"
SYSTEMD_DIR="${XPROTOCOL_SYSTEMD_DIR:-/etc/systemd/system}"
SYSCTL_FILE="/etc/sysctl.d/99-xprotocol.conf"
INSTALL_LOG="/var/log/xprotocol-install.log"
RESTORE_UNITS_FILE="$CONFDIR/restore-units"

RESERVED_PORTS=(62060 61080)
DEFAULT_PORT=2053
DEFAULT_USER="admin"

RELEASE_URL="${XPROTOCOL_RELEASE_URL:-https://github.com/PouryaDe/XProtocol/releases/latest/download}"
BETA_RELEASE_URL="${XPROTOCOL_BETA_RELEASE_URL:-https://github.com/PouryaDe/XProtocol/releases/download/beta}"
REPO_RAW="${XPROTOCOL_REPO_RAW:-https://raw.githubusercontent.com/PouryaDe/XProtocol/main}"
RELEASE_PUB="${XPROTOCOL_RELEASE_PUB:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# ------------------------------------------------------------------------------
# Terminal colors & logging helpers
# ------------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_RED=$'\033[31m'
  C_CYAN=$'\033[36m'
else
  C_RESET=""
  C_BOLD=""
  C_DIM=""
  C_GREEN=""
  C_YELLOW=""
  C_RED=""
  C_CYAN=""
fi

log_info() { printf "%s==>%s %s\n" "$C_CYAN" "$C_RESET" "$*"; }
log_ok()   { printf "%s[ok]%s %s\n" "$C_GREEN" "$C_RESET" "$*"; }
log_warn() { printf "%s[warn]%s %s\n" "$C_YELLOW" "$C_RESET" "$*" >&2; }
log_err()  { printf "%s[error]%s %s\n" "$C_RED" "$C_RESET" "$*" >&2; }
die()      { log_err "$*"; exit 1; }

log_install() {
  local ts
  ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)"
  mkdir -p "$(dirname "$INSTALL_LOG")" 2>/dev/null || true
  printf "[%s] %s\n" "$ts" "$*" >>"$INSTALL_LOG" 2>/dev/null || true
}

confirm_prompt() {
  local prompt="$1"
  local default="${2:-n}"
  if [[ "${AUTO_YES:-0}" -eq 1 ]]; then
    return 0
  fi
  if [[ ! -t 0 ]]; then
    local piped=""
    read -r piped || true
    piped="${piped:-$default}"
    case "${piped,,}" in
      y|yes) return 0 ;;
      *) return 1 ;;
    esac
  fi
  local hint="[y/N]"
  [[ "$default" == "y" ]] && hint="[Y/n]"
  local ans=""
  read -r -p "${prompt} ${hint}: " ans || true
  ans="${ans:-$default}"
  case "${ans,,}" in
    y|yes) return 0 ;;
    *) return 1 ;;
  esac
}

prompt_value() {
  local prompt="$1"
  local default="${2:-}"
  if [[ "${AUTO_YES:-0}" -eq 1 || ! -t 0 ]]; then
    printf "%s" "$default"
    return 0
  fi
  local ans=""
  if [[ -n "$default" ]]; then
    read -r -p "${prompt} [${default}]: " ans || true
    printf "%s" "${ans:-$default}"
  else
    read -r -p "${prompt}: " ans || true
    printf "%s" "$ans"
  fi
}

# ------------------------------------------------------------------------------
# System & state checks
# ------------------------------------------------------------------------------
require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "This command must be run as root (try sudo)."
  fi
}

require_systemd() {
  if ! command -v systemctl >/dev/null 2>&1 || [[ ! -d /run/systemd/system ]]; then
    die "systemd is required on this host."
  fi
}

OS_ID=""
OS_VERSION_ID=""
OS_MAJOR=0
PKG_MGR="apt"

detect_os() {
  local allow_non_ubuntu="${1:-0}"
  if [[ ! -r /etc/os-release ]]; then
    die "Cannot detect OS (/etc/os-release missing)."
  fi
  # shellcheck disable=SC1091
  source /etc/os-release
  OS_ID="${ID:-unknown}"
  OS_VERSION_ID="${VERSION_ID:-0}"
  OS_MAJOR="${OS_VERSION_ID%%.*}"
  if ! [[ "$OS_MAJOR" =~ ^[0-9]+$ ]]; then
    OS_MAJOR=0
  fi

  case "$OS_ID" in
    ubuntu|debian)
      PKG_MGR="apt"
      ;;
    rhel|centos|rocky|almalinux|fedora)
      if command -v dnf >/dev/null 2>&1; then
        PKG_MGR="dnf"
      else
        PKG_MGR="yum"
      fi
      ;;
    *)
      PKG_MGR="unknown"
      ;;
  esac

  if [[ "$OS_ID" == "ubuntu" && "$OS_MAJOR" -ge 22 ]]; then
    return 0
  fi

  if [[ "$allow_non_ubuntu" -eq 1 && "$PKG_MGR" != "unknown" ]]; then
    log_warn "Unsupported OS (${OS_ID} ${OS_VERSION_ID}); continuing upgrade via ${PKG_MGR}."
    return 0
  fi

  die "Fresh installs require Ubuntu 22.04+ (detected: ${OS_ID} ${OS_VERSION_ID})."
}

detect_arch() {
  local raw
  raw="$(uname -m)"
  case "$raw" in
    x86_64|amd64) printf "amd64" ;;
    aarch64|arm64) printf "arm64" ;;
    *) die "Unsupported CPU architecture: $raw (supported: amd64, arm64)" ;;
  esac
}

IS_PANEL=0
LEFT_PANEL=0
IS_NODE=0

detect_state() {
  IS_PANEL=0
  LEFT_PANEL=0
  IS_NODE=0
  if [[ -f "$SYSTEMD_DIR/xprotocol.service" && -f "$CONFIG" && -x "$BIN" ]]; then
    IS_PANEL=1
  elif [[ -d "$DATA" || -d "$CONFDIR" ]]; then
    LEFT_PANEL=1
  fi
  if [[ -f "$SYSTEMD_DIR/xprotocol-node.service" ]]; then
    IS_NODE=1
  fi
}

validate_port() {
  local port="$1"
  local label="${2:-port}"
  local other="${3:-}"
  if ! [[ "$port" =~ ^[0-9]+$ ]]; then
    die "Invalid ${label}: '$port' (must be a number 1-65535)"
  fi
  if (( port < 1 || port > 65535 )); then
    die "Invalid ${label}: $port (must be between 1 and 65535)"
  fi
  local r
  for r in "${RESERVED_PORTS[@]}"; do
    if (( port == r )); then
      die "Port $port is reserved internally for XProtocol ($r)"
    fi
  done
  if [[ -n "$other" && "$port" == "$other" ]]; then
    die "Subscription port ($port) must differ from main panel port ($other)"
  fi
}

detect_public_ip() {
  local ip=""
  if command -v curl >/dev/null 2>&1; then
    ip="$(curl -fsSL --max-time 4 https://api.ipify.org 2>/dev/null || true)"
    [[ -z "$ip" ]] && ip="$(curl -fsSL --max-time 4 https://ifconfig.me 2>/dev/null || true)"
  fi
  if [[ -z "$ip" ]]; then
    ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  fi
  printf "%s" "${ip:-127.0.0.1}"
}

# ------------------------------------------------------------------------------
# Package installation & host networking setup
# ------------------------------------------------------------------------------
pkg_install() {
  case "$PKG_MGR" in
    apt)
      DEBIAN_FRONTEND=noninteractive apt-get update -qq
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"
      ;;
    dnf)
      dnf install -y -q "$@"
      ;;
    yum)
      yum install -y -q "$@"
      ;;
    *)
      die "No supported package manager found to install: $*"
      ;;
  esac
}

ensure_base_tools() {
  local want_local="${1:-0}"
  local pkgs=(curl ca-certificates openssl)
  if [[ "$want_local" -eq 1 ]]; then
    pkgs+=(iptables)
  fi
  local missing=()
  local p
  for p in "${pkgs[@]}"; do
    case "$p" in
      ca-certificates)
        [[ -d /etc/ssl/certs ]] || missing+=("$p")
        ;;
      *)
        command -v "$p" >/dev/null 2>&1 || missing+=("$p")
        ;;
    esac
  done
  if (( ${#missing[@]} > 0 )); then
    log_info "Installing base packages: ${missing[*]}"
    pkg_install "${missing[@]}"
  fi
}

ensure_openvpn() {
  local need_install=0
  if ! command -v openvpn >/dev/null 2>&1; then
    need_install=1
  else
    local ver major minor
    ver="$(openvpn --version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+' | head -n1 || echo '0.0')"
    major="${ver%%.*}"
    minor="${ver#*.}"
    if (( major < 2 || (major == 2 && minor < 5) )); then
      need_install=1
    fi
  fi

  if [[ "$need_install" -eq 1 ]]; then
    log_info "Ensuring OpenVPN 2.5+ is installed..."
    if [[ "$PKG_MGR" == "apt" ]]; then
      pkg_install curl gnupg lsb-release || true
      pkg_install openvpn || true
      # If distribution OpenVPN < 2.5, add official OpenVPN stable repository
      local ver2 major2 minor2
      ver2="$(openvpn --version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+' | head -n1 || echo '0.0')"
      major2="${ver2%%.*}"
      minor2="${ver2#*.}"
      if (( major2 < 2 || (major2 == 2 && minor2 < 5) )); then
        local codename
        codename="$(lsb_release -cs 2>/dev/null || echo jammy)"
        mkdir -p /etc/apt/keyrings
        curl -fsSL https://swupdate.openvpn.net/repos/repo-public.gpg | gpg --dearmor --yes -o /etc/apt/keyrings/openvpn-repo.gpg
        printf "deb [signed-by=/etc/apt/keyrings/openvpn-repo.gpg] https://build.openvpn.net/debian/openvpn/stable %s main\n" "$codename" \
          >/etc/apt/sources.list.d/openvpn-aptrepo.list
        pkg_install openvpn
      fi
    else
      pkg_install openvpn
    fi
  fi

  # Disable distribution stock OpenVPN services to avoid port/tun conflicts
  systemctl disable --now openvpn.service >/dev/null 2>&1 || true
  systemctl disable --now openvpn-server@server.service >/dev/null 2>&1 || true
}

ensure_ocserv() {
  if ! command -v ocserv >/dev/null 2>&1; then
    log_info "Installing OpenConnect server (ocserv)..."
    pkg_install ocserv
  fi
  # Disable stock ocserv.service/socket so port 443 stays managed by XProtocol
  systemctl disable --now ocserv.socket >/dev/null 2>&1 || true
  systemctl disable --now ocserv.service >/dev/null 2>&1 || true
}

enable_forwarding() {
  log_info "Configuring kernel IPv4 forwarding in $SYSCTL_FILE..."
  if [[ -f "$REPO_ROOT/deploy/sysctl/99-xprotocol.conf" ]]; then
    install -m 0644 "$REPO_ROOT/deploy/sysctl/99-xprotocol.conf" "$SYSCTL_FILE"
  else
    cat >"$SYSCTL_FILE" <<'EOF'
# XProtocol kernel forwarding profile
# IPv6 forwarding is enabled dynamically per-instance at runtime to avoid breaking host Router Advertisements.
net.ipv4.ip_forward=1
EOF
    chmod 0644 "$SYSCTL_FILE"
  fi
  sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 >/dev/null
}

open_port() {
  local port="$1"
  local proto="${2:-tcp}"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
    ufw allow "${port}/${proto}" >/dev/null 2>&1 || true
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --add-port="${port}/${proto}" >/dev/null 2>&1 || true
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
}

# ------------------------------------------------------------------------------
# Release verification & atomic binary installation
# ------------------------------------------------------------------------------
verify_ed25519_sig() {
  local manifest="$1"
  local sig="$2"
  local pub_b64="$3"
  [[ -z "$pub_b64" ]] && return 0
  if ! command -v openssl >/dev/null 2>&1; then
    die "openssl is required for signature verification"
  fi
  local ossl_ver
  ossl_ver="$(openssl version 2>/dev/null | awk '{print $2}' | cut -d. -f1 || echo 0)"
  if [[ "$ossl_ver" =~ ^[0-9]+$ ]] && (( ossl_ver < 3 )); then
    die "OpenSSL 3+ is required to verify Ed25519 signatures (found: $(openssl version))"
  fi
  local pub_pem
  pub_pem="$(mktemp)"
  printf -- "-----BEGIN PUBLIC KEY-----\n%s\n-----END PUBLIC KEY-----\n" "$pub_b64" >"$pub_pem"
  if ! openssl pkeyutl -verify -pubin -inkey "$pub_pem" -rawin -in "$manifest" -sigfile "$sig" >/dev/null 2>&1; then
    rm -f "$pub_pem"
    die "Ed25519 signature verification failed for SHA256SUMS"
  fi
  rm -f "$pub_pem"
  log_ok "Ed25519 manifest signature verified"
}

verify_sha256() {
  local file="$1"
  local manifest="$2"
  local asset_name="$3"
  local expected actual
  expected="$(awk -v name="$asset_name" '$2 == name || $2 == "*"name {print $1; exit}' "$manifest")"
  [[ -z "$expected" ]] && die "Checksum entry not found for $asset_name in SHA256SUMS"
  actual="$(sha256sum "$file" | awk '{print $1}')"
  if [[ "${actual,,}" != "${expected,,}" ]]; then
    die "SHA-256 mismatch for $asset_name (expected $expected, got $actual)"
  fi
  log_ok "SHA-256 verified for $asset_name"
}

place_binary() {
  local src="$1"
  [[ -f "$src" ]] || die "Binary file not found: $src"
  mkdir -p "$(dirname "$BIN")"
  local staged="${BIN}.new"
  cp -f "$src" "$staged"
  chmod 0755 "$staged"
  if ! "$staged" version >/dev/null 2>&1; then
    rm -f "$staged"
    die "Staged binary failed smoke test: $staged version"
  fi
  mv -f "$staged" "$BIN"
  chmod 0755 "$BIN"
  log_ok "Installed binary: $BIN ($("$BIN" version 2>/dev/null || echo 'ok'))"
}

get_binary() {
  local local_bin="${1:-}"
  local beta="${2:-0}"
  local arch
  arch="$(detect_arch)"
  local asset="xprotocol-linux-${arch}"
  local tmp_dir
  tmp_dir="$(mktemp -d /tmp/xprotocol-dl.XXXXXX)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp_dir'" RETURN

  if [[ -n "$local_bin" ]]; then
    [[ -f "$local_bin" ]] || die "Specified binary does not exist: $local_bin"
    local dir base sums sig
    dir="$(dirname "$local_bin")"
    base="$(basename "$local_bin")"
    sums="$dir/SHA256SUMS"
    sig="$dir/SHA256SUMS.sig"
    if [[ -f "$sums" ]]; then
      if [[ -f "$sig" && -n "$RELEASE_PUB" ]]; then
        verify_ed25519_sig "$sums" "$sig" "$RELEASE_PUB"
      fi
      verify_sha256 "$local_bin" "$sums" "$base"
    fi
    place_binary "$local_bin"
    return 0
  fi

  local base_url="$RELEASE_URL"
  [[ "$beta" -eq 1 ]] && base_url="$BETA_RELEASE_URL"

  log_info "Downloading $asset from $base_url..."
  curl -fsSL "${base_url}/${asset}" -o "${tmp_dir}/${asset}"
  if curl -fsSL "${base_url}/SHA256SUMS" -o "${tmp_dir}/SHA256SUMS" 2>/dev/null; then
    if [[ -n "$RELEASE_PUB" ]] && curl -fsSL "${base_url}/SHA256SUMS.sig" -o "${tmp_dir}/SHA256SUMS.sig" 2>/dev/null; then
      verify_ed25519_sig "${tmp_dir}/SHA256SUMS" "${tmp_dir}/SHA256SUMS.sig" "$RELEASE_PUB"
    fi
    verify_sha256 "${tmp_dir}/${asset}" "${tmp_dir}/SHA256SUMS" "$asset"
  else
    log_warn "SHA256SUMS not published at $base_url; skipping checksum verification."
  fi
  place_binary "${tmp_dir}/${asset}"
}

# ------------------------------------------------------------------------------
# Systemd units & management script installation
# ------------------------------------------------------------------------------
install_unit_file() {
  local name="$1"
  local target="$SYSTEMD_DIR/$name"
  local src="$REPO_ROOT/deploy/systemd/$name"
  if [[ -f "$src" ]]; then
    install -m 0644 "$src" "$target"
    return 0
  fi

  case "$name" in
    xprotocol.service)
      cat >"$target" <<'EOF'
[Unit]
Description=XProtocol VPN Panel
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/xprotocol serve -config /etc/xprotocol/config.json
Restart=always
RestartSec=2
LimitNOFILE=65535
Environment=XPROTOCOL_CONFIG=/etc/xprotocol/config.json

[Install]
WantedBy=multi-user.target
EOF
      ;;
    xprotocol-ovpn@.service)
      cat >"$target" <<'EOF'
[Unit]
Description=XProtocol OpenVPN instance %i
After=network-online.target xprotocol.service
Wants=network-online.target

[Service]
Type=simple
Environment=XPROTOCOL_CONFIG=/etc/xprotocol/config.json
ExecStartPre=-/usr/local/bin/xprotocol nat up %i
ExecStart=/usr/sbin/openvpn --suppress-timestamps --config /var/lib/xprotocol/openvpn/%i.conf
ExecStopPost=-/usr/local/bin/xprotocol nat down %i
Restart=on-failure
RestartSec=3
LimitNPROC=infinity
DeviceAllow=/dev/net/tun rw

[Install]
WantedBy=multi-user.target
EOF
      ;;
    xprotocol-wg@.service)
      cat >"$target" <<'EOF'
[Unit]
Description=XProtocol WireGuard instance %i
After=network-online.target xprotocol.service
Wants=network-online.target

[Service]
Type=simple
Environment=XPROTOCOL_CONFIG=/etc/xprotocol/config.json
ExecStartPre=-/usr/local/bin/xprotocol nat up %i
ExecStart=/usr/local/bin/xprotocol wg run %i
ExecStopPost=-/usr/local/bin/xprotocol nat down %i
Restart=on-failure
RestartSec=3
TimeoutStopSec=20
LimitNPROC=infinity
LimitNOFILE=65535
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
DeviceAllow=/dev/net/tun rw

[Install]
WantedBy=multi-user.target
EOF
      ;;
    xprotocol-oc@.service)
      cat >"$target" <<'EOF'
[Unit]
Description=XProtocol OpenConnect instance %i
After=network-online.target xprotocol.service
Wants=network-online.target

[Service]
Type=simple
Environment=XPROTOCOL_CONFIG=/etc/xprotocol/config.json
ExecStartPre=-/usr/local/bin/xprotocol nat up %i
ExecStart=/usr/local/bin/xprotocol oc run %i
ExecReload=/bin/kill -HUP $MAINPID
ExecStopPost=-/usr/local/bin/xprotocol nat down %i
Restart=on-failure
RestartSec=3
TimeoutStopSec=20
LimitNPROC=infinity
LimitNOFILE=65535
DeviceAllow=/dev/net/tun rw

[Install]
WantedBy=multi-user.target
EOF
      ;;
    xprotocol-ipsec.service)
      cat >"$target" <<'EOF'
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
Environment=XPROTOCOL_CONFIG=/etc/xprotocol/config.json
ExecStart=/usr/local/bin/xprotocol ipsec run /var/lib/xprotocol/ipsec/host.json
Restart=on-failure
RestartSec=3
TimeoutStopSec=30
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
      ;;
  esac
  chmod 0644 "$target"
}

write_panel_units() {
  log_info "Writing systemd unit files and management helpers..."
  mkdir -p "$SYSTEMD_DIR" "$LIBDIR"
  install_unit_file "xprotocol.service"
  install_unit_file "xprotocol-ovpn@.service"
  install_unit_file "xprotocol-wg@.service"
  install_unit_file "xprotocol-oc@.service"
  install_unit_file "xprotocol-ipsec.service"

  local self_panel="$SCRIPT_DIR/panel.sh"
  [[ ! -f "$self_panel" && -f "${BASH_SOURCE[0]}" ]] && self_panel="${BASH_SOURCE[0]}"
  if [[ -f "$self_panel" && "$self_panel" != "$LIBDIR/panel.sh" ]]; then
    install -m 0755 "$self_panel" "$LIBDIR/panel.sh"
  elif [[ ! -f "$LIBDIR/panel.sh" ]]; then
    curl -fsSL "${REPO_RAW}/install.sh" -o "$LIBDIR/panel.sh" && chmod 0755 "$LIBDIR/panel.sh"
  fi

  local self_manage="$SCRIPT_DIR/manage.sh"
  if [[ -f "$self_manage" && "$self_manage" != "$LIBDIR/manage.sh" ]]; then
    install -m 0755 "$self_manage" "$LIBDIR/manage.sh"
  elif [[ ! -f "$LIBDIR/manage.sh" ]]; then
    cat >"$LIBDIR/manage.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

export XPROTOCOL_MANAGE=1
LIB_DIR="${XPROTOCOL_LIB_DIR:-/usr/local/lib/xprotocol}"
SYSTEMD_DIR="${XPROTOCOL_SYSTEMD_DIR:-/etc/systemd/system}"

if [[ -f "$SYSTEMD_DIR/xprotocol.service" && -f "$LIB_DIR/panel.sh" ]]; then
  exec bash "$LIB_DIR/panel.sh" "$@"
elif [[ -f "$SYSTEMD_DIR/xprotocol-node.service" && -f "$LIB_DIR/node.sh" ]]; then
  exec bash "$LIB_DIR/node.sh" "$@"
else
  echo "error: XProtocol panel or node installation not found under $SYSTEMD_DIR and $LIB_DIR" >&2
  echo "hint: run install.sh to install XProtocol." >&2
  exit 1
fi
EOF
    chmod 0755 "$LIBDIR/manage.sh"
  fi
  if [[ -f "$LIBDIR/manage.sh" ]]; then
    ln -sf "$LIBDIR/manage.sh" "$MANAGE_BIN"
  fi
  systemctl daemon-reload
}

remove_aux_units() {
  local unit
  local static_units=(
    xprotocol.service
    xprotocol-ipsec.service
    xprotocol-egress.service
    xprotocol-smartdns.service
  )
  for unit in "${static_units[@]}"; do
    systemctl disable --now "$unit" >/dev/null 2>&1 || true
    rm -f "$SYSTEMD_DIR/$unit"
  done

  # Disable and remove active/templated units
  while IFS= read -r unit; do
    [[ -z "$unit" ]] && continue
    systemctl disable --now "$unit" >/dev/null 2>&1 || true
  done < <(systemctl list-units --all --no-legend 'xprotocol-*.service' 2>/dev/null | awk '{print $1}')

  rm -f "$SYSTEMD_DIR"/xprotocol-*.service
  rm -f "$SYSTEMD_DIR"/multi-user.target.wants/xprotocol*.service

  if [[ -f "$DATA/egress/run/net.json" && -x "$BIN" ]]; then
    XPROTOCOL_CONFIG="$CONFIG" "$BIN" egress-net down "$DATA/egress/run/net.json" >/dev/null 2>&1 || true
  fi
  systemctl daemon-reload >/dev/null 2>&1 || true
}

# ------------------------------------------------------------------------------
# Commands implementation
# ------------------------------------------------------------------------------
cmd_help() {
  cat <<'EOF'
XProtocol Panel Management CLI

Usage:
  xprotocol-manage [COMMAND] [OPTIONS]
  bash panel.sh [COMMAND] [OPTIONS]

Commands:
  menu                         Launch interactive TUI management menu (default)
  install | panel              Install, update, or reinstall XProtocol panel
  status                       Show service status, endpoints, and active instances
  info                         Print panel runtime info from config & database
  update | upgrade             Upgrade binary to latest or specified release
  password | passwd [USER]     List admins and reset an admin password
  ssl [status|domain|ip|off]   Inspect or configure Let's Encrypt HTTPS certificate
  local-node|openvpn <action>  Enable, disable, or check local node (enable|disable|status)
  ocserv <install|status>      Install OpenConnect server or inspect its status
  logs [-f] [instance]         View panel logs or instance logs (e.g. udp1194-d3n0)
  backup [FILE]                Create safe SQLite + config .tar.gz archive (chmod 600)
  start | stop | restart       Control xprotocol.service via systemd
  uninstall [--purge]          Uninstall panel (--purge also wipes /etc/xprotocol & /var/lib/xprotocol)
  node [...]                   Delegate execution to node management script
  version | -v | --version     Show XProtocol binary version
  help | -h | --help           Show this help message

Install / Update Options:
  --port <N>                   Panel listening port (default: 2053)
  --sub-port <N>               Optional dedicated subscription portal port
  --ssl <domain|ip|none>       TLS mode (default: none)
  --domain <host>              Domain or public IP for --ssl
  --email <addr>               ACME registration email for --ssl
  --username <name>            Initial owner username (default: admin)
  --local-node | --with-openvpn Enable this host as a local VPN node
  --no-local-node | --panel-only Install panel without local node setup
  --binary <file>              Use local Linux binary file instead of downloading
  --release-url <url>          Override release download base URL
  --beta                       Download from beta release channel
  --fresh | --keep             Reinstall choice when existing data is present
  --purge                      Wipe data/config during uninstall
  --force                      Force update check/replacement
  -y, --yes                    Run non-interactively using flags/defaults
EOF
}

cmd_version() {
  if [[ -x "$BIN" ]]; then
    "$BIN" version
  else
    echo "xprotocol (not yet installed at $BIN)"
  fi
}

cmd_status() {
  require_root
  require_systemd
  detect_state
  printf "%sXProtocol Panel Status%s\n" "$C_BOLD" "$C_RESET"
  printf "  Service    : %s\n" "$(systemctl is-active xprotocol.service 2>/dev/null || echo inactive)"
  if [[ -x "$BIN" ]]; then
    printf "  Version    : %s\n" "$("$BIN" version 2>/dev/null || echo unknown)"
    printf "  License    : Unlimited (Open)\n"
  fi
  if [[ -x "$BIN" && -f "$CONFIG" ]]; then
    XPROTOCOL_CONFIG="$CONFIG" "$BIN" info 2>/dev/null || true
    printf "  Local Node : %s\n" "$(XPROTOCOL_CONFIG="$CONFIG" "$BIN" openvpn status 2>/dev/null | tr '\n' ' ' || echo unknown)"
  fi
  echo "  Active Instances:"
  local any=0 u
  while IFS= read -r u; do
    [[ -z "$u" ]] && continue
    any=1
    printf "    - %s (%s)\n" "$u" "$(systemctl is-active "$u" 2>/dev/null || echo unknown)"
  done < <(systemctl list-units --all --no-legend 'xprotocol-ovpn@*.service' 'xprotocol-wg@*.service' 'xprotocol-oc@*.service' 'xprotocol-ipsec.service' 2>/dev/null | awk '{print $1}')
  [[ "$any" -eq 0 ]] && echo "    (none)"
}

cmd_info() {
  require_root
  [[ -x "$BIN" ]] || die "Binary not found at $BIN"
  XPROTOCOL_CONFIG="$CONFIG" "$BIN" info
}

cmd_service_ctl() {
  require_root
  require_systemd
  local action="$1"
  systemctl "$action" xprotocol.service
  log_ok "xprotocol.service ${action} completed"
}

cmd_logs() {
  require_root
  require_systemd
  local follow=0 target=""
  while (( $# > 0 )); do
    case "$1" in
      -f|--follow) follow=1 ;;
      *) target="$1" ;;
    esac
    shift
  done

  local unit="xprotocol.service"
  if [[ -n "$target" ]]; then
    case "$target" in
      *.service) unit="$target" ;;
      ovpn:*|wg:*|oc:*)
        unit="xprotocol-${target%%:*}@${target#*:}.service"
        ;;
      *)
        if systemctl status "xprotocol-ovpn@${target}.service" >/dev/null 2>&1; then
          unit="xprotocol-ovpn@${target}.service"
        elif systemctl status "xprotocol-wg@${target}.service" >/dev/null 2>&1; then
          unit="xprotocol-wg@${target}.service"
        elif systemctl status "xprotocol-oc@${target}.service" >/dev/null 2>&1; then
          unit="xprotocol-oc@${target}.service"
        else
          unit="$target"
        fi
        ;;
    esac
  fi

  if [[ "$follow" -eq 1 ]]; then
    journalctl -u "$unit" -n 50 -f --no-pager
  else
    journalctl -u "$unit" -n 100 --no-pager
  fi
}

cmd_password() {
  require_root
  [[ -x "$BIN" ]] || die "Binary not found at $BIN"
  local target_user="${1:-}"
  local new_pass="${2:-}"
  echo "Existing admins:"
  XPROTOCOL_CONFIG="$CONFIG" "$BIN" admin list || true
  if [[ -z "$target_user" ]]; then
    target_user="$(prompt_value 'Username to update' "$DEFAULT_USER")"
  fi
  if [[ -z "$new_pass" && -t 0 && "${AUTO_YES:-0}" -eq 0 ]]; then
    read -r -s -p "New password (leave empty to auto-generate strong password): " new_pass || true
    echo ""
  fi
  local args=(-username "$target_user")
  [[ -n "$new_pass" ]] && args+=(-password "$new_pass")
  XPROTOCOL_CONFIG="$CONFIG" "$BIN" admin passwd "${args[@]}"
}

cmd_ssl() {
  require_root
  require_systemd
  [[ -x "$BIN" ]] || die "Binary not found at $BIN"
  local sub="${1:-status}"
  shift || true
  case "$sub" in
    status)
      XPROTOCOL_CONFIG="$CONFIG" "$BIN" ssl status
      ;;
    off|disable|none)
      XPROTOCOL_CONFIG="$CONFIG" "$BIN" ssl off
      systemctl restart xprotocol.service
      log_ok "HTTPS certificate disabled and panel restarted"
      ;;
    domain|ip)
      local host="${1:-}"
      local email="${2:-}"
      if [[ -z "$host" ]]; then
        if [[ "$sub" == "ip" ]]; then
          host="$(detect_public_ip)"
          host="$(prompt_value 'Public IP for TLS certificate' "$host")"
        else
          host="$(prompt_value 'Domain name for Let'\''s Encrypt' '')"
        fi
      fi
      [[ -z "$host" ]] && die "Host/domain is required"
      if [[ -z "$email" ]]; then
        email="$(prompt_value 'ACME email address (optional)' '')"
      fi
      local ssl_args=(-mode "$sub" -domain "$host")
      [[ -n "$email" ]] && ssl_args+=(-email "$email")
      XPROTOCOL_CONFIG="$CONFIG" "$BIN" ssl issue "${ssl_args[@]}"
      open_port 80 tcp
      systemctl restart xprotocol.service
      log_ok "HTTPS certificate configured for $host"
      ;;
    *)
      die "Usage: $0 ssl [status|domain <host> [email]|ip [ip] [email]|off]"
      ;;
  esac
}

cmd_local_node() {
  require_root
  require_systemd
  [[ -x "$BIN" ]] || die "Binary not found at $BIN"
  local action="${1:-status}"
  case "$action" in
    status)
      XPROTOCOL_CONFIG="$CONFIG" "$BIN" openvpn status
      ;;
    enable)
      detect_os 1
      ensure_base_tools 1
      ensure_openvpn
      enable_forwarding
      write_panel_units
      XPROTOCOL_CONFIG="$CONFIG" "$BIN" openvpn enable
      systemctl restart xprotocol.service
      log_ok "Local node enabled"
      ;;
    disable)
      XPROTOCOL_CONFIG="$CONFIG" "$BIN" openvpn disable
      systemctl restart xprotocol.service
      log_ok "Local node disabled"
      ;;
    *)
      die "Usage: $0 local-node [enable|disable|status]"
      ;;
  esac
}

cmd_ocserv() {
  require_root
  require_systemd
  local action="${1:-status}"
  case "$action" in
    install)
      detect_os 1
      ensure_ocserv
      write_panel_units
      log_ok "OpenConnect server (ocserv) installed and system units updated"
      ;;
    status)
      [[ -x "$BIN" ]] || die "Binary not found at $BIN"
      XPROTOCOL_CONFIG="$CONFIG" "$BIN" ocserv status
      ;;
    *)
      die "Usage: $0 ocserv [install|status]"
      ;;
  esac
}

cmd_backup() {
  require_root
  [[ -d "$DATA" && -f "$CONFIG" ]] || die "No XProtocol installation found to back up."
  local ts out_file
  ts="$(date -u '+%Y%m%d-%H%M%S')"
  out_file="${1:-/root/xprotocol-backup-${ts}.tar.gz}"
  local tmp_dir
  tmp_dir="$(mktemp -d /tmp/xprotocol-bk.XXXXXX)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp_dir'" RETURN

  local db_file="$DATA/xprotocol.db"
  if [[ -f "$db_file" ]]; then
    if command -v sqlite3 >/dev/null 2>&1; then
      sqlite3 "$db_file" ".backup '${tmp_dir}/xprotocol.db'"
    elif command -v python3 >/dev/null 2>&1; then
      python3 - "$db_file" "${tmp_dir}/xprotocol.db" <<'PY'
import sqlite3, sys
src = sqlite3.connect(sys.argv[1])
dst = sqlite3.connect(sys.argv[2])
with dst:
    src.backup(dst)
src.close()
dst.close()
PY
    else
      log_warn "sqlite3 and python3 unavailable; briefly stopping panel for consistent DB copy"
      systemctl stop xprotocol.service >/dev/null 2>&1 || true
      cp -f "$db_file" "${tmp_dir}/xprotocol.db"
      systemctl start xprotocol.service >/dev/null 2>&1 || true
    fi
  fi
  cp -f "$CONFIG" "${tmp_dir}/config.json"
  tar -czf "$out_file" -C "$tmp_dir" .
  chmod 0600 "$out_file"
  log_ok "Backup saved to $out_file (chmod 600)"
}

cmd_uninstall() {
  require_root
  require_systemd
  local purge=0
  AUTO_YES=0
  while (( $# > 0 )); do
    case "$1" in
      --purge) purge=1 ;;
      -y|--yes) AUTO_YES=1 ;;
      *) ;;
    esac
    shift
  done

  if ! confirm_prompt "Are you sure you want to uninstall XProtocol?" "n"; then
    echo "Cancelled."
    return 0
  fi

  if [[ -x "$BIN" ]]; then
    XPROTOCOL_CONFIG="$CONFIG" "$BIN" license-release --keep-key >/dev/null 2>&1 || true
  fi

  if [[ "$purge" -eq 0 ]]; then
    mkdir -p "$CONFDIR"
    systemctl list-units --all --no-legend 'xprotocol-ovpn@*.service' 'xprotocol-wg@*.service' 'xprotocol-oc@*.service' 'xprotocol-ipsec.service' 2>/dev/null \
      | awk '{print $1}' >"$RESTORE_UNITS_FILE" || true
  fi

  remove_aux_units
  rm -f "$BIN" "$MANAGE_BIN"
  rm -rf "$LIBDIR"

  if [[ "$purge" -eq 1 ]]; then
    rm -rf "$DATA" "$CONFDIR"
    rm -f "$SYSCTL_FILE"
    log_ok "XProtocol completely purged (binaries, services, config, and database removed)."
  else
    log_ok "XProtocol services and binary removed; config & database retained in $CONFDIR and $DATA."
  fi
}

cmd_install() {
  require_root
  require_systemd

  local port="" sub_port="" ssl_mode="" domain="" email="" username="$DEFAULT_USER"
  local local_node="" binary_path="" beta=0 fresh=0 keep=0 force=0
  AUTO_YES=0

  while (( $# > 0 )); do
    case "$1" in
      --port) port="${2:-}"; shift ;;
      --sub-port) sub_port="${2:-}"; shift ;;
      --ssl) ssl_mode="${2:-}"; shift ;;
      --domain) domain="${2:-}"; shift ;;
      --email) email="${2:-}"; shift ;;
      --username|--user) username="${2:-}"; shift ;;
      --local-node|--with-openvpn) local_node=1 ;;
      --no-local-node|--panel-only) local_node=0 ;;
      --binary) binary_path="${2:-}"; shift ;;
      --release-url) RELEASE_URL="${2:-}"; shift ;;
      --beta) beta=1 ;;
      --fresh) fresh=1 ;;
      --keep) keep=1 ;;
      --force) force=1 ;;
      -y|--yes) AUTO_YES=1 ;;
      --udp-port|--tcp-port) shift ;; # legacy ignored flags
      --tcp) ;; # legacy ignored flag
      *) die "Unknown install option: $1" ;;
    esac
    shift
  done

  port="${port:-${OVIRA_PORT:-}}"
  sub_port="${sub_port:-${OVIRA_SUB_PORT:-}}"

  detect_state

  # Case 1: Update existing active panel
  if [[ "$IS_PANEL" -eq 1 ]]; then
    detect_os 1
    log_info "Existing panel detected — upgrading binary and systemd units..."
    log_install "Starting panel update (beta=${beta}, force=${force})"
    get_binary "$binary_path" "$beta"
    write_panel_units
    systemctl restart xprotocol.service
    log_ok "XProtocol panel updated and restarted."
    cmd_status
    return 0
  fi

  # Case 2: Leftover data from previous install
  local mode="install"
  if [[ "$LEFT_PANEL" -eq 1 ]]; then
    if [[ "$fresh" -eq 1 ]]; then
      mode="fresh"
    elif [[ "$keep" -eq 1 || "$AUTO_YES" -eq 1 ]]; then
      mode="keep"
    else
      echo "Existing XProtocol configuration/database found in $CONFDIR / $DATA."
      if confirm_prompt "Keep existing database & configuration?" "y"; then
        mode="keep"
      else
        mode="fresh"
      fi
    fi

    if [[ "$mode" == "fresh" ]]; then
      local bk_ts
      bk_ts="$(date -u '+%Y%m%d-%H%M%S')"
      local pre_bk="/root/xprotocol-prewipe-${bk_ts}.tar.gz"
      tar -czf "$pre_bk" -C / "${CONFDIR#/}" "${DATA#/}" 2>/dev/null || true
      [[ -f "$pre_bk" ]] && chmod 0600 "$pre_bk" && log_ok "Saved safety backup to $pre_bk"
      rm -rf "$DATA" "$CONFDIR"
      mode="install"
    fi
  fi

  detect_os 0

  if [[ "$mode" == "keep" ]]; then
    log_info "Reinstalling XProtocol while preserving existing data..."
    ensure_base_tools 1
    enable_forwarding
    get_binary "$binary_path" "$beta"
    write_panel_units
    systemctl enable --now xprotocol.service
    if [[ -f "$RESTORE_UNITS_FILE" ]]; then
      local u
      while IFS= read -r u; do
        [[ -n "$u" ]] && systemctl enable --now "$u" >/dev/null 2>&1 || true
      done <"$RESTORE_UNITS_FILE"
    fi
    log_ok "XProtocol reinstalled cleanly with preserved data."
    cmd_status
    return 0
  fi

  # Case 3: Fresh install wizard / non-interactive defaults
  if [[ -z "$port" ]]; then
    port="$(prompt_value 'Panel listening port' "$DEFAULT_PORT")"
  fi
  validate_port "$port" "panel port"

  if [[ -n "$sub_port" ]]; then
    validate_port "$sub_port" "subscription port" "$port"
  elif [[ "$AUTO_YES" -eq 0 && -t 0 ]]; then
    sub_port="$(prompt_value 'Optional dedicated subscription port (leave empty for same port)' '')"
    [[ -n "$sub_port" ]] && validate_port "$sub_port" "subscription port" "$port"
  fi

  if [[ -z "$local_node" ]]; then
    if confirm_prompt "Enable this server as a local VPN node?" "y"; then
      local_node=1
    else
      local_node=0
    fi
  fi

  if [[ -z "$ssl_mode" ]]; then
    ssl_mode="$(prompt_value 'TLS / HTTPS mode (none|domain|ip)' 'none')"
  fi
  case "$ssl_mode" in
    none|domain|ip) ;;
    *) die "Unsupported --ssl mode: $ssl_mode (use none, domain, or ip)" ;;
  esac

  local pub_host
  pub_host="$(detect_public_ip)"
  if [[ "$ssl_mode" == "domain" && -z "$domain" ]]; then
    domain="$(prompt_value 'Domain pointing to this server' '')"
    [[ -z "$domain" ]] && die "--domain is required when --ssl=domain"
  elif [[ "$ssl_mode" == "ip" && -z "$domain" ]]; then
    domain="$pub_host"
  fi
  if [[ "$ssl_mode" != "none" && -z "$email" && "$AUTO_YES" -eq 0 && -t 0 ]]; then
    email="$(prompt_value 'Email for Let'\''s Encrypt notifications (optional)' '')"
  fi
  [[ -n "$domain" && "$ssl_mode" == "domain" ]] && pub_host="$domain"

  ensure_base_tools "$local_node"
  enable_forwarding
  get_binary "$binary_path" "$beta"

  mkdir -p "$CONFDIR" "$DATA"
  chmod 0750 "$CONFDIR"
  chmod 0711 "$DATA" # Allow nobody OpenVPN user to traverse to pki/crl.pem

  local local_bool="false"
  [[ "$local_node" -eq 1 ]] && local_bool="true"

  local init_args=(-config "$CONFIG" -data "$DATA" -port "$port" -public-host "$pub_host" -username "$username" -local="$local_bool")
  [[ -n "$sub_port" ]] && init_args+=(-sub-port "$sub_port")

  log_info "Initializing XProtocol database and panel configuration..."
  local init_out
  init_out="$(XPROTOCOL_CONFIG="$CONFIG" "$BIN" init "${init_args[@]}")"
  printf "%s\n" "$init_out"

  if [[ "$ssl_mode" != "none" ]]; then
    local ssl_args=(-mode "$ssl_mode" -domain "${domain:-$pub_host}")
    [[ -n "$email" ]] && ssl_args+=(-email "$email")
    XPROTOCOL_CONFIG="$CONFIG" "$BIN" ssl issue "${ssl_args[@]}" || log_warn "TLS issuance failed; you can retry later with 'ssl'."
    open_port 80 tcp
  fi

  write_panel_units
  open_port "$port" tcp
  [[ -n "$sub_port" ]] && open_port "$sub_port" tcp

  systemctl enable --now xprotocol.service
  log_install "Installed XProtocol port=${port} subPort=${sub_port:-0} ssl=${ssl_mode} localNode=${local_bool}"

  echo ""
  printf "%s====================================================%s\n" "$C_GREEN" "$C_RESET"
  printf "%s  XProtocol READY%s\n" "$C_BOLD" "$C_RESET"
  printf "%s====================================================%s\n" "$C_GREEN" "$C_RESET"
  printf "  Config  : %s\n" "$CONFIG"
  printf "  Data    : %s\n" "$DATA"
  printf "  Manage  : xprotocol-manage\n"
  printf "%s====================================================%s\n" "$C_GREEN" "$C_RESET"
}

cmd_update() {
  cmd_install "$@"
}

cmd_node() {
  local node_script="$LIBDIR/node.sh"
  [[ -f "$SCRIPT_DIR/node.sh" ]] && node_script="$SCRIPT_DIR/node.sh"
  [[ -f "$node_script" ]] || die "Node management script not found at $node_script"
  exec bash "$node_script" "$@"
}

# ------------------------------------------------------------------------------
# Interactive TUI Menu (arrows / j / k / numbers + plain fallback)
# ------------------------------------------------------------------------------
MENU_ITEMS=(
  "PANEL|Status & address|status"
  "PANEL|Change admin password|password"
  "PANEL|HTTPS certificate (SSL)|ssl_menu"
  "SERVICES|Restart the panel|restart"
  "SERVICES|Start the panel|start"
  "SERVICES|Stop the panel (danger)|stop"
  "SERVICES|Live logs|logs"
  "THIS SERVER|Toggle this server as a local node|local_node_menu"
  "THIS SERVER|Install OpenConnect (ocserv)|ocserv_install"
  "MAINTENANCE|Update XProtocol|update"
  "MAINTENANCE|Back up the database|backup"
  "MAINTENANCE|Uninstall XProtocol (danger)|uninstall_menu"
  "MAINTENANCE|Exit|exit"
)

menu_select_plain() {
  echo ""
  printf "%sXProtocol Management Menu%s\n" "$C_BOLD" "$C_RESET"
  local idx=1 item grp label act current_grp=""
  for item in "${MENU_ITEMS[@]}"; do
    IFS='|' read -r grp label act <<<"$item"
    if [[ "$grp" != "$current_grp" ]]; then
      printf "\n%s[%s]%s\n" "$C_CYAN" "$grp" "$C_RESET"
      current_grp="$grp"
    fi
    printf "  %2d) %s\n" "$idx" "$label"
    idx=$((idx + 1))
  done
  echo ""
  local choice=""
  read -r -p "Select option [1-${#MENU_ITEMS[@]}]: " choice || true
  if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#MENU_ITEMS[@]} )); then
    local chosen="${MENU_ITEMS[$((choice - 1))]}"
    printf "%s" "${chosen##*|}"
    return 0
  fi
  printf "exit"
}

menu_select_tui() {
  if [[ ! -t 0 || ! -t 1 ]]; then
    menu_select_plain
    return 0
  fi

  local sel=0 total=${#MENU_ITEMS[@]} key="" esc=""
  tput civis >/dev/null 2>&1 || true
  # shellcheck disable=SC2064
  trap "tput cnorm >/dev/null 2>&1 || true" RETURN

  while true; do
    local buf="" idx=0 item grp label act current_grp=""
    buf+=$'\033[H\033[J'
    buf+="${C_BOLD}XProtocol Panel Manager${C_RESET} ${C_DIM}(Up/Down or j/k, Enter to select, q to quit)${C_RESET}"$'\n'
    for item in "${MENU_ITEMS[@]}"; do
      IFS='|' read -r grp label act <<<"$item"
      if [[ "$grp" != "$current_grp" ]]; then
        buf+=$'\n'"${C_CYAN}${grp}${C_RESET}"$'\n'
        current_grp="$grp"
      fi
      if (( idx == sel )); then
        buf+="  ${C_GREEN}> $((idx + 1)). ${label}${C_RESET}"$'\n'
      else
        buf+="    $((idx + 1)). ${label}"$'\n'
      fi
      idx=$((idx + 1))
    done
    printf "%s" "$buf"

    IFS= read -rsn1 key || break
    if [[ "$key" == $'\033' ]]; then
      IFS= read -rsn2 -t 0.1 esc || true
      case "$esc" in
        "[A") sel=$(( (sel - 1 + total) % total )) ;;
        "[B") sel=$(( (sel + 1) % total )) ;;
        "[H") sel=0 ;;
        "[F") sel=$((total - 1)) ;;
      esac
    elif [[ "$key" == "k" ]]; then
      sel=$(( (sel - 1 + total) % total ))
    elif [[ "$key" == "j" ]]; then
      sel=$(( (sel + 1) % total ))
    elif [[ "$key" == "q" || "$key" == "0" ]]; then
      printf "exit"
      return 0
    elif [[ "$key" == "" ]]; then
      local chosen="${MENU_ITEMS[$sel]}"
      printf "%s" "${chosen##*|}"
      return 0
    fi
  done
  printf "exit"
}

cmd_menu() {
  require_root
  require_systemd
  detect_state
  if [[ "$IS_PANEL" -eq 0 ]]; then
    cmd_install
    return 0
  fi

  while true; do
    local act
    act="$(menu_select_tui)"
    echo ""
    case "$act" in
      status) cmd_status ;;
      password) cmd_password ;;
      ssl_menu)
        local m
        m="$(prompt_value 'SSL mode (status|domain|ip|off)' 'status')"
        cmd_ssl "$m"
        ;;
      restart) cmd_service_ctl restart ;;
      start) cmd_service_ctl start ;;
      stop) cmd_service_ctl stop ;;
      logs) cmd_logs ;;
      local_node_menu)
        local ln_act
        ln_act="$(prompt_value 'Local node action (status|enable|disable)' 'status')"
        cmd_local_node "$ln_act"
        ;;
      ocserv_install) cmd_ocserv install ;;
      update) cmd_update ;;
      backup) cmd_backup ;;
      uninstall_menu) cmd_uninstall; break ;;
      exit) break ;;
    esac
    if [[ -t 0 ]]; then
      read -r -p "Press Enter to return to menu..." _ || true
    else
      break
    fi
  done
}

# ------------------------------------------------------------------------------
# Main Dispatcher
# ------------------------------------------------------------------------------
main() {
  local sub=""
  if (( $# == 0 )); then
    if [[ ! -x "$BIN" ]]; then
      sub="install"
    else
      sub="menu"
    fi
  else
    case "$1" in
      help|-h|--help|version|-v|--version|menu|install|panel|status|info|update|upgrade|password|passwd|license|ssl|local-node|openvpn|ocserv|logs|backup|start|stop|restart|uninstall|node|--node|--panel-ip)
        sub="$1"
        shift
        ;;
      -*)
        sub="install"
        ;;
      *)
        sub="$1"
        shift
        ;;
    esac
  fi

  case "$sub" in
    help|-h|--help) cmd_help ;;
    version|-v|--version) cmd_version ;;
    menu) cmd_menu "$@" ;;
    install|panel) cmd_install "$@" ;;
    status) cmd_status "$@" ;;
    info) cmd_info "$@" ;;
    update|upgrade) cmd_update "$@" ;;
    password|passwd) cmd_password "$@" ;;
    license) cmd_info "$@" ;;
    ssl) cmd_ssl "$@" ;;
    local-node|openvpn) cmd_local_node "$@" ;;
    ocserv) cmd_ocserv "$@" ;;
    logs) cmd_logs "$@" ;;
    backup) cmd_backup "$@" ;;
    start|stop|restart) cmd_service_ctl "$sub" ;;
    uninstall) cmd_uninstall "$@" ;;
    node|--node|--panel-ip) cmd_node "$sub" "$@" ;;
    *)
      die "Unknown command: '$sub' (run '$0 --help' for usage)"
      ;;
  esac
}

main "$@"
