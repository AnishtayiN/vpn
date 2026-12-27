import 'package:flutter/widgets.dart' show BuildContext, Localizations;

import '../data/jalali.dart';

class S {
  S(this.languageCode);

  /// The one accessor UI code should use: strings follow the locale the
  /// MaterialApp actually resolved, not a second copy of the choice.
  static S of(BuildContext context) =>
      S(Localizations.localeOf(context).languageCode);

  final String languageCode;
  bool get isFa => languageCode == 'fa';

  String get appName => 'VoidrauVPN';
  String get brandSubtitle => isFa ? 'شبکه خصوصی' : 'Private network';
  String get navConnect => isFa ? 'اتصال' : 'Connect';
  String get navConfig => isFa ? 'پیکربندی' : 'Configurations';
  String get navSettings => isFa ? 'تنظیمات' : 'Settings';
  String get navSpeed => isFa ? 'سرعت' : 'Speed';
  String get navSplit => isFa ? 'تونل تفکیکی' : 'Split';
  String get navDiag => isFa ? 'عیب‌یابی' : 'Diagnostics';
  String get navAbout => isFa ? 'درباره' : 'About';

  String get connect => isFa ? 'اتصال' : 'CONNECT';
  String get disconnect => isFa ? 'قطع اتصال' : 'DISCONNECT';
  String get tapToSecure => isFa ? 'برای امنیت لمس کنید' : 'Tap to secure';
  String get ready => isFa ? 'آماده اتصال' : 'Ready';
  String get active => isFa ? 'محافظت فعال' : 'Protected';
  String get connecting => isFa ? 'در حال اتصال…' : 'Connecting…';
  String get scanning => isFa ? 'در حال اسکن…' : 'Scanning…';
  String get reconnecting => isFa ? 'اتصال مجدد…' : 'Reconnecting…';
  String get disconnecting => isFa ? 'در حال قطع…' : 'Disconnecting…';
  String get error => isFa ? 'خطای اتصال' : 'Connection error';
  String get preparing => isFa ? 'آماده‌سازی مسیر امن' : 'Preparing a secure route';

  String get download => isFa ? 'دانلود' : 'Download';
  String get upload => isFa ? 'آپلود' : 'Upload';
  String get ping => isFa ? 'پینگ' : 'Ping';
  String get location => isFa ? 'موقعیت' : 'Location';

  String get mode => isFa ? 'حالت اتصال' : 'Connection mode';
  String get deviceVpn => isFa ? 'VPN دستگاه' : 'Device VPN';
  String get socksProxy => isFa ? 'پروکسی SOCKS5' : 'SOCKS5 proxy';
  String get protocol => isFa ? 'پروتکل' : 'Protocol';
  String get scan => isFa ? 'حالت اسکن' : 'Scan mode';
  String get obfuscation => isFa ? 'استتار' : 'Obfuscation';
  String get transport => isFa ? 'انتقال MASQUE' : 'MASQUE transport';
  String get endpoint => isFa ? 'نقطه پایانی سفارشی' : 'Custom endpoint';
  String get ipVersion => isFa ? 'نسخه IP' : 'IP version';
  String get autoReconnect => isFa ? 'اتصال مجدد خودکار' : 'Quick reconnect';
  String get autoReconnectHelp => isFa
      ? 'استفاده از آخرین دروازه سالم'
      : 'Reuse the last known-good gateway';
  String get fragment => isFa ? 'فرگمنت TLS' : 'TLS fragmentation';
  String get fragmentHelp => isFa
      ? 'فقط برای MASQUE روی HTTP/2'
      : 'MASQUE HTTP/2 ClientHello splitting';
  String get autoConnect => isFa ? 'اتصال هنگام شروع' : 'Connect at launch';
  String get killSwitch => isFa ? 'مسدودسازی هنگام خطا' : 'Fail closed';
  String get killSwitchHelp => isFa
      ? 'هنگام خطای تونل ترافیک مسدود می‌ماند تا قطع یا اتصال دوباره (اندروید: تونل مسدودکننده؛ ویندوز: فایروال)'
      : 'Traffic stays blocked on tunnel failure until disconnect or reconnect (Android: blocking TUN; Windows: firewall)';
  String get privateDns => isFa ? 'DNS خصوصی' : 'Private DNS';
  String get lanShare => isFa ? 'اشتراک در شبکه محلی' : 'Allow LAN clients';
  String get lanShareHelp => isFa
      ? 'گوش دادن SOCKS روی همه رابط‌ها — فقط شبکه مورد اعتماد'
      : 'Bind SOCKS on all interfaces — trusted LAN only';
  String get splitTitle => isFa ? 'تونل تفکیکی' : 'Split tunneling';
  String get splitHelp => isFa
      ? 'انتخاب کنید کدام برنامه‌ها از تونل عبور کنند و کدام مقصدها بیرون از آن بمانند'
      : 'Choose which apps ride the tunnel, and which destinations stay outside it';
  String get splitOff => isFa ? 'همه برنامه‌ها' : 'All apps';
  String get splitInclude => isFa ? 'فقط انتخاب‌شده' : 'Only selected';
  String get splitExclude => isFa ? 'به‌جز انتخاب‌شده' : 'Bypass selected';

  String get appearance => isFa ? 'ظاهر' : 'Appearance';
  String get themeSystem => isFa ? 'سیستم' : 'System';
  String get themeDark => isFa ? 'تیره' : 'Dark';
  String get themeLight => isFa ? 'روشن' : 'Light';
  String get language => isFa ? 'زبان' : 'Language';
  String get notifications => isFa ? 'اعلان‌ها' : 'Notifications';
  String get updates => isFa ? 'به‌روزرسانی' : 'Updates';
  String get autoUpdates => isFa ? 'بررسی خودکار' : 'Automatic checks';
  String get autoUpdatesHelp => isFa
      ? 'هنگام اجرا، بازگشت به برنامه و پیش از هر اتصال بررسی می‌شود'
      : 'Checked on launch, on resume and before every connection';
  String get currentVersion => isFa ? 'نسخه فعلی' : 'Current version';
  String get latestVersion => isFa ? 'آخرین نسخه' : 'Latest version';
  String get checkUpdates => isFa ? 'بررسی به‌روزرسانی' : 'Check for updates';
  String get downloadUpdate => isFa ? 'دانلود به‌روزرسانی' : 'Download update';
  String get openRelease => isFa ? 'مشاهده در تلگرام' : 'Open Telegram channel';
  String get upToDate => isFa ? 'برنامه به‌روز است' : 'You are up to date';
  String get updateAvailable => isFa ? 'نسخه جدید آماده است' : 'Update available';
  String get updateFailed => isFa ? 'بررسی ناموفق بود' : 'Update check failed';
  String get installNow => isFa ? 'دانلود و نصب خودکار' : 'Download & install now';
  String numberRangeError(int min, int max) => isFa ? 'عددی بین $min تا $max وارد کنید' : 'Enter a number between $min and $max';
  String installingUpdate(int percent) =>
      isFa ? 'در حال دانلود… $percent٪' : 'Downloading… $percent%';
  String get updateReadyInstalling => isFa
      ? 'دانلود کامل شد — نصب شروع شد'
      : 'Download complete — installation started';
  String get updateDownloadFailed =>
      isFa ? 'دانلود ناموفق بود — دوباره تلاش کنید' : 'Download failed — try again';
  String get checking => isFa ? 'در حال بررسی…' : 'Checking…';
  String get updateChannel => isFa ? 'کانال انتشار نسخه‌ها' : 'Release channel';

  String get logs => isFa ? 'گزارش زنده' : 'Live log';
  String get clearLogs => isFa ? 'پاک کردن' : 'Clear';
  String get copyLogs => isFa ? 'کپی' : 'Copy';
  String get testConnection => isFa ? 'تست اتصال' : 'Test connection';
  String get recover => isFa ? 'بازیابی شبکه' : 'Recover network';

