#!/usr/bin/env bash
# =============================================================================
#  uninstall.sh
#  Completely removes Xray-core, VLESS configs, saved state, and helper scripts
#  installed by setup.sh.
#
#  Usage:
#    bash uninstall.sh [--yes]
# =============================================================================

set -euo pipefail

# ---------- pretty output ----------------------------------------------------
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; CYAN='\033[0;36m'; NC='\033[0m'
info()  { echo -e "${CYAN}[*]${NC} $*"; }
ok()    { echo -e "${GREEN}[+]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
die()   { echo -e "${RED}[x]${NC} $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: $(basename "$0") [-y|--yes]

Completely removes Xray-core, /usr/local/etc/xray (config.json & settings.env),
/usr/local/bin/vless-add-user, and ~/.vless-config state files.

Options:
  -y, --yes   Skip the confirmation prompt.
  -h, --help  Show this help message.
EOF
}

# ---------- parse arguments --------------------------------------------------
AUTO_YES=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes)
      AUTO_YES=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (use --help for usage)"
      ;;
  esac
done

# ---------- privileges -------------------------------------------------------
SUDO=""
if [[ $EUID -ne 0 ]]; then
  if ! command -v sudo >/dev/null 2>&1; then
    die "sudo is required when not running as root."
  fi
  SUDO="sudo"
fi

# ---------- confirmation -----------------------------------------------------
echo
echo "=============================================================="
echo -e "${YELLOW} VLESS + Xray-core Uninstaller${NC}"
echo "=============================================================="
echo " This will stop and remove:"
echo "   - Xray-core service, binary, logs, and /usr/local/etc/xray"
echo "   - Helper command: /usr/local/bin/vless-add-user"
echo "   - Saved state directory: ~/.vless-config"
echo
echo " Shared apt packages (curl, jq, lsof, uuid-runtime, qrencode)"
echo " will NOT be removed."
echo "=============================================================="
echo

if [[ "$AUTO_YES" != true ]]; then
  if [[ -t 0 ]]; then
    read -rp "Proceed with uninstall? [y/N] " ans || die "Uninstall aborted by user."
    [[ "$ans" =~ ^[Yy]$ ]] || die "Uninstall aborted by user."
  else
    die "Non-interactive shell detected. Re-run with --yes to confirm uninstall."
  fi
fi

# ---------- 1. stop & disable Xray service -----------------------------------
if command -v systemctl >/dev/null 2>&1; then
  if systemctl is-active --quiet xray 2>/dev/null; then
    info "Stopping Xray service..."
    $SUDO systemctl stop xray
  fi
  if systemctl is-enabled --quiet xray 2>/dev/null; then
    info "Disabling Xray service..."
    $SUDO systemctl disable xray >/dev/null 2>&1 || true
  fi
fi

# ---------- 2. remove Xray-core ----------------------------------------------
XRAY_REMOVED_VIA_INSTALLER=false
if command -v curl >/dev/null 2>&1; then
  info "Attempting uninstall via official Xray installer..."
  TMP_INSTALLER="$(mktemp)"
  trap 'rm -f "$TMP_INSTALLER"' EXIT
  if curl -fsSL --max-time 15 "https://github.com/XTLS/Xray-install/raw/main/install-release.sh" -o "$TMP_INSTALLER"; then
    if $SUDO bash "$TMP_INSTALLER" remove --purge; then
      XRAY_REMOVED_VIA_INSTALLER=true
      ok "Xray-core removed via official installer."
    else
      warn "Official installer returned an error; continuing with manual cleanup."
    fi
  else
    warn "Could not download official Xray installer; continuing with manual cleanup."
  fi
fi

# Fallback / thorough cleanup for any remaining Xray files
info "Cleaning up Xray files and systemd units..."
$SUDO rm -rf \
  /usr/local/bin/xray \
  /usr/local/share/xray \
  /usr/local/etc/xray \
  /var/log/xray \
  /etc/systemd/system/xray.service \
  /etc/systemd/system/xray@.service \
  /etc/systemd/system/xray.service.d \
  /etc/systemd/system/xray@.service.d

if command -v systemctl >/dev/null 2>&1; then
  $SUDO systemctl daemon-reload || true
  $SUDO systemctl reset-failed xray 2>/dev/null || true
fi

if [[ "$XRAY_REMOVED_VIA_INSTALLER" != true ]]; then
  ok "Xray-core files and service removed."
fi

# ---------- 3. remove helper command -----------------------------------------
if [[ -e /usr/local/bin/vless-add-user || -L /usr/local/bin/vless-add-user ]]; then
  info "Removing /usr/local/bin/vless-add-user..."
  $SUDO rm -f /usr/local/bin/vless-add-user
  ok "Removed /usr/local/bin/vless-add-user."
fi

# ---------- 4. remove saved state directories --------------------------------
STATE_DIRS=("${HOME}/.vless-config")
if [[ -n "${SUDO_USER:-}" ]]; then
  SUDO_HOME="$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)"
  if [[ -n "$SUDO_HOME" ]]; then
    STATE_DIRS+=("${SUDO_HOME}/.vless-config")
  fi
fi
STATE_DIRS+=("/home/ubuntu/.vless-config")

for dir in "${STATE_DIRS[@]}"; do
  if [[ -d "$dir" ]]; then
    info "Removing state directory: $dir"
    $SUDO rm -rf "$dir"
    ok "Removed $dir."
  fi
done

# ---------- 5. summary -------------------------------------------------------
echo
echo "=============================================================="
echo -e "${GREEN} VLESS + Xray-core Uninstall Complete${NC}"
echo "=============================================================="
echo " Removed:"
echo "   - Xray-core service, binary, configs, and logs"
echo "   - /usr/local/bin/vless-add-user"
echo "   - .vless-config state directory"
echo
echo " Note: Remember to remove the Cloudflare DNS record and close"
echo "       AWS Security Group port 80 if you no longer need them."
echo "=============================================================="
