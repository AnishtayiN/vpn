import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_info.dart';
import '../l10n/strings.dart';
import '../models/settings.dart';
import '../services/links.dart';
import '../models/engine_state.dart';
import '../services/license_service.dart';
import '../services/vpn_controller.dart';
import '../theme/voidrau_theme.dart';
import 'pages/about_page.dart';
import 'pages/config_page.dart';
import 'pages/connect_page.dart';
import 'pages/diagnostics_page.dart';
import 'pages/license_page.dart';
import 'pages/settings_page.dart';
import 'pages/speed_page.dart';
import 'pages/split_page.dart';
import 'widgets/telegram_button.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});
  final VpnController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int index = 0;

  /// Guards the "still scanning?" dialog: the controller publishes
  /// [VpnController.exitPrompt] and the shell turns it into exactly one dialog.
  bool _asking = false;
  bool _exitPromptScheduled = false;

  /// Guards the "what's new" dialog the same way: shown once per
  /// pending notice (first launch after an update / core refresh).
  bool _whatsNewScheduled = false;

  @override
  void initState() {
    super.initState();
    // Toasts are consumed in a controller listener, not in build: build
    // can run several times before the post-frame callback clears the
    // toast, which scheduled the same SnackBar more than once.
    widget.controller.addListener(_consumeToast);
    // A toast set before this shell existed still gets shown once.
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumeToast());
    // Show WireGuard hint on first launch (or until "Don't show again" is checked).
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowWgHint());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_consumeToast);
    super.dispose();
  }

  /// Takes the pending toast (clearing it BEFORE showing, so a rebuild or
  /// a second notify cannot schedule it again) and shows it once.
  void _consumeToast() {
    final c = widget.controller;
    final toast = c.toast;
    if (toast == null || toast.isEmpty) return;
    c.toast = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(toast)));
    });
  }

  Future<void> _maybeShowWgHint() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final dontShow = prefs.getBool('wgHintDontShow') ?? false;
      if (dontShow) return;
      if (!mounted) return;
      final c = widget.controller;
      final s = c.s;
      bool dontShowChecked = false;

      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (context, setState) {
              return AlertDialog(
                title: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: VoidrauColors.cyan.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.bolt_rounded,
                          color: VoidrauColors.cyan, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(s.wgHintTitle,
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                    ),
                  ],
                ),
                content: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: VoidrauTheme.surfaceOf(context),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: VoidrauTheme.lineOf(context)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.public,
                                size: 14,
                                color: VoidrauTheme.mutedOf(context)),
                            const SizedBox(width: 6),
                            Text(
                              s.isFa ? 'پیش‌فرض: هر کشوری (Any Country)' : 'Default: Any Country',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: VoidrauTheme.mutedOf(context)),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(s.wgHintBody, style: const TextStyle(height: 1.6, fontSize: 13.5)),
                      const SizedBox(height: 16),
                      InkWell(
                        onTap: () {
                          setState(() => dontShowChecked = !dontShowChecked);
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Row(
                          children: [
                            Checkbox(
                              value: dontShowChecked,
                              onChanged: (v) {
                                setState(() => dontShowChecked = v ?? false);
                              },
                            ),
                            Expanded(child: Text(s.wgHintDontShow)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () async {
                      if (dontShowChecked) {
                        await prefs.setBool('wgHintDontShow', true);
                      }
                      if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                    },
                    child: Text(s.wgHintSkip),
                  ),
                  // M12: trial/referral users cannot change the protocol
                  // (Config/Settings are locked for them), so offering to
                  // apply WireGuard here would promise what the app refuses.
                  if (LicenseService.instance.isPaid)
                  FilledButton.icon(
                    onPressed: () async {
                      // Apply WireGuard protocol
                      c.settings.protocol = Protocol.wg;
                      await c.persist();
                      if (dontShowChecked) {
                        await prefs.setBool('wgHintDontShow', true);
                      }
                      // Guard the *dialog* context with its own mounted flag:
                      // the State's `mounted` is unrelated to dialogContext.
                      if (dialogContext.mounted) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          SnackBar(content: Text(s.wgHintApplied)),
                        );
                        Navigator.of(dialogContext).pop();
                      }
                    },
                    icon: const Icon(Icons.bolt_rounded, size: 18),
                    label: Text(s.wgHintUseWg),
                  ),
                ],
              );
            },
          );
        },
      );
      // If user dismissed without checking "Don't show again", we do NOT save the flag,
      // so next app launch it will show again — exactly as requested.
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final s = c.s;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final titles = [
          s.navConnect,
          s.navConfig,
          s.navSpeed,
          s.navSplit,
          s.navSettings,
          s.navDiag,
          s.navAbout,
          s.navLicense,
        ];
        if (c.exitPrompt && !_asking && !_exitPromptScheduled) {
          _exitPromptScheduled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _exitPromptScheduled = false;
            _askAboutExit(c, s);
          });
        }
        if (c.whatsNewPending &&
            !c.blocked &&
            !_whatsNewScheduled &&
            c.remoteConfig.flag('whatsNew', defaultValue: true)) {
          _whatsNewScheduled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _whatsNewScheduled = false;
            _showWhatsNew(c, s);
          });
        }
        return Scaffold(
          drawer: _Drawer(
            s: s,
            index: index,
            version: c.update?.current ?? AppInfo.version,
            hasUpdate: c.update?.available == true,
            phase: c.snapshot.phase,
            onSelect: (i) {
              // Config & Settings are paid-only: trial/referral users cannot
              // enter them at all (user request).
              if ((i == 1 || i == 4) && !LicenseService.instance.isPaid) {
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(s.settingsLocked),
                ));
                return;
              }
              setState(() => index = i);
              Navigator.pop(context);
            },
          ),
          appBar: AppBar(
            title: Text(titles[index]),
            actions: [
              // Top-right Telegram mark: opens the official channel, where new
              // versions and their notes are published.
              Center(
                child: TelegramButton(
                  tooltip: '${s.telegram} · ${AppInfo.telegramHandle}',
                  onPressed: () =>
                      Links.openTelegramChecked(context, s.linkOpenFailed),
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
          body: IndexedStack(
            index: index,
            children: [
              ConnectPage(
                controller: c,
                onShowDiagnostics: () => setState(() => index = 5),
              ),
              ConfigPage(
                controller: c,
                // Split already has its own tab (index 3); Config's split
                // button switches to it instead of pushing a second copy.
                onShowSplit: () => setState(() => index = 3),
              ),
              SpeedPage(controller: c),
              SplitPage(controller: c),
              SettingsPage(controller: c),
              DiagnosticsPage(controller: c),
              AboutPage(controller: c),
              VoidrauLicensePage(onChanged: () => setState(() {})),
            ],
          ),
        );
      },
    );
  }

  /// The exit-country search has been running longer than the user's patience
  /// setting (3 minutes by default), so the app asks instead of spinning on:
  /// keep looking for a foreign exit, or take the Iranian one that already
  /// worked. Dismissing the dialog counts as "keep looking".
  Future<void> _askAboutExit(VpnController c, S s) async {
    if (!mounted || _asking) return;
    setState(() => _asking = true);
    final body = c.exitPromptBody;
    final rule = c.exitFilterLabel;
    final keep = s.exitKeepScanning;
    final iran = s.exitUseIran;
    final title = s.exitPromptTitle(rule);
    NavigatorState? dialogNavigator;
    // The search keeps running behind the question. If it lands on an exit the
    // user wants while they are still reading, the dialog must get out of the
    // way instead of asking about a problem that no longer exists.
    void onProgress() {
      if (c.exitPrompt) return;
      dialogNavigator?.pop();
    }

    c.addListener(onProgress);
    try {
      final choice = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) {
          dialogNavigator = Navigator.of(dialogContext);
          return AlertDialog(
            title: Text(title, style: const TextStyle(fontSize: 17)),
            content: SingleChildScrollView(child: Text(body)),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(keep),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(iran),
              ),
            ],
          );
        },
      );
      if (!mounted) return;
      // Removed before acting on the answer: both handlers notify listeners,
      // and a stale listener would pop whatever route comes next.
      c.removeListener(onProgress);
      if (choice == true) {
        await c.acceptBlockedExit();
      } else {
        await c.keepSearchingForExit();
      }
    } finally {
      c.removeListener(onProgress);
      if (mounted) setState(() => _asking = false);
    }
  }

  /// The post-update "what's new" notice: version + changelog, once,
  /// dismissed for good by the button (or by tapping outside — the
  /// dismissal is recorded either way, so it never nags twice).
  Future<void> _showWhatsNew(VpnController c, S s) async {
    if (!mounted || !c.whatsNewPending) return;
    final version = c.coreVersion.isNotEmpty &&
            c.update?.latest == c.coreVersion
        ? c.coreVersion
        : AppInfo.version;
    final notes = c.whatsNewNotes.trim();
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => AlertDialog(
        title: Text(s.whatsNewTitle(version),
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: SingleChildScrollView(
          child: Text(
            notes.isEmpty ? s.updateAvailable : notes,
            style: const TextStyle(height: 1.6, fontSize: 13.5),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(s.whatsNewDismiss),
          ),
        ],
      ),
    );
    await c.dismissWhatsNew();
  }
}