  String get aboutTitle => isFa ? 'درباره' : 'About';
  String get aboutCore => isFa ? 'هسته تونل' : 'Tunnel core';
  String get aboutCoreCredit => isFa
      ? 'موتور داخلی برنامه — MASQUE، WireGuard، gool و MASQUE×2.'
      : 'The engine built into the app — MASQUE, WireGuard, gool and MASQUE×2.';
  String get aboutApp => isFa ? 'برنامه: VoidrauVPN' : 'Application: VoidrauVPN';
  String get aboutAppCredit => isFa
      ? 'کلاینت فلاتر برای ویندوز ۸.۱ تا ۱۱ و اندروید ۷ به بالا.'
      : 'Flutter client for Windows 8.1–11 and Android 7+.';
  String get aboutChannel => isFa ? 'کانال تلگرام' : 'Telegram channel';
  String get aboutChannelCredit => isFa
      ? 'نسخه‌های جدید، توضیحات انتشار و پشتیبانی در کانال تلگرام منتشر می‌شود.'
      : 'New versions, release notes and support are posted on the Telegram channel.';
  String get telegram => isFa ? 'کانال تلگرام' : 'Telegram channel';
  String get telegramShort => 'Telegram';
  String get openTelegram => isFa ? 'باز کردن کانال تلگرام' : 'Open Telegram channel';
  String get reset => isFa ? 'بازنشانی پیش‌فرض' : 'Reset defaults';
  String get apply => isFa ? 'اعمال' : 'Apply';
  String socksHint(int port) => isFa
      ? 'پروکسی محلی: 127.0.0.1:$port'
      : 'Local proxy: 127.0.0.1:$port';
  String get statusReady => isFa ? 'آماده' : 'Ready';
  String get lanUser => isFa ? 'کاربر LAN' : 'LAN user';
  String get lanPass => isFa ? 'رمز LAN' : 'LAN password';
  String get logLevel => isFa ? 'سطح گزارش' : 'Log level';
  String get detecting => isFa ? 'در حال تشخیص موقعیت…' : 'Detecting location…';
  String get needVpnPerm => isFa
      ? 'اجازه VPN سیستم لازم است'
      : 'System VPN permission is required';
  String get needAdmin => isFa
      ? 'برای VPN سراسری ویندوز، برنامه را به‌صورت Administrator اجرا کنید'
      : 'System-wide Windows VPN needs Administrator rights';
  String get deviceVpnHint => isFa
      ? 'برای VPN دستگاه (عبور همه برنامه‌ها از تونل)، برنامه باید Administrator باشد'
      : 'A device VPN (every app through the tunnel) needs VoidrauVPN to run as Administrator';
  String get restartAsAdmin => isFa
      ? 'اجرا به‌صورت Administrator'
      : 'Run as Administrator';
  String get elevationRefused => isFa
      ? 'ارتقای دسترسی انجام نشد — پنجره UAC رد شد یا در دسترس نیست'
      : 'Elevation did not happen — the UAC prompt was declined or unavailable';
  String get windowsVersion => isFa ? 'ویندوز' : 'Windows';
  String get elevated => isFa ? 'دسترسی Administrator' : 'Administrator';
  String get tunBackend => isFa ? 'پل TUN' : 'TUN bridge';
  String get tunAdapter => isFa ? 'آداپتور WinTUN' : 'WinTUN adapter';
  String get tunBlocked => isFa
      ? 'چرا VPN دستگاه بالا نیامد'
      : 'Why the device VPN is down';
  String get egress => isFa ? 'وضعیت خروجی' : 'Egress check';
  String get egressUnverified => isFa
      ? 'خروجی دستگاه تأیید نشد — تونل بالاست ولی سنجش‌ها نتوانستند ثابت کنند ترافیک از آن می‌گذرد؛ جزئیات را در لاگ ببینید'
      : 'Device egress unverified — the tunnel is up but the probes could not confirm traffic leaves through it; see the log for details';
  String get yes => isFa ? 'بله' : 'Yes';
  String get no => isFa ? 'خیر' : 'No';
  String get selectApps => isFa ? 'انتخاب برنامه‌ها' : 'Select applications';
  String get searchApps => isFa ? 'جست‌وجوی برنامه‌ها' : 'Search applications';
  String get selected => isFa ? 'انتخاب‌شده' : 'selected';
  String get selectAll => isFa ? 'انتخاب همه' : 'Select all';
  String get clearAll => isFa ? 'پاک کردن همه' : 'Clear all';
  String get addExe => isFa ? 'افزودن مسیر برنامه' : 'Add executable path';
  String get duration => isFa ? 'مدت اتصال' : 'Duration';
  String get copyProxy => isFa ? 'کپی آدرس پروکسی' : 'Copy proxy address';
  String get copied => isFa ? 'کپی شد' : 'Copied';
  String get tun => isFa ? 'رابط TUN' : 'TUN interface';
  String get exitIp => isFa ? 'آی‌پی خروجی' : 'Exit IP';
  String get exitCountry => isFa ? 'کشور خروجی' : 'Exit country';
  String get tunnelIp => isFa ? 'آی‌پی تونل' : 'VPN IP';
  String get ipCopied => isFa ? 'آی‌پی کپی شد' : 'IP copied';
  String get copyIp => isFa ? 'کپی آی‌پی' : 'Copy IP';
  String get coreVersion => isFa ? 'هسته تونل' : 'Tunnel core';
  String get tunnel => isFa ? 'تونل' : 'Tunnel';
  String get refresh => isFa ? 'نوسازی' : 'Refresh';
  String get downloading => isFa ? 'در حال دانلود…' : 'Downloading…';
  String get install => isFa ? 'نصب' : 'Install';
  String get verifying => isFa ? 'در حال بررسی صحت فایل…' : 'Verifying file…';
  String get shaMismatch => isFa ? 'هش فایل مطابقت ندارد' : 'File hash mismatch';
  String get lanAddress => isFa ? 'آدرس اشتراک LAN' : 'LAN listen address';
  String get battery => isFa ? 'بهینه‌سازی باتری' : 'Battery optimization';
  String get batteryHelp => isFa
      ? 'برای اتصال پایدار، بهینه‌سازی باتری را برای VoidrauVPN خاموش کنید'
      : 'Disable battery optimization so the tunnel can stay up';
  String get vpnSettings => isFa ? 'تنظیمات VPN سیستم' : 'System VPN settings';
  String get scanTurbo => isFa ? 'سریع' : 'Turbo';
  String get scanBalanced => isFa ? 'متعادل' : 'Balanced';
  String get scanThorough => isFa ? 'عمیق' : 'Thorough';
  String get scanStealth => isFa ? 'پنهان' : 'Stealth';
  String get scanIronclad => isFa ? 'قطعی' : 'Ironclad';
  // Product story: the app is open source, but connecting needs a license
  // (free 24h trial via the Telegram bot, then paid) — this note must not
  // promise "completely free, no account" against the license gate.
  String get freeNote => isFa
      ? 'متن‌باز و بدون محدودیت ترافیک. اتصال با لایسنس است — تست رایگان ۲۴ ساعته از ربات تلگرام.'
      : 'Open source, no traffic quota. Connecting needs a license — free 24h trial via the Telegram bot.';
  String get bypassLan => isFa ? 'دور زدن شبکه محلی' : 'Bypass LAN';
  String get bypassLanHelp => isFa
      ? 'ترافیک 192.168/10/172.16 از تونل نرود'
      : 'Keep RFC1918 LAN off the tunnel';
  String get ipv6Tunnel => isFa ? 'تونل IPv6' : 'Tunnel IPv6';
  String get watchdog => isFa ? 'نگهبان اتصال' : 'Connection watchdog';
  String get watchdogHelp => isFa
      ? 'اگر هسته افتاد، خودش دوباره وصل شود'
      : 'Reconnect automatically if the core drops';
  String get advanced => isFa ? 'پیشرفته' : 'Advanced';
  String get socksPort => isFa ? 'پورت SOCKS' : 'SOCKS port';
  String get keepalive => isFa ? 'Keepalive (ثانیه)' : 'Keepalive (seconds)';
  String get tunMtu => 'TUN MTU';
  String get stallTimeout => isFa ? 'مهلت ایست (ثانیه)' : 'Stall timeout (seconds)';
  String get orbStyle => isFa ? 'سبک دکمه اتصال' : 'Orb style';
  String get orbClassic => isFa ? 'کلاسیک' : 'Classic';
  String get orbMercury => isFa ? 'جیوه زنده' : 'Living mercury';
  String get autoDownload => isFa ? 'دانلود خودکار به‌روزرسانی' : 'Auto-download updates';
  String get qsTile => isFa
      ? 'کاشی تنظیمات سریع و ویجت صفحه اصلی را از لانچر اضافه کنید'
      : 'Add the Quick Settings tile and home widget from your launcher';

  // ── forced update ──────────────────────────────────────────────────────────
  String get updateRequiredTitle => isFa
      ? 'نسخه جدید منتشر شده است'
      : 'A new version is out';
  String get updateRequiredHeadline => isFa
      ? 'این نسخه غیرفعال شده است'
      : 'This version has been disabled';
  String get updateRequiredBody => isFa
      ? 'به‌محض انتشار نسخه جدید، نسخه‌های قبلی از کار می‌افتند. برای ادامه استفاده، نسخه جدید VoidrauVPN را نصب کنید.'
      : 'As soon as a new release is published, older versions stop working. Install the new VoidrauVPN build to keep using it.';
  String get updateRequiredTelegramLead => isFa
      ? 'فایل نصبی و توضیحات کامل نسخه جدید در کانال تلگرام منتشر می‌شود:'
      : 'The installer and the full release notes are published on the Telegram channel:';
  String get updateStep1 => isFa
      ? 'وارد کانال تلگرام شوید'
      : 'Open the Telegram channel';
  String get updateStep2 => isFa
      ? 'آخرین نسخه VoidrauVPN را از کانال دانلود کنید'
      : 'Download the latest VoidrauVPN build from the channel';
  String get updateStep3 => isFa
      ? 'فایل را نصب کنید و برنامه را دوباره باز کنید'
      : 'Install it and reopen the app';
  String get releaseNotes => isFa ? 'توضیحات نسخه' : 'Release notes';

  // ── what's new / announcement / core-only update ───────────────────
  String whatsNewTitle(String version) => isFa
      ? 'چه خبر؟ — نسخه $version'
      : "What's new in v$version";
  String get whatsNewDismiss => isFa ? 'فهمیدم' : 'Got it';
  String get announcementDismiss => isFa ? 'بستن' : 'Dismiss';
  String get coreUpdateNote => isFa
      ? 'این نسخه فقط هستهٔ تونل را به‌روز می‌کند — نصب کامل لازم نیست و تنظیماتت دست نمی‌خورد.'
      : 'This release only refreshes the tunnel core — no full install, and your settings stay untouched.';
  String get coreUpdateDone =>
      isFa ? 'هستهٔ تونل به‌روز شد' : 'Tunnel core updated';
  String get coreUpdateFailed => isFa
      ? 'به‌روزرسانی هسته ناموفق بود؛ نصب کامل را امتحان کن'
      : 'Core update failed — try the full install';
  String get coreUpdateBusy => isFa
      ? 'اول قطع کن؛ هسته هنگام اتصال قفل است'
      : 'Disconnect first — the core is locked while connected';
  String get checkAgain => isFa ? 'بررسی مجدد' : 'Check again';
  String get updatedToContinue => isFa
      ? 'پس از نصب نسخه جدید، اتصال دوباره فعال می‌شود'
      : 'Connecting is re-enabled once the new version is installed';
  String get directDownload => isFa
      ? 'دانلود از کانال تلگرام'
      : 'Download from Telegram channel';
  String get downloadFromChannel => isFa
      ? 'نصب از کانال تلگرام'
      : 'Install from the Telegram channel';
  String get versionOutdated => isFa ? 'نسخه قدیمی' : 'Outdated version';

