/// Single source of truth for the product identity: name, release channel and
/// the links the UI is allowed to show.
///
/// Only VoidrauVPN links live here. The tunnel *core* binary is treated as a
/// black box (it is launched through `AETHER_*` environment variables, which is
/// its own interface) — nothing in the UI advertises any other project.
///
/// The updater checks GitHub Releases internally to know a new version exists,
/// but the UI never shows the repository link — all user-facing update
/// messages point to the official Telegram channel.
class AppInfo {
  static const appName = 'VoidrauVPN';

  /// Injected by the release workflow (`--dart-define=VOIDRAU_VERSION=...`).
  static const version =
      String.fromEnvironment('VOIDRAU_VERSION', defaultValue: '1.10.1');

  /// Version of the bundled tunnel core. Resolved from the same dart-define
  /// the release workflow uses (`VOIDRAU_AETHER_VERSION`): 2.5.0 normally,
  /// 2.3.0 for the legacy Android build — so About and Diagnostics always
  /// show the core that actually shipped, never a hardcoded guess.
  static const core =
      String.fromEnvironment('VOIDRAU_AETHER_VERSION', defaultValue: '2.5.0');

  static const socksHost = '127.0.0.1';
  static const socksPort = 1819;

  /// Internal release repository — used only for version checking, never shown in UI.
  static const owner = 'AnishtayiN';
  static const repo = 'vpn';
  static const repoUrl = 'https://github.com/AnishtayiN/vpn';
  static const releasesUrl = 'https://github.com/AnishtayiN/vpn/releases';

  /// Official channel — install instructions and release notes are posted here.
  /// This is the only link shown to the user when an update is available.
  static const telegramHandle = '@Voidrau';
  static const telegramUrl = 'https://t.me/Voidrau';
  static const botUsername = 'VoidRauBot';
  static const botUrl = 'https://t.me/$botUsername';

  /// Build a validated Telegram deep link for the bot's `/start` payload.
  static String botStartUrl(String payload) =>
      '$botUrl?start=${Uri.encodeComponent(payload)}';
}
