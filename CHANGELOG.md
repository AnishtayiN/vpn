# CHANGELOG — VoidrauVPN

## v1.10.3: نمایش کشور خروجی / Exit country display

- آی‌پی و کشور خروجی دیگر به یک سرویس وابسته نیست: چند سرویس مستقل
  هم‌زمان از داخل تونل پرسیده می‌شوند و اولین پاسخ کامل روی کارت
  می‌نشیند؛ اگر Psiphon یا سرویس اول پاسخ را رد کند (مثلاً به‌خاطر
  شلوغی آی‌پی مشترک) کارت خالی نمی‌ماند.
- پاسخ‌های JSON سرویس‌های موقعیت‌یابی دیگر ناقص خوانده نمی‌شوند و
  دلیل هر پاسخ ناموفق در لاگ تشخیص ثبت می‌شود. تا وقتی کشور مشخص
  نشده، جست‌وجو زودتر تکرار می‌شود.
- The exit IP/country no longer depends on one service: several
  independent HTTPS endpoints are raced through the tunnel and the
  first complete answer fills the card, so a refused or rate-limited
  answer through a shared Psiphon egress no longer leaves it blank.
- Geo JSON answers are no longer read truncated, every failed
  endpoint's reason lands in the Diagnostics log, and the lookup
  retries sooner while the exit is still unknown.

## v1.10.2: کارت آمار زنده / Live stats dashboard

- کارت آمار اتصال (مدت اتصال، سرعت و مجموع آپلود/دانلود) دیگر منتظر
  پاسخ «آی‌پی خروجی» نمی‌ماند و از لحظهٔ وصل‌شدن موتور زنده است؛
  آی‌پی خروجی هر وقت رسید پر می‌شود.
- اگر پاسخ آی‌پی خروجی از راه Psiphon نرسد ولی ترافیک واقعاً رد
  شود، اتصال سالم دیگر قطع نمی‌شود و جست‌وجوی آی‌پی در پس‌زمینه
  ادامه پیدا می‌کند.
- The connected stats card (duration, rate, upload/download totals)
  no longer waits for the exit-IP lookup: it is live from the moment
  the engine connects, and the exit IP fills in when it arrives.
- A missing exit-IP answer through Psiphon no longer tears down a
  healthy tunnel when traffic is proven to flow; the lookup keeps
  retrying in the background.

## v1.10.1: هستهٔ Aether 2.5.0 / Aether core 2.5.0

- هستهٔ تونل برای اندروید ۱۰ به بالا و ویندوز به Aether v2.5.0 به‌روز شد
  (هش‌ها با SHA256SUMS رسمی سنجیده شد)؛ اندروید ۷ تا ۹ همان هستهٔ 2.3.0
  و APK قدیمی را نگه می‌دارد. revision مبدأ iOS هم به کامیت v2.5.0 رفت.
- اسکن و اتصال سریع‌تر، اتصال دوبارهٔ h2 روی خطای 400، شروع سریع gool و
  درست‌شدن Tor/Psiphon در اندرویدهای جدید و UDP با اشتراک LAN.
- تنظیمات تازه: دست‌دهی از راه Psiphon (فقط h3؛ آخرین تلاش اتصال هوشمند)،
  خروجی NAT64 برای gool (هلند/بریتانیا/فنلاند/آمریکا/خاموش)، بازکنندهٔ
  HTTP/3 (STUN/QUIC v2)، نام‌های SNI چندتایی برای MASQUE و Tor از پروکسی
  محلی SOCKS5 رمزدار (رمز فقط در فضای امن).
- امنیت: گواهی ورود Zero Trust و دانلود بریج‌ها بررسی می‌شود، آدرس
  گوش‌دادن نامعتبر پیش از اجرا با پیش‌فرض امن جایگزین و به کاربر گفته
  می‌شود، و پروکسی محلی مرده دیگر مستقیم نمی‌رود.
- Aether core updated to v2.5.0 for Android 10+ and Windows (digests
  verified against the official SHA256SUMS.txt); Android 7–9 keeps the
  v2.3.0 Legacy APK. iOS source revision moved to the v2.5.0 commit.
- Faster scan/connect, h2 reconnect on 400, gool fast start, Tor/Psiphon
  fixes on newer Android, LAN-share UDP fix.
- New settings: handshake-via Psiphon (h3 only, Smart Connect's last
  rung), gool NAT64 exit (NL/GB/FI/US/off), HTTP/3 opener (STUN/QUIC v2),
  multi-name MASQUE SNI, Tor through a local password SOCKS5 proxy
  (password in secure storage only).
