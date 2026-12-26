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