  // ── exit country ─────────────────────────────────────────────────────────
  String get exitFilter => isFa ? 'کشور آی‌پی خروجی' : 'Exit IP country';
  String get exitPausedTitle =>
      isFa ? 'قاعدهٔ کشور خروج موقتاً کنار گذاشته شده' : 'Exit rule paused';
  String get exitPausedBody => isFa
      ? 'چون یک‌بار «اتصال با آی‌پی ایران» را انتخاب کردید، قاعده فعال نیست؛ اما پاک هم نشده است. با یک ضربه دوباره فعال می‌شود و دنبال کشورهای انتخابی می‌گردد.'
      : 'Because you once chose "connect with the Iran IP", the rule is not being enforced — but it has not been thrown away. One tap turns it back on and searches for your countries again.';
  String get exitResume => isFa ? 'فعال کردن دوبارهٔ قاعده و جست‌وجو' : 'Turn the rule back on and search';
  String get exitFilterHelp => isFa
      ? 'پس از اتصال، کشور آی‌پی خروجی بررسی می‌شود؛ اگر مطابق انتخاب شما نبود، تونل بسته و مسیر دیگری امتحان می‌شود.'
      : 'After connecting, the exit IP\'s country is checked; if it is not the one you want, the tunnel is redialled on another route.';
  String get exitOff => isFa ? 'هر کشوری' : 'Any country';
  String get exitNonIran => isFa ? 'هر آی‌پی غیر ایران' : 'Any IP but Iran';
  String get exitPreferred => isFa ? 'کشور دلخواه' : 'Preferred country';
  String get exitAny => isFa ? 'هر کشوری' : 'any country';
  String get exitAnyExcept => isFa ? 'هر کشور به‌جز' : 'any country except';
  String get exitPreferredCountries =>
      isFa ? 'کشورهای ترجیحی' : 'Preferred countries';
  String get exitBlockedCountries => isFa ? 'کشورهای حذف‌شده' : 'Excluded countries';
  String get exitAskAfter => isFa ? 'پرسش پس از (دقیقه)' : 'Ask after (minutes)';
  String exitSearching(String rule, String seen, int tries, int maxTries) {
    final t = '$tries/$maxTries';
    if (isFa) {
      return seen.isEmpty
          ? 'جست‌وجوی خروجی $rule — تلاش $t'
          : 'خروجی $rule می‌خواهیم؛ تاکنون: $seen — تلاش $t';
    }
    return seen.isEmpty
        ? 'Looking for an exit in $rule — attempt $t'
        : 'Wanted exit: $rule; seen so far: $seen — attempt $t';
  }

  String exitPromptTitle(String rule) => isFa
      ? 'هنوز دنبال آی‌پی $rule هستیم'
      : 'Still looking for an IP in $rule';
  String exitPromptBody(int minutes, String rule, int tries) => isFa
      ? '$minutes دقیقه است که برای خروجی «$rule» اسکن می‌کنیم ($tries تلاش). ادامه بدهیم یا به همان آی‌پی ایران وصل شویم؟'
      : 'We have been scanning for $minutes minutes for an exit matching "$rule" ($tries attempts). Keep looking, or connect with the Iran IP instead?';
  String get exitKeepScanning => isFa ? 'ادامه اسکن' : 'Keep scanning';
  String get exitUseIran => isFa ? 'اتصال با آی‌پی ایران' : 'Connect with the Iran IP';
  String exitNotFound(String rule) => isFa
      ? 'خروجی $rule پیدا نشد — کشور آی‌پی خروجی را در پیکربندی تغییر دهید'
      : 'No exit matching $rule was found — change the exit IP country in Configurations';

  // ── WireGuard hint (first launch) ────────────────────────────────────────
  String get wgHintTitle => isFa
      ? 'پیشنهاد برای اینترنت ایران'
      : 'Recommendation for Iran';
  String get wgHintBody => isFa
      ? 'برای اینترنت ایران، پروتکل WireGuard معمولاً پایدارتر و سریع‌تره:\n\n'
          '• مصرف باتری و دیتای کمتر نسبت به MASQUE\n'
          '• اتصال سریع‌تر و پینگ پایین‌تر\n'
          '• عبور بهتر از فیلترینگ‌های سنگین\n'
          '• مناسب برای تماس، بازی و استریم\n\n'
          'حالت پیش‌فرض برنامه روی «هر کشوری» (Any Country) تنظیم شده تا سریع وصل بشه. '
          'اگر می‌خوای بهترین تجربه رو برای نت ایران داشته باشی، پروتکل رو روی WireGuard بذار.\n\n'
          'می‌تونی بعداً از بخش پیکربندی هم پروتکل رو تغییر بدی.'
      : 'For Iranian networks, WireGuard is usually more stable and faster:\n\n'
          '• Lower battery and data usage than MASQUE\n'
          '• Faster handshake and lower ping\n'
          '• Better bypass on heavily filtered networks\n'
          '• Great for calls, gaming and streaming\n\n'
          'Default exit is set to "Any Country" for fastest connection. '
          'If you want the best experience on Iran networks, switch protocol to WireGuard.\n\n'
          'You can change protocol anytime in Configurations.';
  String get wgHintUseWg => isFa ? 'استفاده از وایرگارد' : 'Use WireGuard';
  String get wgHintSkip => isFa ? 'رد کردن' : 'Skip';
  String get wgHintDontShow => isFa ? 'دیگه نشون نده' : "Don't show again";
  String get wgHintApplied => isFa
      ? 'پروتکل روی WireGuard تنظیم شد'
      : 'Protocol set to WireGuard';

  // ── speed (2.3.0 performance profile, live meter, throughput test) ────────
  String get speedTitle => isFa ? 'سرعت و پروفایل کارایی' : 'Speed & performance';
  String get speedHelp => isFa
      ? 'هسته به‌طور خودکار از روی تعداد هسته و رم دستگاه یک سطح کارایی انتخاب می‌کند. اگر خط شما پرسرعت است و هنوز سرعت کم است، سطح را دستی بالا ببرید.'
      : 'The core picks a performance tier from your CPU count and RAM. If your line is fast and the tunnel still feels capped, raise it by hand.';
  String get perfEco => isFa ? 'کم‌مصرف' : 'Eco';
  String get perfAuto => isFa ? 'خودکار' : 'Automatic';
  String get perfTurbo => isFa ? 'توربو' : 'Turbo';
  String get perfExtreme => isFa ? 'حداکثر' : 'Extreme';
  String get perfEcoHelp => isFa
      ? 'کوچک‌ترین بافرها — برای گوشی‌های قدیمی و مصرف باتری'
      : 'Smallest buffers — old phones, battery first';
  String get perfAutoHelp => isFa
      ? 'تشخیص خودکار بر اساس سخت‌افزار (پیشنهادی)'
      : 'Detected from the hardware (recommended)';
  String get perfTurboHelp => isFa
      ? 'سطح High با پنجره ۲ مگابایتی — بیشترین اثر روی دانلود'
      : 'The high tier with a 2 MiB window — the big download win';
  String get perfExtremeHelp => isFa
      ? 'دو برابر توربو؛ رم بیشتری مصرف می‌کند'
      : 'Twice Turbo; uses more memory per connection';
  String get perfIosNote => isFa
      ? 'در iOS افزونهٔ VPN با حافظهٔ محدود کار می‌کند، پس پروفایل همیشه روی کم‌مصرف‌ترین سطح می‌ماند. سرعت اینجا از مسیر و پروتکل می‌آید، نه از بافرها.'
      : 'On iOS the extension runs with a much smaller memory budget, so the profile always stays at the lowest tier. Speed here comes from the route and the protocol, not from buffers.';
  String get perfApplied => isFa
      ? 'پروفایل ذخیره شد — برای اعمال، اتصال دوباره لازم است'
      : 'Profile saved — reconnect to apply it';
  String get applyNow => isFa ? 'اعمال و اتصال دوباره' : 'Apply & reconnect';
  String get liveSpeed => isFa ? 'ترافیک زنده' : 'Live traffic';
  String get leakCheck => isFa ? 'آزمون واقعی تونل' : 'Tunnel reality check';
  String get leakCheckHelp => isFa
      ? 'همین حالا دو بار آی‌پی عمومی خوانده می‌شود: یک‌بار از مسیر عادی خط و یک‌بار از داخل تونل. اگر یکی باشند، ترافیک شما از تونل عبور نمی‌کند.'
      : 'Reads the public IP twice: once on the raw line, once through the tunnel. If they match, your traffic is not going through the tunnel.';
  String get leakRun => isFa ? 'بررسی کن' : 'Check now';
  String get leakRunning => isFa ? 'در حال بررسی…' : 'Checking…';
  String get leakRaw => isFa ? 'خط عادی (بدون تونل)' : 'Raw line (no tunnel)';
  String get leakThrough => isFa ? 'از داخل تونل' : 'Through the tunnel';
  String get leakOk => isFa
      ? 'ترافیک واقعاً از تونل عبور می‌کند؛ آی‌پی و کشور بالا همان چیزی است که سایت‌ها می‌بینند.'
      : 'Traffic really goes through the tunnel; the address above is what sites see.';
  String get leakBypassed => isFa
      ? 'هر دو یکی هستند: ترافیک از تونل عبور نمی‌کند و آی‌پی نمایش‌داده‌شده آی‌پی خود خط است. اتصال را دوباره برقرار کنید و اگر تکرار شد، حالت پروتکل را عوض کنید.'
      : 'Both are the same address: traffic is not going through the tunnel, and the IP you see is your own line. Reconnect, and if it repeats switch the protocol.';
  String get leakNoTunnel => isFa
      ? 'برای مقایسه، اول وصل شوید تا مسیر داخل تونل هم خوانده شود.'
      : 'Connect first so the tunnelled path can be compared.';
  String get leakFailed => isFa
      ? 'خواندن آی‌پی ممکن نشد (فیلترینگ یا قطعی).'
      : 'Could not read the address (filtering or no connectivity).';
  String get perfProfile => isFa ? 'پروفایل سرعت' : 'Speed profile';
  String get off => isFa ? 'خاموش' : 'Off';

  /// Diagnostics cell: the two MTUs, spelled out so nobody has to guess which
  /// side is which.
  String mtuSummary(int device, int core) => isFa
      ? 'دستگاه $device / هسته ${core == 0 ? 'خودکار' : '$core'}'
      : 'device $device / core ${core == 0 ? 'auto' : '$core'}';