class _Drawer extends StatelessWidget {
  const _Drawer({
    required this.s,
    required this.index,
    required this.onSelect,
    required this.version,
    required this.hasUpdate,
    required this.phase,
  });

  final S s;
  final int index;
  final ValueChanged<int> onSelect;
  final String version;
  final bool hasUpdate;
  final EnginePhase phase;

  @override
  Widget build(BuildContext context) {
    Widget item(int i, IconData icon, String label,
        {bool badge = false, bool lockable = false}) {
      final showLock = lockable && !LicenseService.instance.isPaid;
      final active = index == i;
      return ListTile(
        selected: active,
        leading: showLock
            ? const Icon(Icons.lock_outline_rounded, color: VoidrauColors.coral)
            : Icon(icon,
                color: active
                    ? VoidrauColors.cyan
                    : VoidrauTheme.mutedOf(context)),
        title: Text(label),
        trailing: badge
            ? const CircleAvatar(
                radius: 10,
                backgroundColor: VoidrauColors.coral,
                child: Text('1', style: TextStyle(fontSize: 11, color: Colors.white)),
              )
            : null,
        onTap: () => onSelect(i),
      );
    }

    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            ListTile(
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset('assets/branding/icon.png', width: 44, height: 44),
              ),
              title: Text(s.appName, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(s.brandSubtitle),
            ),
            const Divider(),
            item(0, Icons.shield_outlined, s.navConnect),
            item(1, Icons.tune, s.navConfig, lockable: true),
            item(2, Icons.speed_rounded, s.navSpeed),
            item(3, Icons.alt_route_rounded, s.navSplit),
            item(4, Icons.settings_outlined, s.navSettings, badge: hasUpdate, lockable: true),
            item(5, Icons.terminal, s.navDiag),
            item(6, Icons.info_outline, s.navAbout),
            item(7, Icons.verified_user_outlined, s.navLicense),
            const Spacer(),
            const Divider(),
            ListTile(
              leading: TelegramButton(
                size: 30,
                onPressed: () =>
                    Links.openTelegramChecked(context, s.linkOpenFailed),
              ),
              title: const Text(AppInfo.telegramHandle),
              subtitle: Text(s.telegram),
              onTap: () =>
                  Links.openTelegramChecked(context, s.linkOpenFailed),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Text(
                    s.phaseLabel(phase.name),
                    style: TextStyle(color: VoidrauTheme.mutedOf(context)),
                  ),
                  const Spacer(),
                  Text('v$version',
                      style: TextStyle(color: VoidrauTheme.mutedOf(context))),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
