#!/usr/bin/env bash
# Setup Xray VLESS Reality server on a fresh Debian/Ubuntu VPS
#
# Usage:
#   export SERVER_DOMAIN=habr.com   # donor domain (must support TLS 1.3)
#   export SERVER_PORT=443
#   export SKIP_DONOR_CHECK=1       # optional: bypass donor preflight (not recommended)
#   bash setup-server.sh
#
# Preflight checks the donor domain before installing anything: DNS resolves,
# not behind a CDN (cf-ray/akamai/fastly headers), TLS 1.3 negotiates, cert
# CN matches. Fails closed with a clear error if the domain is unsuitable.
#
# Run on the VPS as root via:
#   bash <(curl -fsSL https://raw.githubusercontent.com/...)
# or copy and run directly.
#
# NOTE: If you prefer a web UI, use MHSanaei/3x-ui instead —
#       it wraps Xray with a panel and manages clients via SQLite.
#       This script targets raw Xray (direct config.json management).

set -euo pipefail

XRAY_VERSION="25.3.6"
SERVER_DOMAIN="${SERVER_DOMAIN:-habr.com}"
SERVER_PORT="${SERVER_PORT:-443}"
REALITY_FINGERPRINT="${REALITY_FINGERPRINT:-firefox}"
XRAY_DIR="/etc/xray"
LOG_DIR="/var/log/xray"

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }
warn() { echo "WARN: $*" >&2; }

[[ $EUID -eq 0 ]] || die "Run as root"
command -v curl &>/dev/null || apt-get install -y curl
command -v jq   &>/dev/null || apt-get install -y jq

# ── Preflight: is this domain usable as a Reality donor? ──────────────────────
#
# Reality needs a real origin server (not a CDN edge) that speaks TLS 1.3
# and hands back a valid cert for this exact SNI. Fails closed unless
# SKIP_DONOR_CHECK=1.

preflight_check_donor() {
    local d="$1" fail=0

    info "Preflight: checking donor domain ${d}"

    # DNS must resolve
    local ip
    ip=$(dig +short "$d" A 2>/dev/null | tail -1)
    if [[ -z "$ip" ]]; then
        warn "DNS does not resolve for ${d} (NXDOMAIN or no A record)"
        fail=1
    else
        info "  DNS -> ${ip}"
    fi

    # CDN fingerprint in HTTP headers
    local headers
    headers=$(curl -sI --max-time 8 "https://${d}" 2>/dev/null || true)
    if echo "$headers" | grep -qiE "cf-ray|x-amz-cf-id|x-served-by|x-cache:|akamai|fastly|via:.*varnish"; then
        warn "Response headers look like a CDN edge (cf-ray/x-served-by/akamai/fastly/...) — bad donor"
        fail=1
    fi
    local server_hdr
    server_hdr=$(echo "$headers" | grep -i "^server:" || true)
    [[ -n "$server_hdr" ]] && info "  ${server_hdr}"

    # TLS 1.3 support + cert matches SNI
    local tls_out
    tls_out=$(echo | openssl s_client -connect "${d}:443" -tls1_3 -servername "$d" 2>&1 || true)
    if ! echo "$tls_out" | grep -qiE "Protocol.*TLSv1\.3|New, *TLSv1\.3"; then
        warn "${d} does not negotiate TLS 1.3 on port 443 — required for Reality"
        fail=1
    else
        info "  TLS 1.3: OK"
    fi
    if ! echo "$tls_out" | grep -qi "subject=.*CN.*${d}"; then
        warn "Certificate CN/SAN does not clearly match ${d} (may still be fine if SAN-only) — verify manually"
    fi

    if [[ $fail -eq 1 ]]; then
        die "Donor domain ${d} failed preflight checks. Pick another domain, or set SKIP_DONOR_CHECK=1 to bypass (not recommended)."
    fi
    info "Preflight passed: ${d} looks like a valid Reality donor"
}

command -v dig     &>/dev/null || apt-get install -y dnsutils
if [[ "${SKIP_DONOR_CHECK:-0}" != "1" ]]; then
    preflight_check_donor "$SERVER_DOMAIN"
else
    warn "SKIP_DONOR_CHECK=1 — skipping donor preflight checks"
fi

# ── Install Xray ──────────────────────────────────────────────────────────────

info "Installing Xray ${XRAY_VERSION}"
# Installer pinned to a commit SHA: the Xray version is pinned above, so pin the
# install logic too — raw/main is a moving target in the same trust chain.
XRAY_INSTALL_REF="e741a4f56d368afbb9e5be3361b40c4552d3710d"
bash <(curl -fsSL "https://github.com/XTLS/Xray-install/raw/${XRAY_INSTALL_REF}/install-release.sh") \
    install --version "${XRAY_VERSION}" 2>&1 | tail -5

