# vless-bypass-ISP# 🚀 VLESS No-TLS over WebSocket (AWS + Cloudflare + Xray-core)

A lightweight, automated setup for deploying a **VLESS** proxy using **WebSocket** and **no TLS** on port 80. This guide uses AWS Free Tier, Cloudflare (Flexible SSL), and Xray-core, disguising traffic as standard CDN requests.

> ⚠️ **Educational Purpose Only:** This lab demonstrates CDN WebSocket proxying. No TLS encryption is used between the client, Cloudflare, or the origin server—all traffic travels over plaintext HTTP/WebSocket on port 80.

---

## 🏗️ Architecture

```text
[Client] ---(HTTP/WS Port 80)---> [Cloudflare Edge] ---(HTTP/WS Port 80)---> [AWS EC2 Origin]
```

1. The client connects to your proxied domain or a Cloudflare Edge IP on port 80.
2. Cloudflare proxies the WebSocket request and forwards it to your AWS instance over HTTP (port 80).
3. Xray-core accepts the incoming WebSocket connection on port 80.

---

## 📋 Prerequisites

1. **AWS EC2 Instance:** Ubuntu 20.04+ (Free Tier is fine).
2. **AWS Security Group:** Allow **Inbound TCP Port 80** from `0.0.0.0/0` (and TCP Port 22 from your IP for SSH).
3. **Domain Name:** Managed by Cloudflare.
4. **Cloudflare Settings:**
   - Add an **A Record** (e.g., `vpn.yourdomain.com`) pointing to your AWS EC2 public IP with Proxy set to **ON (Orange Cloud)**.
   - Go to **SSL/TLS > Overview** and set the encryption mode to **Flexible**.
   - Go to **SSL/TLS > Edge Certificates** and ensure **Always Use HTTPS** is **OFF** (otherwise Cloudflare redirects port 80 traffic to port 443).
   - Go to **Network** and ensure **WebSockets** is **ON**.

---

## 🛠️ Quick Start Setup

SSH into your AWS instance as the `ubuntu` user:

```bash
ssh -i "your-key.pem" ubuntu@your-aws-ip
```

Create and run the setup script:

```bash
# Create the script file
nano setup-vless-ws.sh
# (Paste the script contents here, then save and exit)

# Make it executable
chmod +x setup-vless-ws.sh

# Run as root (prompts for your domain and Cloudflare Edge IP)
sudo ./setup-vless-ws.sh
```

The script automatically installs Xray-core, configures port 80, generates a UUID, and outputs a ready-to-import `vless://` URL.

---

## Installation

Run the setup script:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/poVvisal/vless-bypass-ISP/main/setup.sh)
```

If root privileges are required:

```bash
sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/poVvisal/vless-bypass-ISP/main/setup.sh)"
```

Or download and run with `sudo`:

```bash
curl -fsSL https://raw.githubusercontent.com/poVvisal/vless-bypass-ISP/main/setup.sh -o /tmp/vless-setup.sh
sudo bash /tmp/vless-setup.sh
```

> Note: Do not wrap the URL in Markdown link syntax inside code blocks. Use plain URLs in commands.

---

## 📱 Client Configuration

Import the generated `vless://` URL directly into apps such as **v2rayNG**, **NekoBox**, or **Streisand**, or enter the parameters manually:

| Setting | Value |
| :--- | :--- |
| **Address** | Cloudflare Edge IP (e.g., `104.16.125.32` or `172.64.151.167`) |
| **Port** | `80` |
| **Protocol** | `VLESS` |
| **UUID** | Your generated UUID |
| **Network** | `ws` (WebSocket) |
| **Path** | `/vless` (or your custom path) |
| **WebSocket Host** | `vpn.yourdomain.com` (leave SNI blank when TLS is off) |
| **TLS** | `None` / `off` |

---

## 👥 Managing Users (Adding / Removing)

Because this setup runs raw Xray-core without a web panel (such as Marzban), users are managed directly in `/usr/local/etc/xray/config.json` using `jq`.

> **Tip:** If `jq` or `uuidgen` is not installed on your server, install both first:
> ```bash
> sudo apt update && sudo apt install -y jq uuid-runtime
> ```

### Add a new user

Generate a new UUID, append it to the Xray configuration, and restart the service:

```bash
# 1. Generate a new UUID
NEW_UUID=$(uuidgen)
echo "New UUID: $NEW_UUID"

# 2. Add the new UUID to the Xray config
sudo jq --arg new_uuid "$NEW_UUID" '.inbounds[0].settings.clients += [{"id": $new_uuid, "flow": ""}]' /usr/local/etc/xray/config.json | sudo tee /usr/local/etc/xray/config.json.tmp > /dev/null && sudo mv /usr/local/etc/xray/config.json.tmp /usr/local/etc/xray/config.json

# 3. Restart Xray to apply changes
sudo systemctl restart xray
```

### View current users

List all active UUIDs currently authorized in Xray:

```bash
sudo jq -r '.inbounds[0].settings.clients[].id' /usr/local/etc/xray/config.json
```

### Remove a user

Delete a specific user by UUID with `jq` (safer than manual editing, which can introduce JSON syntax errors) and restart Xray:

```bash
# Replace <UUID_TO_REMOVE> with the target UUID
sudo jq --arg del_uuid "<UUID_TO_REMOVE>" 'del(.inbounds[0].settings.clients[] | select(.id == $del_uuid))' /usr/local/etc/xray/config.json | sudo tee /usr/local/etc/xray/config.json.tmp > /dev/null && sudo mv /usr/local/etc/xray/config.json.tmp /usr/local/etc/xray/config.json

sudo systemctl restart xray
```

*(Alternatively, edit `/usr/local/etc/xray/config.json` with `sudo nano`, remove the matching `{"id": "...", "flow": ""}` object without leaving a trailing comma, and run `sudo systemctl restart xray`.)*

---

## 🔍 Troubleshooting

| Issue | Cause & Fix |
| :--- | :--- |
| **Cloudflare 522 Connection Timed Out** | AWS Security Group is blocking Inbound TCP/80, the EC2 instance is stopped, or the DNS A Record IP is incorrect. |
| **Cloudflare 521 Web Server Is Down** | Port 80 is reachable, but Xray is not running or not listening on port 80. Restart Xray and check `lsof`. |
| **Cloudflare 502 Bad Gateway** | **WebSockets** is disabled in Cloudflare (**Network** tab), or Xray returned a malformed HTTP/WS response. |
| **301 Redirect / Connection Drops** | **Always Use HTTPS** is enabled in Cloudflare (**SSL/TLS > Edge Certificates**). Turn it **OFF** for port 80 WS. |
| **Connected, but no internet** | Cloudflare SSL/TLS mode is set to **Full** or **Full (Strict)**. Switch it to **Flexible**. |
| **404 Not Found** | Client WebSocket `path` does not match the server config (e.g., `/vless`). |
| **Handshake failed / Rejected** | UUID mismatch or missing `Host` header in the client configuration. |

### Diagnostic Commands

```bash
# Check if Xray is running
sudo systemctl status xray

# Verify Xray is listening on port 80
sudo lsof -i :80 -n -P

# View live Xray logs
sudo journalctl -u xray -f
```
