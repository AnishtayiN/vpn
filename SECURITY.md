# Security

Report vulnerabilities privately through this repository's GitHub Security
Advisories.

VoidrauVPN launches its tunnel core as a local SOCKS5 process and, in device-VPN
mode, routes a TUN adapter through that proxy. The SOCKS listener is
`127.0.0.1:1819` unless LAN sharing is enabled — never expose it on an untrusted
network.

Release artifacts should be verified against `SHA256SUMS.txt` on the GitHub
Release.

## Licence gate (client)

The licence key and the cached server verdict (plan, expiry, last check,
session) are stored in platform secure storage, not plaintext preferences.
The last server time seen is kept as a watermark: a local clock rolled
back behind it fails closed until the next successful server check.
Residual risk, stated honestly: a patched/rebuilt binary can ignore the
gate entirely — no client-side check can prevent that. The server remains
the authority; revocation and expiry are enforced there on every check.

## Data flows (what leaves the device, and where)

- **Licence check** (on activation and periodically while licensed): the
  licence key plus a stable random device ID, device name, platform, OS
  version and app version are sent over HTTPS to the licence Worker
  (a `workers.dev` subdomain; moving to a custom domain is planned). This
  is how sessions/device limits and revocation work. No traffic content,
  browsing history or tunnel payload is sent there.
- **Cloudflare setup wizard**: if you deploy your own VLESS Worker, your
  Cloudflare API token is used only against `api.cloudflare.com`, is stored
  only in platform secure storage, and is wiped when you remove the Worker
  account. The wizard asks for a minimal-scope token (Workers Scripts edit);
  never paste a global API key into it.
- **Exit-IP probes**: after connecting, the exit IP/country is looked up
  *through the tunnel* via Cloudflare's trace endpoint, with `ipapi.co` as
  an HTTPS fallback. Those services see the tunnel exit IP, not your real
  IP, as long as the tunnel is up; probes only trust TLS answers.
- **Updates**: the app checks GitHub Releases for a newer version. Release
  artifacts are verified against `SHA256SUMS.txt` from the same release —
  that is trust-on-first-use in GitHub + the release pipeline, not an
  independent signature. The Android updater additionally pins the APK
  signing certificate. Signing releases with an offline key is future work.

## Kill-switch guarantees per platform

- **Android**: with the kill switch on, the TUN stays up in blocking mode
  while the core restarts and after a fatal core failure, until you stop
  the VPN. IPv6 is always captured (`::/0`) and forwarded or dropped, never
  leaked around the tunnel. For the strongest guarantee also enable
  Android's system always-on VPN + "block connections without VPN".
- **Windows**: the firewall block is engaged before connect and only
  released after egress through the tunnel is verified; per-profile
  firewall policy is snapshotted and restored.
- **iOS**: the packet tunnel captures IPv4+IPv6; on repeated in-tunnel
  probe failure the tunnel reports failure instead of silently passing
  traffic.

## Secrets in this repo

No tokens, keys or personal ids are committed. `cloudflare/wrangler.toml`
(real KV namespace id) is git-ignored; only `wrangler.toml.example` with
placeholders is tracked. Worker secrets (`BOT_TOKEN`, `ADMIN_ID`,
`WEBHOOK_SECRET`) live in Cloudflare secret storage. If a secret is ever
pasted into chat/an issue, rotate it immediately (BotFather `/revoke` for
the bot token; re-register the webhook after rotating `WEBHOOK_SECRET`).