  String get mtuHelp => isFa
      ? 'MTU دستگاه: اندازه بسته‌هایی که برنامه‌ها می‌فرستند. ۱۴۰۰ پیشنهاد می‌شود.'
      : 'Device MTU: the packet size apps send. 1400 is the usual pick.';
  String get coreMtuLabel =>
      isFa ? 'MTU داخلی هسته (۰ = خودکار)' : 'Core inner MTU (0 = auto)';
  String get coreMtuHelp => isFa
      ? 'MTU داخلی هسته: ۰ یعنی خودش تصمیم بگیرد (۱۲۸۰ برای QUIC، ۱۵۰۰ برای HTTP/2)'
      : 'Core inner MTU: 0 lets the core decide (1280 for QUIC, 1500 over TCP)';
  String get tcpTuning => isFa ? 'تنظیم دقیق TCP' : 'TCP tuning';
  String get tcpConnect => isFa ? 'مهلت اتصال (ثانیه)' : 'Connect timeout (s)';
  String get tcpKeepalive => isFa ? 'Keepalive (ثانیه)' : 'Keep-alive (s)';
  String get halfClose => isFa ? 'نیمه‌بسته (ثانیه)' : 'Half-closed (s)';
  String get quicV2 => isFa ? 'بازکننده QUIC v2' : 'QUIC v2 opener';
  String get quicV2Help => isFa
      ? 'عبور از فیلترهایی که فقط QUIC نسخه ۱ را می‌شناسند'
      : 'Slips past filters that only know QUIC v1';
  String get ech => isFa ? 'ECH (پنهان‌کردن SNI)' : 'ECH (hide the SNI)';
  String get echHelp => isFa
      ? 'درخواست Encrypted Client Hello از کلاودفلر'
      : 'Fetch an Encrypted Client Hello config from Cloudflare';
  String get secondHop => isFa ? 'مسیر دوم (Psiphon / Tor)' : 'Second hop (Psiphon / Tor)';
  String get secondHopHelp => isFa
      ? 'اگر شبکه‌ای WARP را می‌بندد، تونل را از داخل Psiphon یا Tor عبور بده'
      : 'When a network blocks WARP outright, carry or dial the tunnel through Psiphon or Tor';
  String get hopOff => isFa ? 'خاموش' : 'Off';
  String get hopPsiphon => isFa ? 'Psiphon' : 'Psiphon';
  String get hopPsiphonReverse => isFa ? 'Psiphon (معکوس)' : 'Psiphon reverse';
  String get hopPsiphonOnly => isFa ? 'فقط Psiphon' : 'Psiphon only';
  String get hopTor => isFa ? 'Tor' : 'Tor';
  String get hopTorReverse => isFa ? 'Tor (معکوس)' : 'Tor reverse';
  String get hopTorOnly => isFa ? 'فقط Tor' : 'Tor only';
  String get standaloneMode => isFa ? 'حالت مستقل' : 'Standalone mode';
  String get standaloneStandard =>
      isFa ? 'معمولی (پروتکل + مسیر دوم)' : 'Standard (protocol + second hop)';
  String get standaloneHelp => isFa
      ? '«فقط Psiphon» یا «فقط Tor» یعنی همهٔ ترافیک فقط از Psiphon یا Tor عبور می‌کند و WARP زیر آن نیست. در یک زمان فقط یک تونل باز است؛ انتخاب هر حالت، حالت قبلی را کنار می‌گذارد.'
      : '“Psiphon only” or “Tor only” means all traffic exits through Psiphon or Tor alone, with no WARP underneath. Only one tunnel runs at a time; picking a mode replaces the previous one.';
  String get standaloneTorHeavy => isFa
      ? 'Tor سنگین‌ترین حالت است: مصرف داده و باتری بیشتر و سرعت کمتر — فقط وقتی لازم است از آن استفاده کنید.'
      : 'Tor is the heaviest mode: more data and battery, slower — use it only when needed.';
  // Shown only when CoreLaunch.standaloneHopVerified is false (a core
  // version nobody has checked yet) — keep the wording conditional.
  String get standaloneUnverified => isFa
      ? 'حالت‌های مستقل Psiphon/Tor برای این نسخهٔ هسته هنوز بررسی نشده‌اند. اگر وصل نشد، به حالت معمولی برگردید.'
      : 'Standalone Psiphon/Tor modes have not been verified for this core version yet. If it fails to connect, switch back to Standard.';
  String get standaloneSlow => isFa
      ? 'Psiphon و Tor دیر بالا می‌آیند؛ گاهی تا ۳ دقیقه طول می‌کشد. صبر کنید و اگر نشد، به حالت معمولی برگردید.'
      : 'Psiphon and Tor are slow to start; it can take up to 3 minutes. Wait, and switch back to Standard if it never comes up.';
  String get hopIgnoredNote => isFa
      ? 'در حالت مستقل، مسیر دوم نادیده گرفته می‌شود؛ برای استفاده از آن، حالت را روی «معمولی» بگذارید.'
      : 'In a standalone mode the second hop is ignored; set the mode back to Standard to use it.';
  String get reverseForcesMasque => isFa
      ? 'با مسیر معکوس، پروتکل به‌صورت خودکار MASQUE روی HTTP/2 می‌شود؛ WireGuard از داخل Psiphon یا Tor رد نمی‌شود.'
      : 'With a reverse hop the protocol automatically becomes MASQUE over HTTP/2; WireGuard cannot travel through Psiphon or Tor.';
  String get showDiagnostics =>
      isFa ? 'مشاهدهٔ گزارش کامل' : 'Show full diagnostics';
  String get connectionMode => isFa ? 'حالت اتصال' : 'Connection mode';
  String connectionModeLine(String engine, String mode) =>
      isFa ? 'حالت اتصال: $engine — $mode' : 'Connection mode: $engine — $mode';
  String get errPsiphonMissing => isFa
      ? 'فایل کمکی Psiphon در برنامه نیست؛ با نصب آخرین نسخه درست می‌شود. اگر بعد از به‌روزرسانی هم ماند، گزارش عیب‌یابی را بفرستید.'
      : 'The Psiphon helper file is missing from the app; installing the latest version fixes it. If it persists after updating, please send the diagnostics.';
  String get errTorNoTransports => isFa
      ? 'Tor نتوانست بریج‌های obfs4 را اجرا کند (فایل کمکی Tor نیست)؛ با نصب نسخهٔ جدید درست می‌شود.'
      : 'Tor could not run its obfs4 bridges (the Tor helper file is missing); installing the new version fixes it.';
  String get errReverseWg => isFa
      ? 'مسیر معکوس با WireGuard کار نمی‌کند؛ پروتکل به MASQUE برگردانده شد. دوباره وصل شوید.'
      : 'A reverse hop cannot use WireGuard; the protocol was switched back to MASQUE. Connect again.';
  String get errSocksTimeout => isFa
      ? 'هسته بالا نیامد؛ شبکه را عوض کنید یا حالت را تغییر دهید و دوباره تلاش کنید.'
      : 'The tunnel core did not come up; try another network or mode and connect again.';
  String get errNoTraffic => isFa
      ? 'تونل باز شد ولی ترافیکی عبور نکرد؛ گیت‌وی جواب نمی‌دهد. حالت یا شبکه را عوض کنید.'
      : 'The tunnel opened but carried no traffic; the gateway is not answering. Try another mode or network.';
  String get errHopSlow => isFa
      ? 'Psiphon/Tor در زمان مقرر بالا نیامد؛ شاید در این شبکه مسدود است. حالت معمولی یا شبکهٔ دیگر را امتحان کنید.'
      : 'Psiphon/Tor did not come up in time; it may be blocked on this network. Try Standard mode or another network.';
  String get errCoreExited => isFa
      ? 'هسته ناگهان خاموش شد. گزارش کامل را در بخش عیب‌یابی ببینید.'
      : 'The tunnel core stopped unexpectedly. See the full log in Diagnostics.';
  String get hopRegion => isFa ? 'کشور خروجی Psiphon' : 'Psiphon exit country';
  String get hopCdn => isFa ? 'محدود به CDN (meek)' : 'CDN only (meek)';
  String get hopHttp => isFa ? 'پروکسی HTTP هم بساز' : 'Also serve HTTP CONNECT';
  String get hopHttpHelp => isFa
      ? 'پروکسی HTTP این پرش روی یک پورت جدا باز می‌شود تا برنامه‌هایی که SOCKS5 نمی‌فهمند هم از آن استفاده کنند.'
      : 'The hop also opens an HTTP proxy on its own port, for apps that cannot speak SOCKS5.';
  String get handshakeVia =>
      isFa ? 'دست‌دهی از راه Psiphon' : 'Handshake via Psiphon';
  String get handshakeViaHelp => isFa
      ? 'فقط دست‌دهی HTTP/3 از داخل Psiphon کشور انتخابی انجام می‌شود و بعد اتصال روی خط خودت می‌آید؛ برخلاف مسیر دوم، ترافیک از Psiphon رد نمی‌شود. در اتصال هوشمند آخرین تلاش است.'
      : 'Only the HTTP/3 handshake goes through Psiphon in the picked country, then the connection moves to your own line. Unlike a second hop, no traffic rides Psiphon. In Smart Connect it is the last attempt.';
  String get goolNat64 => isFa ? 'NAT64 برای gool' : 'gool NAT64';
  String get goolNat64Help => isFa
      ? 'خروجی gool از NAT64 عمومی (هلند/بریتانیا/فنلاند/آمریکا) رد می‌شود؛ خودکار یعنی هسته یکی را که با قانون کشور خروجی جور است انتخاب می‌کند. خاموش یعنی اتصال مستقیم.'
      : 'gool exits through a public NAT64 (NL/GB/FI/US); Auto lets the core pick one your exit-country rule accepts. Off dials directly.';
  String get nat64Auto => isFa ? 'خودکار' : 'Auto';
  String get opener => isFa ? 'بازکنندهٔ HTTP/3' : 'HTTP/3 opener';
  String get openerHelp => isFa
      ? 'چیزی که پیش از دست‌دهی HTTP/3 فرستاده می‌شود تا فیلتر جریان را مثل تماس ببیند: خودکار (STUN + QUIC v2)، فقط STUN، فقط QUIC v2، یا هیچ‌کدام.'
      : 'What goes ahead of the HTTP/3 handshake so filters see a call-like flow: Auto (STUN + QUIC v2), STUN only, QUIC v2 only, or nothing.';
  String get openerAuto => isFa ? 'خودکار' : 'Auto';
  String get openerStun => 'STUN';
  String get openerQuicV2 => 'QUIC v2';
  String get masqueSni => isFa ? 'نام‌های SNI برای MASQUE' : 'MASQUE SNI names';
  String get masqueSniHelp => isFa
      ? 'نام‌های سرور در دست‌دهی MASQUE، با کاما جدا کن (مثل www.cloudflare.com). خالی یعنی فهرست خودکار هسته.'
      : 'Server names for the MASQUE handshake, comma-separated (e.g. www.cloudflare.com). Empty keeps the core auto list.';
  String get torUpstream => isFa
      ? 'پروکسی محلی برای Tor (با رمز)'
      : 'Local proxy for Tor (with password)';
  String get torUpstreamHelp => isFa
      ? 'در حالت «فقط Tor» یا Tor معکوس، Tor از این پروکسی SOCKS5 محلی وصل می‌شود: socks5://user:pass@127.0.0.1:1080 — رمز در فضای امن نگه داشته می‌شود و در گزارش‌ها نمی‌آید. اگر پروکسی بیفتد، اتصال قطع می‌شود و مستقیم نمی‌رود.'
      : 'In Tor-only / Tor reverse, Tor dials through this local SOCKS5 proxy: socks5://user:pass@127.0.0.1:1080 — the password stays in secure storage and never appears in logs. If the proxy dies the connection fails; it never falls back to direct.';
  String get errBindInvalid => isFa
      ? 'آدرس گوش‌دادن هسته نامعتبر بود و با پیش‌فرض 127.0.0.1:1819 جایگزین شد. پورت SOCKS را در تنظیمات بررسی کنید.'
      : 'The core listen address was invalid and was replaced with the default 127.0.0.1:1819. Check the SOCKS port in settings.';
  String get errBindInUse => isFa
      ? 'برنامهٔ دیگری روی این پورت گوش می‌دهد؛ آن را ببندید یا پورت SOCKS را عوض کنید.'
      : 'Another program is already listening on this port; stop it or choose another SOCKS port.';
  String get errCertCaptive => isFa
      ? 'گواهی شبکه تأیید نشد — شاید این شبکه اول ورود می‌خواهد (پورتال ورود هتل/فرودگاه). اول در مرورگر وارد شوید، بعد وصل شوید.'
      : 'The network certificate could not be verified — this network may require a login first (captive portal). Sign in in the browser, then connect.';
  String get errUpstreamDown => isFa
      ? 'پروکسی محلی Tor در دسترس نیست؛ اتصال برای امنیت مستقیم نرفت. پروکسی را بررسی کنید یا این گزینه را خاموش کنید.'
      : 'The local Tor proxy is unavailable; for safety the connection did not fall back to direct. Check the proxy or turn this option off.';
  String get diagCoreFeatures => isFa ? 'قابلیت‌های هسته' : 'Core features';
  String get torCountry => isFa ? 'کشور برای دریافت بریج' : 'Bridgedb country';
  String get torCountryHelp => isFa
      ? 'مثل ir — بریج‌های مناسب همان کشور'
      : 'e.g. ir — bridges suited to that country';

