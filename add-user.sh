#!/usr/bin/env bash
# =============================================================================
#  add-user.sh (installed as /usr/local/bin/vless-add-user)
#  Adds a new VLESS client UUID to Xray-core and prints the full vless:// link
#  and terminal QR code.
#
#  Usage:
#    vless-add-user [label]
#    CF_EDGE_IP=172.64.151.167 vless-add-user alice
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
Usage: $(basename "$0") [label]

Generate a new VLESS UUID, add it to Xray-core, restart Xray, and display the
full vless:// import link (plus a QR code if qrencode is installed).

Arguments:
  label          Optional user label (e.g., alice). Stored as "email" in Xray
                 config and appended to the link remark (#AWS-VLESS-NoTLS-WS-<label>).

Environment overrides:
  CF_DOMAIN      Override the Cloudflare domain / WebSocket Host header.
  CF_EDGE_IP     Override the Cloudflare Edge IP used in the link.
  WS_PATH        Override the WebSocket path.
EOF
}

# ---------- parse arguments --------------------------------------------------
USER_LABEL=""
if [[ $# -gt 0 ]]; then
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      die "Unknown option: $1 (use --help for usage)"
      ;;
    *)
      USER_LABEL="$1"
      ;;
  esac
fi

if [[ $# -gt 1 ]]; then
  die "Too many arguments. Usage: $(basename "$0") [label]"
fi

# Preserve any explicit environment overrides before loading settings.env
OVERRIDE_CF_DOMAIN="${CF_DOMAIN:-}"
OVERRIDE_CF_EDGE_IP="${CF_EDGE_IP:-}"
OVERRIDE_WS_PATH="${WS_PATH:-}"

# ---------- privileges & prerequisites ---------------------------------------
SUDO=""
if [[ $EUID -ne 0 ]]; then
  if ! command -v sudo >/dev/null 2>&1; then
    die "sudo is required when not running as root."
  fi
  SUDO="sudo"
fi

for cmd in jq uuidgen xray systemctl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    die "Required command '$cmd' not found. Install prerequisites first (e.g., sudo apt-get install -y jq uuid-runtime)."
  fi
done

XRAY_CONFIG="/usr/local/etc/xray/config.json"
if [[ ! -f "$XRAY_CONFIG" ]]; then
  die "Xray config not found at $XRAY_CONFIG. Run setup.sh first."
fi

# ---------- load saved settings ----------------------------------------------
SETTINGS_CANDIDATES=(
  "/usr/local/etc/xray/settings.env"
  "${HOME}/.vless-config/settings.env"
)
if [[ -n "${SUDO_USER:-}" ]]; then
  SUDO_HOME="$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)"
  if [[ -n "$SUDO_HOME" ]]; then
    SETTINGS_CANDIDATES+=("${SUDO_HOME}/.vless-config/settings.env")
  fi
fi
SETTINGS_CANDIDATES+=("/home/ubuntu/.vless-config/settings.env")

for candidate in "${SETTINGS_CANDIDATES[@]}"; do
  if [[ -r "$candidate" ]]; then
    # shellcheck disable=SC1090
    source "$candidate"
    break
  fi
done

# Re-apply explicit environment overrides if provided
if [[ -n "$OVERRIDE_CF_DOMAIN" ]]; then CF_DOMAIN="$OVERRIDE_CF_DOMAIN"; fi
if [[ -n "$OVERRIDE_CF_EDGE_IP" ]]; then CF_EDGE_IP="$OVERRIDE_CF_EDGE_IP"; fi
if [[ -n "$OVERRIDE_WS_PATH" ]]; then WS_PATH="$OVERRIDE_WS_PATH"; fi

# Fall back to reading WS_PATH from Xray config if missing
if [[ -z "${WS_PATH:-}" ]]; then
  WS_PATH="$($SUDO jq -r '.inbounds[0].streamSettings.wsSettings.path // "/vless"' "$XRAY_CONFIG")"
fi
[[ "$WS_PATH" == /* ]] || WS_PATH="/$WS_PATH"

# Prompt only if CF_DOMAIN or CF_EDGE_IP could not be resolved
if [[ -z "${CF_DOMAIN:-}" ]]; then
  if [[ -t 0 ]]; then
    read -rp "Enter your Cloudflare Domain (e.g., vpn.example.com): " CF_DOMAIN
  fi
fi
[[ -n "${CF_DOMAIN:-}" ]] || die "CF_DOMAIN is not set. Pass CF_DOMAIN=... or run setup.sh first."

if [[ -z "${CF_EDGE_IP:-}" ]]; then
  if [[ -t 0 ]]; then
    read -rp "Enter Cloudflare Edge IP [default: 104.16.125.32]: " CF_EDGE_IP
  fi
  CF_EDGE_IP="${CF_EDGE_IP:-104.16.125.32}"
fi

# ---------- check duplicate label --------------------------------------------
if [[ -n "$USER_LABEL" ]]; then
  if $SUDO jq -e --arg label "$USER_LABEL" '.inbounds[0].settings.clients[] | select(.email == $label)' "$XRAY_CONFIG" >/dev/null 2>&1; then
    die "A user with label '$USER_LABEL' already exists in $XRAY_CONFIG. Choose a different label."
  fi
fi

# ---------- generate UUID & update config ------------------------------------
NEW_UUID="$(uuidgen)"
TMP_CONFIG="$(mktemp)"
trap 'rm -f "$TMP_CONFIG"' EXIT

if [[ -n "$USER_LABEL" ]]; then
  $SUDO jq --arg id "$NEW_UUID" --arg email "$USER_LABEL" \
    '.inbounds[0].settings.clients += [{"id": $id, "flow": "", "email": $email}]' \
    "$XRAY_CONFIG" > "$TMP_CONFIG"
  REMARK="AWS-VLESS-NoTLS-WS-${USER_LABEL}"
else
  $SUDO jq --arg id "$NEW_UUID" \
    '.inbounds[0].settings.clients += [{"id": $id, "flow": ""}]' \
    "$XRAY_CONFIG" > "$TMP_CONFIG"
  REMARK="AWS-VLESS-NoTLS-WS"
fi

info "Validating updated Xray config..."
if ! $SUDO xray -test -config "$TMP_CONFIG" >/dev/null 2>&1; then
  $SUDO xray -test -config "$TMP_CONFIG" || true
  die "Updated Xray config failed validation. Existing config was NOT modified."
fi

$SUDO install -m 644 "$TMP_CONFIG" "$XRAY_CONFIG"
ok "Added UUID to $XRAY_CONFIG."

info "Restarting Xray service..."
$SUDO systemctl restart xray
sleep 1

if ! systemctl is-active --quiet xray; then
  $SUDO journalctl -u xray -n 40 --no-pager || true
  die "Xray failed to restart."
fi
ok "Xray is running."

# ---------- build full vless:// link & display -------------------------------
ENCODED_PATH="$(printf '%s' "$WS_PATH" | jq -sRr @uri)"
ENCODED_REMARK="$(printf '%s' "$REMARK" | jq -sRr @uri)"
VLESS_URL="vless://${NEW_UUID}@${CF_EDGE_IP}:80?encryption=none&type=ws&host=${CF_DOMAIN}&path=${ENCODED_PATH}#${ENCODED_REMARK}"

echo
echo "=============================================================="
echo -e "${GREEN} New VLESS User Added${NC}"
echo "=============================================================="
if [[ -n "$USER_LABEL" ]]; then
  echo " Label    : ${USER_LABEL}"
fi
echo " UUID     : ${NEW_UUID}"
echo " Address  : ${CF_EDGE_IP} (Cloudflare Edge IP)"
echo " Port     : 80"
echo " Host     : ${CF_DOMAIN}"
echo " Path     : ${WS_PATH}"
echo
echo " Import URL:"
echo -e "${YELLOW}${VLESS_URL}${NC}"
echo

if command -v qrencode >/dev/null 2>&1; then
  echo " QR Code:"
  qrencode -t ANSIUTF8 "$VLESS_URL"
  echo
else
  warn "Install 'qrencode' (sudo apt-get install -y qrencode) to display a QR code."
  echo
fi
echo "=============================================================="