- Certificate verification for Zero Trust sign-in and bridge downloads;
  invalid binds are sanitised with a localized warning; a dead upstream
  proxy fails closed instead of going direct.

## v1.10.0: امنیت و پایداری / Security & stability overhaul

- امنیت بک‌اند لایسنس و خود برنامه به‌طور کامل سفت شد؛ کیل‌سوییچ اندروید و
  ویندوز واقعی شد و نشت IPv6 بسته شد.
- کرش‌ها و گیرهای اتصال، مرگ کور، تنظیمات خراب و مشکلات اندروید ۱۵ درست شد.
- رابط کاربری، سرعت، دسترسی‌پذیری و ترجمه‌ها بهتر شد؛ معماری داخلی مرتب شد
  و پوشش تست‌ها به بیش از ۵۰۰ تست رسید.
- Security hardening of the license backend and client; real Android/Windows
  kill switch and IPv6 leak fix; reliability and crash fixes; UI,
  accessibility, performance and architecture overhaul; 500+ automated tests.

## v1.5.3: نشست‌ها و پلن‌های چندکاربره

- `LicenseService`: شناسهٔ پایدار دستگاه (`device.id` در secure storage،
  ۳۲ کاراکتر hex از `Random.secure`، بدون پکیج جدید) + نام دستگاه از
  سیستم‌عامل، پلتفرم و نسخهٔ اپ در هر `check()` به `/api/license` فرستاده
  می‌شود. پاسخ `maxUsers`، `sessions`، `sessionId` و `sessionActive` را
  ذخیره می‌کند؛ اگر نشست این دستگاه حذف شده باشد (`sessionActive == false`
  یا دستگاه در لیست نشست‌ها نباشد) کلید پاک و کاربر به صفحهٔ لایسنس
  برمی‌گردد با پیام «نشست این دستگاه حذف شد».
- خطای 409 `session-limit` به‌صورت ساخت‌یافته (`lastLimitError`: سقف + لیست
  دستگاه‌های فعال) نگه داشته می‌شود؛ صفحهٔ فعال‌سازی لیست دستگاه‌ها را
  نشان می‌دهد و حذف یکی و تلاش دوباره را پیشنهاد می‌کند (یا مدیریت از ربات
  @VoidRauBot).
- صفحهٔ جدید «نشست‌ها» (`lib/ui/pages/sessions_page.dart`، از صفحهٔ لایسنس):
  لیست نشست‌ها با نام دستگاه، پلتفرم، نسخهٔ اپ و آخرین فعالیت به تاریخ
  شمسی، نشان «این دستگاه»، برچسب «غیرفعال» برای نشست‌های بی‌فعالیت بیش از
  ۳۰ روز، حذف یک نشست و حذف همه به‌جز این دستگاه (هر دو با تأیید).
  صفحهٔ لایسنس «تا N دستگاه» را نشان می‌دهد.
- متدهای `revokeSession(sessionId)` و `revokeAllSessions(keepCurrent: true)`
  با همان API ورکر (`POST /api/sessions/revoke` و `revoke-all`).
- تست‌ها: `test/sessions_test.dart` (شکل deviceId، تجزیهٔ نشست‌ها، خطای
  session-limit، مسیرهای check/revoke با HTTP ساختگی).

## v1.5.2: Psiphon/Tor actually work + connection-mode UX

Root cause:
the app never shipped Aether's `pt/` helper binaries, so Psiphon died at
startup ("psiphon needs the psiphon-tunnel-core console client") and Tor
could only use plain bridges. Verified against the real 2.4.0 binary
(release notes, tarball contents, binary strings, live `aether --help` and
live runs with/without `pt/`). The Dart wiring (model, env, controller, UI)
was correct and PR #5 broke nothing.

- `scripts/fetch_cores.sh`: stages `pt/psiphon-tunnel-core` and `pt/lyrebird`
  from the same sha256-verified tarball — Android per-ABI as
  `jniLibs/<abi>/libpsiphon.so` / `liblyrebird.so`, Windows as
  `third_party/windows/pt/*.exe`. A missing helper fails the build instead of
  shipping modes that can never connect. Cost: ~35 MB per single-ABI APK.
- Native launchers point the core at the helpers explicitly
  (`AETHER_PSIPHON_BIN` / `AETHER_TOR_PT`): Android
  `NimbusVpnService.resolveHelper()` (native library dir, with a
  `filesDir/pt/` copy fallback), Windows `WindowsEngine.start()` from the exe
  dir. `release.yml` verifies the helpers on both jobs and copies
  `third_party/windows` with `-Recurse`.