  // ── split tunneling ──────────────────────────────────────────────────────
  String get splitPerApp => isFa ? 'تفکیک برنامه‌ها' : 'Per app';
  String get splitPerAppHelp => isFa
      ? 'اندروید خودش تصمیم می‌گیرد کدام برنامه وارد تونل شود؛ برنامه‌های دیگر اینترنت عادی خود را دارند.'
      : 'Android itself decides which apps enter the tunnel; the rest keep their normal internet.';
  String get splitPerAppUnsupported => isFa
      ? 'روی این سیستم‌عامل امکان تفکیک برنامه‌ای نیست (کارت شبکه بسته را می‌بیند، نه برنامه را).'
      : 'This OS cannot split per app: the adapter sees packets, not processes.';
  String get splitDestinations => isFa ? 'تفکیک مقصدها' : 'Per destination';
  String get splitDestinationsHelp => isFa
      ? 'دامنه/آی‌پی/پورت را مستقیم بفرست یا کامل مسدود کن — روی همه سیستم‌عامل‌ها کار می‌کند.'
      : 'Send a domain/IP/port out directly, or refuse it — works on every platform.';
  String get splitDirect => isFa ? 'عبور مستقیم (بدون VPN)' : 'Direct (leave the VPN)';
  String get splitBlock => isFa ? 'مسدود' : 'Block';
  String get splitDirectHint => isFa
      ? 'مثال: bank.ir یا 10.0.0.0/8 یا keyword:tiktok'
      : 'e.g. bank.ir, 10.0.0.0/8 or keyword:tiktok';
  String get splitBlockHint => isFa
      ? 'مثال: ads.example.com یا port:25'
      : 'e.g. ads.example.com or port:25';
  String get splitAdd => isFa ? 'افزودن' : 'Add';
  String get splitPresetPrivate => isFa ? 'شبکه محلی' : 'Local network';
  String get splitPresetPrivateHelp => isFa
      ? 'رنج‌های خصوصی از تونل بیرون بمانند'
      : 'Keep private ranges off the tunnel';
  String get splitPresetSmtp => isFa ? 'پورت ۲۵' : 'Port 25';
  String get splitRuleBad => isFa
      ? 'این قاعده قابل استفاده نیست (فاصله/کاما/خالی)'
      : 'That rule cannot be used (space, comma or empty)';
  String get splitRuleDuplicate => isFa ? 'تکراری است' : 'Already in the list';
  String get splitWindowsNote => isFa
      ? 'در ویندوز فقط قاعده‌های آدرس‌محور (IP/شبکه) روی اینترنت واقعی اثر دارند؛ قاعده‌های نام‌محور در اندروید اعمال می‌شوند.'
      : 'On Windows only address rules (IP/network) really leave the tunnel; name rules apply on Android.';
  String get splitNone => isFa ? 'فعال نیست' : 'Not active';
  String get appSearchEmpty => isFa ? 'برنامه‌ای پیدا نشد' : 'No application found';
  String get appInvert => isFa ? 'برعکس کن' : 'Invert';
  String get systemApps => isFa ? 'برنامه‌های سیستمی' : 'System apps';
  String get splitAppsIncludeHint => isFa
      ? 'فقط همین برنامه‌ها از تونل عبور می‌کنند؛ بقیه با اینترنت عادی.'
      : 'Only these apps go through the tunnel; everything else uses the raw connection.';
  String get splitAppsExcludeHint => isFa
      ? 'همه از تونل عبور می‌کنند جز همین برنامه‌ها.'
      : 'Everything goes through the tunnel except these apps.';
  String get splitAppsOwn => isFa
      ? 'خود VoidrauVPN همیشه از تونل بیرون می‌ماند تا حلقه ایجاد نشود'
      : 'VoidrauVPN itself always stays outside the tunnel (no routing loop)';
  String get splitApplied => isFa
      ? 'قواعد تفکیکی ذخیره شد — برای اعمال، اتصال دوباره لازم است'
      : 'Split rules saved — reconnect to apply them';


  // ── downloads ────────────────────────────────────────────────────────────
  String get downloadsError => isFa ? 'خطا در دریافت لیست نسخه‌ها' : 'Failed to load releases';
  String get retry => isFa ? 'تلاش دوباره' : 'Retry';
  String get getFromBot => isFa ? 'دریافت نسخه جدید از ربات' : 'Get the new build from the bot';
  String get getFromBotHelp => isFa ? 'نسخهٔ جدید را ربات تلگرام برایت می‌فرستد' : 'The Telegram bot sends you the new build';
  String downloadsAssets(int n) => isFa ? '$n فایل' : '$n files';
  String get downloadsTrialLocked => isFa
      ? 'دانلود نسخه‌های جدید فقط برای لایسنس خریداری‌شده فعال است'
      : 'Downloads are available with a paid license only';
  String get settingsLocked => isFa
      ? 'در حالت تست رایگان تنظیمات قفل است — برای تغییر، لایسنس بخرید'
      : 'Settings are locked during the free trial — buy a license to change them';

  // ── license ──────────────────────────────────────────────────────────────
  String get navLicense => isFa ? 'لایسنس' : 'License';
  String get licenseActiveTitle => isFa ? 'لایسنس فعال است' : 'License active';
  String get licenseInactiveTitle => isFa ? 'لایسنس فعال نیست' : 'No active license';
  String get licenseInactiveBody => isFa
      ? 'برای استفاده از VPN ابتدا لایسنس بگیرید — تست رایگان ۲۴ ساعته از طریق ربات تلگرام.'
      : 'Get a license to use the VPN — start with a free 24h trial via the Telegram bot.';
  String get licenseRemaining => isFa ? 'زمان باقی‌مانده' : 'Time remaining';
  String get licensePlan => isFa ? 'پلن' : 'Plan';
  String get licenseRecheck => isFa ? 'بررسی دوباره لایسنس' : 'Re-check license';
  String get licenseTrial => isFa ? 'تست رایگان ۲۴ ساعته (ربات تلگرام)' : 'Free 24h trial (Telegram bot)';
  String get licenseBuy => isFa ? 'خرید لایسنس / شارژ' : 'Buy / top-up license';
  String get licenseKeyLabel => isFa ? 'کد لایسنس' : 'License key';
  String get licenseActivate => isFa ? 'فعال‌سازی' : 'Activate';
  String get licenseOk => isFa ? '✅ لایسنس فعال شد' : '✅ License activated';
  String get licenseBadKey => isFa ? '❌ کد نامعتبر یا منقضی است' : '❌ Invalid or expired key';
  String get licenseSignOut => isFa ? 'خروج از لایسنس' : 'Sign out of license';
  String get licenseReferral => isFa ? 'دعوت دوستان و گرفتن روز هدیه' : 'Invite friends, earn free days';
  String get licenseRequiredToast => isFa
      ? 'لایسنس فعال نیست — از تب «لایسنس» تست رایگان بگیرید'
      : 'No active license — get a free trial from the License tab';
  String get sessionRevoked => isFa
      ? 'نشست این دستگاه حذف شد — دوباره با کد لایسنس وارد شوید'
      : 'This device’s session was removed — sign in again with your key';
  String get sessionRevokedToast => isFa
      ? 'نشست این دستگاه حذف شد — دوباره وارد شوید'
      : 'This device’s session was removed — sign in again';

