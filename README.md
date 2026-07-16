# sing-box-public

Xray VLESS Reality server setup and a matching sing-box client config generator.
Self-hosted encrypted proxy with TLS 1.3 fingerprint mimicry, for privacy.

## Layout

| File | Side | Purpose |
|------|------|---------|
| `setup-server.sh` | server | Install Xray (pinned), preflight the donor domain, generate the Reality keypair, write the config, start the service, print a client snippet. |
| `reality.json.tmpl` | client | sing-box outbound template (`${VAR}` placeholders). |
| `generate.sh` | client | Render `reality.json` from `.env` + the template. |
| `.env.example` | client | Client-side variables. Copy to `.env`. |

## Server setup

On a fresh Debian/Ubuntu VPS, as root. Review the script before running it:

```bash
SETUP_REF=v1.0.0
curl -fsSL "https://raw.githubusercontent.com/cyb3ralbert/sing-box-public/${SETUP_REF}/setup-server.sh" -o /tmp/setup-server.sh
sha256sum /tmp/setup-server.sh
less /tmp/setup-server.sh
SERVER_DOMAIN=habr.com bash /tmp/setup-server.sh
```

`SERVER_DOMAIN` is the Reality donor (must be a real origin on TLS 1.3, not a CDN
edge). The script preflights it — DNS resolves, no CDN headers, TLS 1.3
negotiates, cert matches — and fails closed unless `SKIP_DONOR_CHECK=1`.

The run prints the server IP, client UUID, public key, short ID, and a ready
sing-box snippet.

## Client config

```bash
cp .env.example .env    # fill REALITY_* from the server output
./generate.sh           # writes reality.json, copies to /etc/sing-box/
```

## Notes

- **Pin the version.** Consume `setup-server.sh` at a release tag or SHA, not
  `master`. Xray is pinned to `25.3.6` inside the script — newer releases (25.8.x+)
  have broken Reality client compat.
- **Fingerprint:** `firefox` (mobile) or `randomized` (desktop). `chrome` is broken
  with Xray 25.3.6+ — connects but passes no traffic.
- **IPv4 egress:** if the server has IPv6, Xray exits over IPv6 by default and some
  apps break. The config forces a `freedom` outbound with `domainStrategy: UseIPv4`.
- **Trust boundary:** the Reality private key is generated on the VPS, so the
  hosting provider is inside the trust boundary. Fine when the goal is privacy
  from third parties on the network; not adequate if the threat model includes
  the provider itself.
- **Port 443** mimics HTTPS and passes most firewalls.