- Reverse hops no longer dial WireGuard: `CoreLaunch.smartVariant` rewrites a
  WireGuard rung to MASQUE over HTTP/2 and `smartLadder` drops the WireGuard
  rung; the controller now starts (and pins) the variant's protocol, not the
  raw ladder rung.
- Psiphon mode defaults to `auto` (was `direct`); `cdn` only when the CDN
  switch is on.
- Slow hops get time to start: Android traffic validation is longer for
  standalone/reverse hops with no core re-roll (there is no gateway to
  re-roll), the Dart connect budget is 300 s for slow hops, Windows waits
  240 s for SOCKS and probes longer.
- Honest errors: `lib/services/core_errors.dart` translates known core
  failures into Persian, applied on every error path; the Connect page links
  to Diagnostics on error.
- UX: one "connection mode" line on the Connect page (engine + mode); the
  second-hop picker is disabled with a note while a standalone mode is set;
  the protocol section notes the automatic MASQUE switch for reverse hops;
  the stale "unverified on 2.4.0" warning is replaced by a slow-start note.
- Tests: 190/190 (was 181; +4 core-env, +5 core-errors). `flutter analyze`
  clean. `flutter build apk` not attempted locally (Gradle daemon blocked);
  Kotlin compiles on CI and the release runner is the proof.
- Still NOT tested on a phone: no on-phone Psiphon/Tor connection has been
  run by the agent — the user must test on his Poco and report back.

## Unreleased — Xray engine, Phase 1b (scaffold + first slice, Android only)

Second engine beside Aether: Xray-core for Worker/VLESS, WARP and
Serverless modes, plus user-entered chain proxies. Aether is untouched and
remains the default (`XrayMode.off`); Windows and iOS never see the Xray
modes. No code was pushed or released in this phase; the native Xray core
(`xray.aar`) has not been built yet, so an on-phone Xray connection has not
been tested — see `docs/xray-release-notes.md`.

- Xray config builder (`lib/services/xray_engine.dart`): Worker (VLESS over
  WebSocket + TLS, optional TLS-fragment variant), WARP (WireGuard, optional
  UDP-noise obfuscation) and Serverless (freedom + TLS fragment + UDP noise
  only — no MITM, no domain fronting, no CA install).
- Cloudflare deploy (`lib/services/cloudflare_api.dart` + setup wizard):
  deploys the user's OWN Worker from `worker/worker.js` with the user's own
  API token; the token and the VLESS UUID live only in secure storage.
- WARP registration (`lib/services/warp.dart`): account registered on the
  device, keys generated on the device, private key in secure storage only.
- Chain proxies (`lib/services/chain_proxy.dart`, `proxy_uri.dart`):
  VLESS / VMess / Trojan / Shadowsocks / SOCKS / HTTP / WireGuard /
  Hysteria2 share links entered by the user, plus WireGuard config files.
  UDP-only proxies ride on WARP only (the Worker relays TCP only).
- Settings models, Persian + English strings, setup-wizard and chain-proxy
  pages, Connect-page mode chips and a Settings section (Android only).
- Go: `xray/go.mod` + `xray/xray.go` + `scripts/build_xray.sh` (gomobile
  `.aar`, Android API 24); `.github/workflows/xray-android.yml` builds only
  the `.aar`. The existing `release.yml` is unchanged.
- Tests: `test/xray_engine_test.dart`.

### Attribution

The Worker relay logic, the Cloudflare deploy flow, the WARP registration
flow and the share-link parsing follow the approach of BPB-VPN
(github.com/bia-pain-bache/BPB-VPN, GNU General Public License v3.0) and are
re-implemented in VoidrauVPN's own code — no BPB code was copied verbatim,
and no BPB name, logo or brand is used. Xray-core itself is MPL-2.0
(github.com/xtls/xray-core). The MITM domain-fronting part of BPB (own CA,
TLS decryption) was deliberately NOT implemented.

### Licence check note

VoidrauVPN's existing licences (Aether AGPL-3.0, hev MIT — see
`assets/legal/`) are unaffected: the Xray pieces added here are VoidrauVPN's
own code plus the MPL-2.0 Xray-core library, and the BPB-derived logic is
re-implemented rather than copied, so no GPLv3 code enters the tree. If a
future change ever copies BPB code verbatim, that file must carry the GPLv3
header and the change must be recorded here first.