  // ── sessions ───────────────────────────────────────────────────────────
  String get sessionsTitle => isFa ? 'نشست‌ها' : 'Sessions';
  String get sessionsThisDevice => isFa ? 'این دستگاه' : 'This device';
  String get sessionsInactive => isFa ? 'غیرفعال' : 'Inactive';
  String get sessionsEmpty => isFa
      ? 'هنوز نشستی ثبت نشده است'
      : 'No sessions yet';
  String get sessionsDelete => isFa ? 'حذف' : 'Remove';
  String get sessionsDeleteAllExceptThis => isFa
      ? 'حذف همه به‌جز این دستگاه'
      : 'Remove all except this device';
  String get sessionsManageInBot => isFa
      ? 'مدیریت نشست‌ها در ربات'
      : 'Manage sessions in the bot';
  String get sessionsLastActive => isFa ? 'آخرین فعالیت:' : 'Last active:';
  String get sessionsUnknownDevice => isFa ? 'دستگاه ناشناس' : 'Unknown device';
  String get sessionsDeleteTitle => isFa ? 'حذف نشست؟' : 'Remove session?';
  String get sessionsDeleteAllTitle =>
      isFa ? 'حذف همهٔ نشست‌های دیگر؟' : 'Remove all other sessions?';
  String sessionsDeleteBody(String name) => isFa
      ? 'نشست «$name» حذف می‌شود و آن دستگاه باید دوباره لایسنس را فعال کند.'
      : 'Session “$name” will be removed and that device must activate the license again.';
  String get sessionsDeleteAllBody => isFa
      ? 'همهٔ دستگاه‌های دیگر از لایسنس بیرون انداخته می‌شوند و باید دوباره لایسنس را فعال کنند. این دستگاه فعال می‌ماند.'
      : 'All other devices will be signed out of the license and must activate it again. This device stays active.';
  String get sessionsDeleted => isFa ? 'نشست حذف شد' : 'Session removed';
  String get sessionsDeleteFailed => isFa
      ? 'حذف نشست انجام نشد — دوباره تلاش کنید'
      : 'Could not remove the session — try again';
  String sessionsUpToDevices(int n) => isFa
      ? 'تا ${JalaliDate.toPersianDigits('$n')} دستگاه'
      : 'Up to $n devices';
  String sessionsActiveCount(int active, int max) => isFa
      ? '${JalaliDate.toPersianDigits('$active')} از ${JalaliDate.toPersianDigits('$max')} نشست فعال'
      : '$active of $max active sessions';
  String get sessionLimitTitle => isFa
      ? 'سقف دستگاه‌های این لایسنس پر شده است'
      : 'This license’s device limit is reached';
  String get sessionLimitBody => isFa
      ? 'برای فعال‌سازی این دستگاه، یکی از دستگاه‌های زیر را حذف کنید یا از ربات مدیریت کنید.'
      : 'To activate this device, remove one of the devices below or manage them in the bot.';
  String get sessionLimitRetry => isFa
      ? 'بعد از حذف، دوباره فعال‌سازی را بزنید'
      : 'After removing one, try activating again';

  // ── diagnostics additions ────────────────────────────────────────────────
  String get exitLock => isFa ? 'قفل کشور خروجی در هسته' : 'Core exit lock';
  String get httpProxy => isFa ? 'پروکسی HTTP محلی' : 'Local HTTP proxy';
  String get httpProxyHelp => isFa
      ? 'برای برنامه‌هایی که فقط پروکسی HTTP می‌فهمند'
      : 'For apps that only understand an HTTP proxy';
  String get exitLockHelp => isFa
      ? 'هسته پیش از باز شدن پروکسی، کشور خروجی را بررسی می‌کند تا اسکن دوباره لازم نشود'
      : 'The core checks the exit country before opening the proxy, so fewer re-dials';

  // ── speed & quality metrics ──────────────────────────────────────────────
  String get qualityExcellent => isFa ? 'کیفیت عالی (مناسب گیم و استریم)' : 'Excellent quality (Gaming & 4K)';
  String get qualityGood => isFa ? 'کیفیت خوب (وبگردی سریع و تماس)' : 'Good quality (Fast browsing & Calls)';
  String get qualityFair => isFa ? 'کیفیت معمولی (پینگ متوسط)' : 'Fair quality (Moderate ping)';
  String get qualityPoor => isFa ? 'تاخیر بالا (پینگ ضعیف)' : 'High latency (Poor ping)';
  String get peakSpeed => isFa ? 'رکورد سرعت جلسه' : 'Session Peak Speed';
  String get recheckPing => isFa ? 'تست مجدد پینگ' : 'Re-check ping';

  // ── diagnostics report ───────────────────────────────────────────────────
  String get copyDiagReport => isFa ? 'کپی گزارش کامل سیستم' : 'Copy Full Diagnostics Report';
  String get diagReportCopied => isFa ? 'گزارش عیب‌یابی کپی شد' : 'Diagnostics report copied to clipboard';
  String get dnsLeakTest => isFa ? 'بررسی نشت DNS و IP' : 'DNS & IP Leak Check';

  // ── Xray engine (Android + Windows; iOS has no Xray build) ────────────
  String get xrayTitle => isFa ? 'حالت‌های Xray' : 'Xray modes';
  String get xrayHelp => isFa
      ? 'موتور دوم کنار Aether — روی اندروید و ویندوز. هر حالت جداگانه فعال و خاموش می‌شود و در یک زمان فقط یک تونل باز است. هیچ سرور، ورکر یا کلید آماده‌ای در برنامه نیست.'
      : 'A second engine beside Aether — on Android and Windows. Each mode can be switched on or off separately, and only one tunnel runs at a time. The app ships no server, Worker or key.';
  String get xrayPlatformNote => isFa
      ? 'حالت‌های Xray روی اندروید و ویندوز هستند؛ iOS با همان Aether کار می‌کند.'
      : 'Xray modes run on Android and Windows; iOS keeps using Aether.';

  /// Old name kept for existing callers; the text no longer claims
  /// Android-only (XrayEngine.supported is Android || Windows).
  String get xrayAndroidOnly => xrayPlatformNote;
  String get xrayModeLabel => isFa ? 'حالت Xray' : 'Xray mode';
  String get xrayOff => isFa ? 'خاموش (Aether)' : 'Off (Aether)';
  String get xrayWorker => 'Worker';
  String get xrayWarp => 'WARP';
  String get xrayServerless => isFa ? 'مستقیم (Serverless)' : 'Serverless';
  String get xrayWorkerHelp => isFa
      ? 'VLESS از طریق ورکر کلادفلر خودتان — ورکر با توکن خودتان دیپلوی می‌شود و فقط TCP را رله می‌کند.'
      : 'VLESS through your own Cloudflare Worker — deployed with your own token, TCP relay only.';
  String get xrayWarpHelp => isFa
      ? 'وایرگارد به WARP کلادفلر با حسابی که روی همین دستگاه ثبت می‌شود؛ بدون ورکر. پروکسی‌های UDP هم روی همین حالت سوار می‌شوند.'
      : 'WireGuard to Cloudflare WARP with an account registered on this device; no Worker. UDP proxies ride on this mode.';
  String get xrayServerlessHelp => isFa
      ? 'اتصال مستقیم با فرگمنت TLS و نویز UDP — بدون سرور، بدون MITM و بدون نصب گواهی.'
      : 'Direct connections with TLS fragmentation and UDP noise — no server, no MITM, no certificate install.';
  String get xrayFragment => isFa ? 'فرگمنت TLS' : 'TLS fragment';
  String get xrayFragmentHelp => isFa
      ? 'تقسیم ClientHello به قطعه‌های کوچک'
      : 'Split the ClientHello into small pieces';
  String get xrayNoise => isFa ? 'نویز UDP' : 'UDP noise';
  String get xrayNoiseHelp => isFa
      ? 'بسته‌های نویز تصادفی روی UDP'
      : 'Random noise packets over UDP';
  String get xrayModeSaved =>
      isFa ? 'حالت Xray ذخیره شد' : 'Xray mode saved';
  String get xrayUseServerless =>
      isFa ? 'استفاده از حالت مستقیم' : 'Use Serverless mode';

  // ── setup wizard ───────────────────────────────────────────────────────
  String get wizardToken => isFa ? 'توکن API کلادفلر' : 'Cloudflare API token';
  String get wizardTokenHint =>
      isFa ? 'توکن را اینجا بچسبانید' : 'Paste the token here';
  String get wizardCheckToken =>
      isFa ? 'بررسی توکن و نمایش حساب‌ها' : 'Check token & list accounts';
  String get wizardMakeToken =>
      isFa ? 'ساخت توکن در کلادفلر' : 'Create a token at Cloudflare';
  String get wizardTokenHelp => isFa
      ? 'توکن فقط در حافظهٔ امن گوشی می‌ماند و هرگز در کد، گزارش یا گیت نمی‌رود. برای حذف، «حذف ورکر» را بزنید.'
      : 'The token stays only in the phone’s secure storage and never goes into code, logs or git. Use “Remove Worker” to delete it.';
  String get wizardCheckingToken =>
      isFa ? 'در حال بررسی توکن…' : 'Checking the token…';
  String get wizardAccount => isFa ? 'حساب کلادفلر' : 'Cloudflare account';
  String get wizardFallback =>
      isFa ? 'سایت جایگزین (اختیاری)' : 'Fallback site (optional)';
  String get wizardFallbackHint =>
      isFa ? 'مثلاً example.com' : 'e.g. example.com';
  String get wizardProxyIps =>
      isFa ? 'آی‌پی‌های پروکسی (اختیاری)' : 'Proxy IPs (optional)';
  String get wizardProxyIpsHint => isFa
      ? 'هر خط یک host:port — برای هدف‌های میزبانی‌شده روی کلادفلر'
      : 'One host:port per line — for Cloudflare-hosted targets';
  String get wizardCustomDomain =>
      isFa ? 'دامنهٔ اختصاصی (اختیاری)' : 'Custom domain (optional)';
  String get wizardCustomDomainHint =>
      isFa ? 'مثلاً vpn.example.com' : 'e.g. vpn.example.com';
  String get wizardDeploy => isFa ? 'دیپلوی ورکر' : 'Deploy Worker';
  String get wizardDeploying =>
      isFa ? 'در حال دیپلوی ورکر…' : 'Deploying the Worker…';
  String wizardDeployed(String domain) =>
      isFa ? 'ورکر دیپلوی شد: $domain' : 'Worker deployed: $domain';
  String get wizardDeployedNote => isFa
      ? 'ورکر شما آماده است — حالت Worker را از صفحهٔ اتصال انتخاب کنید.'
      : 'Your Worker is ready — pick Worker mode on the Connect page.';
  String get wizardRemoveWorker =>
      isFa ? 'حذف ورکر (توکن و UUID هم پاک می‌شود)' : 'Remove Worker (also wipes the token and UUID)';
  String get wizardRegisteringWarp =>
      isFa ? 'در حال ثبت حساب WARP…' : 'Registering a WARP account…';
  String get wizardRegisterWarp =>
      isFa ? 'ثبت حساب WARP' : 'Register a WARP account';
  String get wizardReRegisterWarp =>
      isFa ? 'ثبت دوبارهٔ حساب WARP' : 'Re-register the WARP account';
  String get wizardWarpDone =>
      isFa ? 'حساب WARP ثبت شد' : 'WARP account registered';
  String get wizardWarpHelp => isFa
      ? 'کلیدها روی همین دستگاه ساخته می‌شوند؛ کلید خصوصی هرگز از گوشی خارج نمی‌شود و فقط در حافظهٔ امن می‌ماند.'
      : 'Keys are generated on this device; the private key never leaves the phone and stays only in secure storage.';

