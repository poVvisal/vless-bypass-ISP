#!/usr/bin/env bash
# =============================================================================
#  setup-vless-ws.sh
#  VLESS + WebSocket + Port 80 + No-TLS (Xray-core)
#  Run as 'ubuntu' user. Prompts for Domain and Cloudflare Edge IP.
# =============================================================================

set -euo pipefail

# ---------- pretty output ----------------------------------------------------
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; CYAN='\033[0;36m'; NC='\033[0m'
info()  { echo -e "${CYAN}[*]${NC} $*"; }
ok()    { echo -e "${GREEN}[+]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
die()   { echo -e "${RED}[x]${NC} $*" >&2; exit 1; }

# ---------- sanity checks ----------------------------------------------------
if [[ $EUID -eq 0 ]]; then
  die "Do not run this script as root. Run it as the 'ubuntu' user: bash $0"
fi

if ! command -v sudo >/dev/null 2>&1; then
  die "sudo is required but not installed."
fi

if ! command -v apt-get >/dev/null 2>&1; then
  die "This script targets Debian/Ubuntu (apt-get not found)."
fi

# ---------- interactive prompts ---------------------------------------------
WS_PATH="${WS_PATH:-/vless}"
[[ "$WS_PATH" == /* ]] || WS_PATH="/$WS_PATH"

# Prompt for Domain
if [[ -z "${CF_DOMAIN:-}" ]]; then
  read -rp "Enter your Cloudflare Domain (e.g., vpn.example.com): " CF_DOMAIN
fi
[[ -n "$CF_DOMAIN" ]] || die "Domain cannot be empty."

# Prompt for Cloudflare Edge IP
if [[ -z "${CF_EDGE_IP:-}" ]]; then
  read -rp "Enter Cloudflare Edge IP [default: 104.16.125.32]: " CF_EDGE_IP
  CF_EDGE_IP="${CF_EDGE_IP:-104.16.125.32}"
fi

XRAY_CONFIG="/usr/local/etc/xray/config.json"
XRAY_SETTINGS="/usr/local/etc/xray/settings.env"
STATE_DIR="${HOME}/.vless-config"
mkdir -p "$STATE_DIR"

# Save choices for future reference
{
  printf 'CF_DOMAIN=%q\n' "$CF_DOMAIN"
  printf 'CF_EDGE_IP=%q\n' "$CF_EDGE_IP"
  printf 'WS_PATH=%q\n' "$WS_PATH"
} > "$STATE_DIR/settings.env"

# ---------- 1. install prerequisites ----------------------------------------
info "Installing prerequisites (requires sudo)..."
sudo apt-get update -y -qq
sudo apt-get install -y -qq curl ca-certificates uuid-runtime lsof jq qrencode >/dev/null
ok "Prerequisites installed."

# ---------- 2. install Xray-core (idempotent) -------------------------------
if command -v xray >/dev/null 2>&1 && systemctl list-unit-files | grep -q '^xray.service'; then
  ok "Xray-core already installed: $(xray -version | head -n1)"
else
  info "Installing Xray-core via official installer (requires sudo)..."
  sudo bash -c "$(curl -Ls https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
  ok "Xray-core installed: $(xray -version | head -n1)"
fi

# ---------- 3. Generate initial UUID ----------------------------------------
UUID="$(uuidgen)"
echo "$UUID" > "$STATE_DIR/current_uuid.txt"
ok "Generated primary UUID: $UUID"

# ---------- 4. free port 80 if something else is listening ------------------
if sudo lsof -i :80 -sTCP:LISTEN -n -P >/dev/null 2>&1; then
  warn "Something is already listening on port 80:"
  sudo lsof -i :80 -sTCP:LISTEN -n -P || true
  warn "Stop it first (nginx/apache/caddy) or this setup will fail."
  read -rp "Continue anyway? [y/N] " ans
  [[ "$ans" =~ ^[Yy]$ ]] || die "Aborted by user."
fi

# ---------- 5. write Xray config --------------------------------------------
info "Writing Xray config to $XRAY_CONFIG (requires sudo)..."
sudo install -d -m 755 /usr/local/etc/xray

sudo tee "$XRAY_CONFIG" > /dev/null <<EOF
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": 80,
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${UUID}",
            "flow": ""
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": {
          "path": "${WS_PATH}"
        }
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom"
    }
  ]
}
EOF
sudo chmod 644 "$XRAY_CONFIG"
sudo install -m 644 "$STATE_DIR/settings.env" "$XRAY_SETTINGS"
ok "Config written."

# ---------- 6. validate config ----------------------------------------------
info "Validating config..."
if ! sudo xray -test -config "$XRAY_CONFIG" >/dev/null 2>&1; then
  sudo xray -test -config "$XRAY_CONFIG" || true
  die "Xray config validation failed."
fi
ok "Config is valid."

# ---------- 7. start + enable service ---------------------------------------
info "Restarting Xray service (requires sudo)..."
sudo systemctl enable xray >/dev/null 2>&1
sudo systemctl restart xray
sleep 1

if ! systemctl is-active --quiet xray; then
  sudo journalctl -u xray -n 40 --no-pager || true
  die "Xray failed to start."
fi
ok "Xray is running."

# ---------- 7b. install vless-add-user helper --------------------------------
ADD_USER_BIN="/usr/local/bin/vless-add-user"
ADD_USER_URL="${ADD_USER_URL:-https://raw.githubusercontent.com/poVvisal/vless-bypass-ISP/main/add-user.sh}"
SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
fi

if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/add-user.sh" ]]; then
  sudo install -m 755 "$SCRIPT_DIR/add-user.sh" "$ADD_USER_BIN"
  ok "Installed helper command: $ADD_USER_BIN"
else
  TMP_ADD_USER="$(mktemp)"
  if curl -fsSL "$ADD_USER_URL" -o "$TMP_ADD_USER"; then
    sudo install -m 755 "$TMP_ADD_USER" "$ADD_USER_BIN"
    ok "Installed helper command: $ADD_USER_BIN"
  else
    warn "Could not download add-user.sh from $ADD_USER_URL (skipping $ADD_USER_BIN install)."
  fi
  rm -f "$TMP_ADD_USER"
fi

# ---------- 8. summary ------------------------------------------------------
PUBIP="$(curl -s --max-time 5 https://api.ipify.org || echo "YOUR_VPS_IP")"

# URL uses the CF_EDGE_IP for the address, and CF_DOMAIN for the host/SNI
VLESS_URL="vless://${UUID}@${CF_EDGE_IP}:80?encryption=none&type=ws&host=${CF_DOMAIN}&path=$(printf '%s' "$WS_PATH" | jq -sRr @uri)#AWS-VLESS-NoTLS-WS"

echo
echo "=============================================================="
echo -e "${GREEN} VLESS No-TLS over WebSocket — Setup Complete${NC}"
echo "=============================================================="
echo " Origin public IP : ${PUBIP}"
echo " Listening port   : 80 (no TLS)"
echo " WebSocket path   : ${WS_PATH}"
echo " Primary UUID     : ${UUID}"
echo
echo "------------------------- CLIENT -----------------------------"
echo " Address  : ${CF_EDGE_IP}  (Cloudflare Edge IP)"
echo " Port     : 80"
echo " Protocol : VLESS"
echo " UUID     : ${UUID}"
echo " Network  : ws"
echo " Path     : ${WS_PATH}"
echo " Host/SNI : ${CF_DOMAIN}"
echo " TLS      : none / off"
echo
echo " Import URL:"
echo -e "${YELLOW}${VLESS_URL}${NC}"
echo
if command -v qrencode >/dev/null 2>&1; then
  echo " QR Code:"
  qrencode -t ANSIUTF8 "$VLESS_URL"
  echo
fi
echo "------------------------- NEXT STEPS -------------------------"
echo " 1. Make sure Cloudflare SSL is set to 'Flexible'."
echo " 2. Make sure AWS Security Group allows TCP port 80."
echo " 3. To add more users, run: vless-add-user [label] (or see README.md)."
echo
echo " Config file saved to: ${XRAY_CONFIG}"
echo " Settings saved to   : ${XRAY_SETTINGS}"
echo "=============================================================="