# The installer's systemd unit (and any drop-in it creates) is the source of
# truth for where xray actually reads its config from — this has changed
# across installer versions (e.g. /etc/xray/config.json vs
# /usr/local/etc/xray/config.json), so don't assume, ask systemd.
CONFIG_PATH=$(systemctl cat xray 2>/dev/null | grep -oP '(?<=-config )\S+' | tail -1)
[[ -n "$CONFIG_PATH" ]] || CONFIG_PATH="${XRAY_DIR}/config.json"
XRAY_DIR=$(dirname "$CONFIG_PATH")
info "Xray config path (from systemd unit): ${CONFIG_PATH}"

mkdir -p "$XRAY_DIR" "$LOG_DIR"

# ── Generate Reality keypair ──────────────────────────────────────────────────

info "Generating Reality keypair"
KEYPAIR=$(xray x25519)
PRIVATE_KEY=$(echo "$KEYPAIR" | awk '/Private key/{print $3}')
PUBLIC_KEY=$(echo "$KEYPAIR"  | awk '/Public key/{print $3}')
SHORT_ID=$(openssl rand -hex 4)
CLIENT_UUID=$(cat /proc/sys/kernel/random/uuid)

info "Public key:  $PUBLIC_KEY"
info "Short ID:    $SHORT_ID"
info "Client UUID: $CLIENT_UUID"

# ── Write config ──────────────────────────────────────────────────────────────

info "Writing ${CONFIG_PATH} (donor: ${SERVER_DOMAIN})"
cat > "$CONFIG_PATH" <<EOF
{
  "log": {
    "access": "${LOG_DIR}/access.log",
    "error": "${LOG_DIR}/error.log",
    "loglevel": "warning"
  },
  "inbounds": [{
    "listen": "0.0.0.0",
    "port": ${SERVER_PORT},
    "protocol": "vless",
    "settings": {
      "clients": [
        {"id": "${CLIENT_UUID}", "flow": "xtls-rprx-vision", "email": "client1"}
      ],
      "decryption": "none"
    },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "dest": "${SERVER_DOMAIN}:443",
        "serverNames": ["${SERVER_DOMAIN}"],
        "privateKey": "${PRIVATE_KEY}",
        "shortIds": ["${SHORT_ID}"]
      }
    }
  }],
  "outbounds": [{"protocol": "freedom", "settings": {"domainStrategy": "UseIPv4"}}]
}
EOF

# ── Enable and start ──────────────────────────────────────────────────────────

info "Starting xray.service"
systemctl enable --now xray
systemctl restart xray
sleep 2
systemctl is-active xray || { journalctl -u xray -n 20; die "Xray failed to start"; }

# ── Print client config ───────────────────────────────────────────────────────

SERVER_IP=$(curl -s --max-time 5 ifconfig.me || hostname -I | awk '{print $1}')

echo ""
echo "══════════════════════════════════════════════════════"
echo "  Xray Reality server ready"
echo "══════════════════════════════════════════════════════"
echo "  Server:     ${SERVER_IP}:${SERVER_PORT}"
echo "  UUID:       ${CLIENT_UUID}"
echo "  Public key: ${PUBLIC_KEY}"
echo "  Short ID:   ${SHORT_ID}"
echo "  SNI/Donor:  ${SERVER_DOMAIN}"
echo "  Flow:       xtls-rprx-vision"
echo "══════════════════════════════════════════════════════"
echo ""
echo "sing-box client snippet:"
cat <<SNIPPET
{
  "type": "vless",
  "server": "${SERVER_IP}",
  "server_port": ${SERVER_PORT},
  "uuid": "${CLIENT_UUID}",
  "flow": "xtls-rprx-vision",
  "tls": {
    "enabled": true,
    "server_name": "${SERVER_DOMAIN}",
    "utls": {"enabled": true, "fingerprint": "${REALITY_FINGERPRINT}"},
    "reality": {
      "enabled": true,
      "public_key": "${PUBLIC_KEY}",
      "short_id": "${SHORT_ID}"
    }
  }
}
SNIPPET

echo ""
echo "Add more clients:"
echo "  jq '.inbounds[0].settings.clients += [{\"id\":\"NEW_UUID\",\"flow\":\"xtls-rprx-vision\",\"email\":\"client2\"}]' \\"
echo "    ${CONFIG_PATH} | sponge ${CONFIG_PATH} && systemctl restart xray"