  // ── chain proxies ──────────────────────────────────────────────────────
  String get chainTitle => isFa ? 'پروکسی‌های زنجیره‌ای' : 'Chain proxies';
  String get chainHelp => isFa
      ? 'لینک پروکسی‌هایی که خودتان وارد می‌کنید، به‌عنوان خروجی اتصال Xray استفاده می‌شوند. برنامه هیچ پروکسی آماده‌ای ندارد.'
      : 'Proxy links you enter yourself, used as the exit of an Xray connection. The app ships no proxy.';
  String get chainUdpNote => isFa
      ? 'پروکسی‌های UDP (وایرگارد / Hysteria2) فقط روی WARP سوار می‌شوند؛ ورکر فقط TCP رله می‌کند و Serverless اصلاً زنجیره ندارد.'
      : 'UDP proxies (WireGuard / Hysteria2) ride on WARP only; the Worker relays TCP only and Serverless has no chain at all.';
  String get chainHint => isFa
      ? 'لینک را بچسبانید: vless:// ،vmess:// ،trojan:// ،ss:// ،socks:// ،http:// ،wireguard:// ،hysteria2:// یا فایل کانفیگ وایرگارد'
      : 'Paste a link: vless://, vmess://, trojan://, ss://, socks://, http://, wireguard://, hysteria2://, or a WireGuard config file';
  String get chainAdd => isFa ? 'افزودن' : 'Add';
  String get chainPaste => isFa ? 'چسباندن' : 'Paste';
  String chainAdded(int n) =>
      isFa ? '$n پروکسی اضافه شد' : '$n prox${n == 1 ? 'y' : 'ies'} added';
  String get chainInvalid =>
      isFa ? 'لینک پشتیبانی نمی‌شود' : 'Link not supported';
  String get chainEmpty =>
      isFa ? 'هنوز پروکسی‌ای اضافه نشده است.' : 'No proxy added yet.';
  String get chainUdpOnly =>
      isFa ? 'فقط UDP — فقط روی WARP' : 'UDP only — WARP only';
  String get chainUseAsExit =>
      isFa ? 'استفاده به‌عنوان خروجی' : 'Use as exit';

  String get cancel => isFa ? 'لغو' : 'Cancel';

  // ── UI overhaul v1.6.0 ─────────────────────────────────────────────────
  String get licenseNoInternet => isFa
      ? 'به اینترنت وصل نیستید — اتصال را بررسی کنید و دوباره تلاش کنید'
      : 'No internet — check your connection and try again';
  String get licenseEnterKey =>
      isFa ? 'اول کد لایسنس را وارد کنید' : 'Enter your license key first';
  String get xrayTimedOut => isFa
      ? 'Xray در زمان مقرر بالا نیامد'
      : 'Xray did not come up in time';
  String get xrayNoTraffic => isFa
      ? 'تونل Xray باز شد ولی ترافیکی عبور نکرد'
      : 'The Xray tunnel opened but carried no traffic';
  String get watchdogStalled => isFa
      ? 'تونل متوقف شد — اتصال مجدد…'
      : 'Tunnel stalled — reconnecting…';
  String get linkOpenFailed =>
      isFa ? 'باز کردن لینک ممکن نشد' : 'Could not open the link';

  // ── setup wizard errors (mapped from CloudflareException codes) ─────────
  String get wizardTokenRequired =>
      isFa ? 'توکن API را وارد کنید' : 'Enter your API token';
  String get wizardGlobalKey => isFa
      ? 'این کلید عمومی API است؛ به‌جای آن یک توکن API بسازید (دکمهٔ بالا).'
      : 'That looks like the Global API Key. Create an API token instead (button above).';
  String get wizardTokenInvalid => isFa
      ? 'این شبیه توکن API کلادفلر نیست؛ خود توکن را کپی کنید.'
      : "That doesn't look like a Cloudflare API token. Copy the token itself.";
  String get wizardApiFailed => isFa
      ? 'خطای Cloudflare — توکن و دسترسی‌های آن را بررسی کنید'
      : 'Cloudflare API error — check the token and its permissions';
  String get wizardNetworkFailed => isFa
      ? 'به اینترنت وصل نیستید — اتصال را بررسی کنید'
      : 'No internet — check your connection';
  String get wizardDomainAttachFailed => isFa
      ? 'نتوانستیم دامنه را وصل کنیم؛ دامنه باید زون همین حساب باشد'
      : 'Could not attach the domain; it must be a zone on this account';
  String get wizardGenericFailed =>
      isFa ? 'عملیات ناموفق بود — دوباره تلاش کنید' : 'Something failed — try again';
  String get wizardDisconnectWorker =>
      isFa ? 'قطع اتصال ورکر' : 'Disconnect Worker';
  String get wizardDisconnectTitle =>
      isFa ? 'اتصال ورکر قطع شود؟' : 'Disconnect the Worker?';
  String get wizardDisconnectBody => isFa
      ? 'توکن و UUID از این دستگاه پاک می‌شود. ورکرِ دیپلوی‌شده روی حساب کلادفلر شما باقی می‌ماند؛ می‌توانید بعداً دوباره وصل شوید یا از داشبورد کلادفلر حذفش کنید.'
      : 'The token and UUID will be removed from this device. The deployed Worker stays on your Cloudflare account; you can reconnect later or delete it from the Cloudflare dashboard.';
  String get wizardDisconnected =>
      isFa ? 'اتصال ورکر قطع شد' : 'Worker disconnected';

  // ── diagnostics ────────────────────────────────────────────────────────
  String testConnectionOk(int ms) =>
      isFa ? 'وصل است — $ms میلی‌ثانیه' : 'Connected — $ms ms';
  String get testConnectionFailed =>
      isFa ? 'تست اتصال ناموفق بود' : 'Connection test failed';
  String get endpointAuto => isFa ? 'خودکار' : 'Automatic';
  String get logFilterAll => isFa ? 'همه' : 'All';
  String get logFilterErrors => isFa ? 'خطاها' : 'Errors';

  /// Localised engine phase label (drawer footer, diagnostics grid).
  String phaseLabel(String phaseName) {
    final faMap = {
      'disconnected': 'قطع',
      'preparing': 'آماده‌سازی',
      'scanning': 'در حال اسکن…',
      'connecting': 'در حال اتصال…',
      'connected': 'متصل',
      'reconnecting': 'اتصال مجدد…',
      'disconnecting': 'در حال قطع…',
      'error': 'خطا',
    };
    final enMap = {
      'disconnected': 'Disconnected',
      'preparing': 'Preparing',
      'scanning': 'Scanning…',
      'connecting': 'Connecting…',
      'connected': 'Connected',
      'reconnecting': 'Reconnecting…',
      'disconnecting': 'Disconnecting…',
      'error': 'Error',
    };
    return (isFa ? faMap : enMap)[phaseName] ?? phaseName;
  }

  // ── sessions ───────────────────────────────────────────────────────────
  String sessionsActiveUnknown(int active) => isFa
      ? '${JalaliDate.toPersianDigits('$active')} نشست فعال · سقف دستگاه نامشخص'
      : '$active active sessions · device limit unknown';
  String get platformAndroid => isFa ? 'اندروید' : 'Android';
  String get platformWindows => isFa ? 'ویندوز' : 'Windows';
  String get platformIos => isFa ? 'آیفون' : 'iPhone';
  String get platformUnknown => isFa ? 'نامشخص' : 'Unknown';

  // ── reset defaults ─────────────────────────────────────────────────────
  String get resetConfirmTitle =>
      isFa ? 'بازنشانی تنظیمات؟' : 'Reset settings?';
  String get resetConfirmBody => isFa
      ? 'همهٔ تنظیمات به پیش‌فرض برمی‌گردد، به‌جز تنظیمات Xray و ورکر/WARP شما که حفظ می‌شود.'
      : 'All settings return to their defaults, except your Xray and Worker/WARP setup, which is kept.';
  String get resetDone =>
      isFa ? 'تنظیمات بازنشانی شد' : 'Settings reset';

  // ── mode cards (one-line benefits) ─────────────────────────────────────
  String get xrayOffBenefit =>
      isFa ? 'موتور Aether مثل قبل' : 'Aether engine as before';
  String get xrayWorkerBenefit =>
      isFa ? 'VLESS از ورکر خودتان' : 'VLESS via your own Worker';
  String get xrayWarpBenefit =>
      isFa ? 'وایرگارد به WARP، بدون ورکر' : 'WireGuard to WARP, no Worker';
  String get xrayServerlessBenefit =>
      isFa ? 'مستقیم، بدون سرور' : 'Direct, no server';
  String get protoSmartBenefit => isFa
      ? 'خودکار؛ بهترین مسیر را انتخاب می‌کند'
      : 'Automatic — picks the best route';
  String get protoMasqueBenefit =>
      isFa ? 'پروتکل مدرن MASQUE' : 'Modern MASQUE protocol';
  String get protoWgBenefit =>
      isFa ? 'سریع و کم‌مصرف برای ایران' : 'Fast and light on data for Iran';
  String get protoGoolBenefit =>
      isFa ? 'عبور از فیلترینگ سنگین' : 'Heavy-filter bypass';
  String get protoMimBenefit =>
      isFa ? 'دو لایه استتار' : 'Double obfuscation';
  String get modeCardsTitle =>
      isFa ? 'حالت اتصال' : 'Connection mode';
  String get protocolCardsTitle => isFa ? 'پروتکل' : 'Protocol';

  // ── connected hero card ────────────────────────────────────────────────
  String get liveNow => isFa ? 'زنده' : 'Live';

  // ── license page (progress ring + sessions preview) ────────────────────
  String get licenseDevicesUsed =>
      isFa ? 'دستگاه‌های فعال' : 'Devices in use';
  String get licenseSessionsPreview =>
      isFa ? 'نشست‌های فعال' : 'Active sessions';

  // ── sectioned settings ─────────────────────────────────────────────────
  String get sectionConnection => isFa ? 'اتصال' : 'Connection';
  String get sectionExitCountry => isFa ? 'کشور خروجی' : 'Exit country';

  // ── country picker (Psiphon / Tor exit country, UAC-style) ────────────
  String get countrySearch => isFa ? 'جست‌وجوی کشور' : 'Search country';
  String get countryAutomatic => isFa ? 'خودکار' : 'Automatic';
  String get countryAutomaticPsiphon => isFa
      ? 'سایفون بهترین خروجی در دسترس را انتخاب می‌کند'
      : 'Psiphon picks the best available exit';
  String get countryAutomaticTor => isFa
      ? 'تور بهترین خروجی در دسترس را انتخاب می‌کند'
      : 'Tor picks the best available exit';
  String get countryRecommended => isFa ? 'پیشنهادی' : 'Recommended';
  String get countryAll => isFa ? 'همه کشورها' : 'All countries';
  String get countryChoose => isFa ? 'انتخاب کشور' : 'Choose country';
  String get chainSecretSaveFailed => isFa
      ? 'ذخیرهٔ امن لینک پروکسی ناموفق بود؛ تنظیمات ذخیره نشد تا اطلاعات پروکسی از بین نرود.'
      : 'Secure storage refused a proxy link; settings were not saved, so its credentials are not lost.';
  String get countryPingNote => isFa
      ? 'زمان کنار هر کشور، آخرین رفت‌وبرگشت واقعی درخواست HTTP از تونلی است که از همان کشور خارج شده (پینگ ICMP نیست)؛ «—» یعنی هنوز اندازه‌گیری نشده.'
      : 'The time beside each country is the last real HTTP request round trip through a tunnel that exited there (not an ICMP ping); "—" means not measured yet.';
  String countryExit(String code, bool psiphon) => isFa
      ? '$code • خروجی ${psiphon ? 'Psiphon' : 'Tor'}'
      : '$code • ${psiphon ? 'Psiphon' : 'Tor'} exit';
  String get countrySelectedNext => isFa
      ? 'برای اتصال بعدی انتخاب شد'
      : 'Selected for the next connection';
  String countryReconnecting(String name) =>
      isFa ? 'در حال اتصال مجدد به $name…' : 'Reconnecting to $name…';
  String get torExitCountry => isFa ? 'کشور خروجی Tor' : 'Tor exit country';
  String get torExitFast => isFa ? 'سریع‌ترین نزدیک' : 'Fastest nearby';
  String get torExitFastHelp => isFa
      ? 'خروجی‌های نزدیک و پرظرفیت (DE · NL · CH · AT · FR · SE · PL · GB)'
      : 'Nearby, well-provisioned exits (DE · NL · CH · AT · FR · SE · PL · GB)';
  String get torExitNote => isFa
      ? 'تور کنترل مستقیم خروجی ندارد؛ کشور انتخاب‌شده با جست‌وجوی دوبارهٔ تونل اعمال می‌شود و چون راه‌اندازی Tor کند است، ممکن است چند دقیقه طول بکشد.'
      : 'Tor has no direct exit control; the picked country is enforced by re-dialling, and because Tor bootstrap is slow it can take minutes.';
  String get exitCountryUnknown => isFa ? 'کشور نامشخص' : 'Unknown country';

  // ── chain-hop routing (the hop carries the device traffic) ────────────
  /// The hop never served traffic: the tunnel is up but the device path
  /// (the hop) is not. Named with the hop so the user retries the right thing.
  String hopNotReady(String hop) => isFa
      ? '$hop بالا نیامد؛ شاید در این شبکه مسدود است. حالت معمولی یا شبکهٔ دیگر را امتحان کنید.'
      : '$hop did not come up; it may be blocked on this network. Try Standard mode or another network.';

  /// Spinner subtitle while the chain hop is still starting.
  String hopWaiting(String hop) =>
      isFa ? 'در حال آماده‌سازی $hop…' : 'Starting $hop…';

  /// Caption under the picker: what the picked country controls (chain).
  String hopTopologyChain(String hop) => isFa
      ? 'زنجیره‌ای — ترافیک از $hop می‌گذرد؛ خروجی نهایی همان کشور انتخاب‌شده است'
      : 'Chained — traffic goes through $hop; the final exit is the picked country';

  /// Caption under the picker: what the picked country controls (only).
  String hopTopologyOnly(String hop) => isFa
      ? 'فقط $hop — بدون WARP؛ خروجی همان کشور انتخاب‌شده است'
      : '$hop only — no WARP; the exit is the picked country';

  /// Reverse mode: the picked country is NOT the exit — the exit stays
  /// WARP. Shown instead of the picker, with the way out.
  String hopReverseNote(String hop) => isFa
      ? 'در مسیر معکوس، خروجی نهایی تونل WARP است؛ $hop فقط تونل را حمل می‌کند. برای انتخاب کشور، «زنجیره‌ای» یا «فقط $hop» را انتخاب کنید.'
      : 'With a reverse hop the final exit is the WARP tunnel; $hop only carries it. Choose the chained or standalone mode for a country exit.';

  // ── phase 6: strings moved out of the UI files ─────────────────────────
  // Language names are endonyms: identical in both locales, kept here so
  // lib/ui stays free of inline Persian.
  String get langSystem => isFa ? 'سیستم' : 'System';
  String get langEnglish => 'English';
  String get langPersian => 'فارسی';
  String get iosInstallNote => isFa
      ? 'نصب و به‌روزرسانی نسخهٔ iOS فقط از TestFlight یا App Store انجام می‌شود؛ فایل APK یا EXE روی آیفون نصب نمی‌شود.'
      : 'Install and update iOS builds using TestFlight or the App Store, not APK/EXE downloads.';
  String channelIdLine(String handle, String url) => isFa
      ? 'آیدی کانال: $handle — $url'
      : 'Channel ID: $handle — $url';
  String channelId(String handle) =>
      isFa ? 'آیدی کانال: $handle' : 'Channel ID: $handle';

  String licenseKeyPasted(String masked) => isFa
      ? 'کد لایسنس جای‌گذاری شد: $masked'
      : 'License key pasted: $masked';
  String licenseKeyDetected(String masked) => isFa
      ? 'کد لایسنس پیدا و جای‌گذاری شد: $masked'
      : 'License key detected: $masked';
  String get licenseKeyNotInClipboard => isFa
      ? 'کد معتبری در کلیپ‌بورد پیدا نشد'
      : 'No valid license key found in clipboard';
  String get licenseKeyNotInClipboardFormat => isFa
      ? 'کد لایسنس معتبری در کلیپ‌بورد یافت نشد (فرمت: VDRV-XXXXXXXX-XXXXXXXX-XXXXXXXX-XXXXXXXX؛ کدهای قدیمی VDRV-XXXX-XXXX-XXXX هم پذیرفته می‌شوند)'
      : 'No valid key found in clipboard (format: VDRV-XXXXXXXX-XXXXXXXX-XXXXXXXX-XXXXXXXX; legacy VDRV-XXXX-XXXX-XXXX keys also work)';
  String get licensePlanPaid =>
      isFa ? 'خریداری‌شده ویژه ⭐️' : 'Paid Premium';
  String get licensePlanTrial => isFa ? 'تست رایگان موقت 🎁' : 'Free Trial';
  String get licenseStatusUpdated => isFa
      ? 'وضعیت لایسنس با موفقیت بررسی شد'
      : 'License status updated';
  String get licenseKeyCopied =>
      isFa ? 'کد لایسنس کپی شد' : 'License key copied';
  String licenseExpiryLine(String date) =>
      isFa ? 'تاریخ انقضا: $date' : 'Expiry: $date';
  String get paste => isFa ? 'چسباندن' : 'Paste';
  String get pasteFromClipboard =>
      isFa ? 'چسباندن از حافظه' : 'Paste from clipboard';

  String get licenseGateTitle =>
      isFa ? '🔐 فعال‌سازی لایسنس VoidrauVPN' : '🔐 Activate VoidrauVPN';
  String get licenseGateBody => isFa
      ? 'برای استفاده از شبکه و اتصال، کد لایسنس خود را وارد نمایید.\n'
          'تست رایگان ۲۴ ساعته و خرید لایسنس از طریق ربات تلگرام انجام می‌شود.'
      : 'Enter your license key to connect.\n'
          'Free 24h trial and licenses are available via the Telegram bot.';
  String get enterApp => isFa ? 'ورود به برنامه' : 'Enter application';
  String get recheckStoredLicense =>
      isFa ? 'بررسی دوباره آخرین لایسنس' : 'Re-check stored license';
  String get getTrialOrBuyInBot => isFa
      ? 'دریافت تست رایگان یا خرید از ربات'
      : 'Get Free Trial / Buy in Bot';

  String get sessionsOfflineSaved => isFa
      ? 'به اینترنت وصل نیستید — آخرین وضعیت ذخیره‌شده نمایش داده می‌شود'
      : 'No internet — showing the last saved state';

  String get aboutIosInstallNote => isFa
      ? 'نصب و به‌روزرسانی iOS از طریق TestFlight یا App Store انجام می‌شود.'
      : 'iOS installation and updates are managed by TestFlight or the App Store.';
  String aboutChannelOnly(String handle) => isFa
      ? 'تمام نسخه‌های جدید، فایل نصبی و توضیحات انتشار فقط در کانال تلگرام منتشر می‌شود: $handle'
      : 'All new builds, installers and release notes are published only on the Telegram channel: $handle';
  String get aboutPrivacyTitle => isFa ? 'حریم خصوصی VPN' : 'VPN privacy';
  String get aboutPrivacyBody => isFa
      ? 'ترافیک از تونل Cloudflare WARP عبور می‌کند؛ سرویس‌دهنده آدرس IP و درخواست‌های اتصال شما را دریافت می‌کند. کلیدهای اتصال در فضای خصوصی افزونه و تنظیمات روی دستگاه نگه‌داری می‌شوند. تست اتصال با Cloudflare، Mozilla و Google و تشخیص IP با Cloudflare و در صورت نیاز ip-api انجام می‌شود. این بررسی‌ها IP خروجی شما را به مقصد می‌فرستند. گزارش‌ها در حافظهٔ اپ هستند مگر آن‌ها را کپی و به اشتراک بگذارید. این اپ وابستگی رسمی به Cloudflare ندارد.'
      : 'Traffic uses Cloudflare WARP; the provider receives your IP and connection requests. Connection keys are stored in the extension’s private container and preferences on-device. Connectivity checks contact Cloudflare, Mozilla and Google; exit-IP checks contact Cloudflare and, if needed, ip-api. Those checks reveal your exit IP to their recipients. App diagnostics stay in memory unless you copy/share them. This app is not affiliated with Cloudflare.';
  String get openSourceLicenses =>
      isFa ? 'مجوزهای متن‌باز' : 'Open-source licenses';

  String forceGetNewBuild(String handle, String url) => isFa
      ? 'برای دریافت نسخه جدید به کانال تلگرام مراجعه کنید:\n$handle\n$url'
      : 'Get the new build from the Telegram channel:\n$handle\n$url';
}

