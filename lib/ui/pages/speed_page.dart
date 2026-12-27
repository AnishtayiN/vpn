import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../models/engine_state.dart';
import '../../models/settings.dart';
import '../../services/license_service.dart';
import '../../services/vpn_controller.dart';
import '../../theme/voidrau_theme.dart';
import '../widgets/rate_sparkline.dart';

/// Where a "slow VPN" complaint gets fixed.
///
/// Three quarters of the answer live in the core: the tier it detects from the
/// CPU and RAM sets the TCP window each connection advertises, and that window
/// divided by the round trip is the ceiling on a download. The rest is the
/// packet size the device sends and a handful of timeouts. Everything here is
/// applied on the next dial, and the page says so instead of pretending a
/// running tunnel changed underneath the user.
class SpeedPage extends StatefulWidget {
  const SpeedPage({super.key, required this.controller});
  final VpnController controller;

  @override
  State<SpeedPage> createState() => _SpeedPageState();
}

class _SpeedPageState extends State<SpeedPage> {
  double _peakDown = 0;
  double _peakUp = 0;
  bool _wasConnected = false;

  /// Valid number edits persist 600 ms after the last keystroke (the
  /// Config page pattern), so leaving the page without pressing "done"
  /// no longer loses them.
  Timer? _persistDebounce;

  @override
  void initState() {
    super.initState();
    final c = widget.controller;
    _wasConnected = c.snapshot.phase == EnginePhase.connected;
    if (_wasConnected) {
      for (final v in c.rate.downHistory) {
        if (v > _peakDown) _peakDown = v;
      }
      for (final v in c.rate.upHistory) {
        if (v > _peakUp) _peakUp = v;
      }
    }
    c.addListener(_trackPeaks);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_trackPeaks);
    // Flush a pending edit instead of dropping it with the timer.
    if (_persistDebounce?.isActive ?? false) {
      _persistDebounce!.cancel();
      widget.controller.persist();
    }
    super.dispose();
  }

  void _persistSoon() {
    _persistDebounce?.cancel();
    _persistDebounce = Timer(
        const Duration(milliseconds: 600), () => widget.controller.persist());
  }

  /// Session peaks only. The graph history itself comes from
  /// the rate meter's down/up history, appended per real rate
  /// sample — this page used to append on every controller notify, so
  /// log lines and other ticks stretched/compressed the time axis.
  /// Peaks reset when the tunnel disconnects, so a new session does not
  /// inherit the previous session's peak.
  void _trackPeaks() {
    final c = widget.controller;
    final connected = c.snapshot.phase == EnginePhase.connected;
    if (!connected) {
      if (_wasConnected) {
        _peakDown = 0;
        _peakUp = 0;
      }
      _wasConnected = false;
      return;
    }
    _wasConnected = true;
    final rate = c.rate;
    if (!rate.hasSample) return;
    if (rate.downBytesPerSec > _peakDown) _peakDown = rate.downBytesPerSec;
    if (rate.upBytesPerSec > _peakUp) _peakUp = rate.upBytesPerSec;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final s = c.s;
    final st = c.settings;
    // Same paywall as Config/Settings: trial/referral users can watch
    // live traffic but cannot change performance settings here either.
    final locked = !LicenseService.instance.isPaid;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 40),
          children: [
            Text(s.speedTitle,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text(s.speedHelp,
                style: TextStyle(
                    color: VoidrauTheme.mutedOf(context), height: 1.45)),
            if (locked) ...[
              const SizedBox(height: 8),
              Text(s.settingsLocked,
                  style: Theme.of(context).textTheme.bodySmall),
            ],
            const SizedBox(height: 16),
            _traffic(c, s),
            const SizedBox(height: 14),
            _quality(c, s),
            const SizedBox(height: 18),
            _lockedWhen(locked, _profile(c, s, st)),
            const SizedBox(height: 18),
            _lockedWhen(locked, _packets(c, s, st)),
            const SizedBox(height: 18),
            _lockedWhen(locked, _switches(c, s, st)),
          ],
        );
      },
    );
  }

  /// Inert + dimmed while [locked] (IgnorePointer, so ListView drags
  /// still scroll — same pattern as the Config page sections).
  Widget _lockedWhen(bool locked, Widget child) => IgnorePointer(
        ignoring: locked,
        child: Opacity(opacity: locked ? 0.55 : 1, child: child),
      );

  // ── connection quality & peak ─────────────────────────────────────────────

  Widget _quality(VpnController c, S s) {
    final ping = c.snapshot.pingMs;
    final connected = c.snapshot.phase == EnginePhase.connected;
    if (!connected || ping == null) return const SizedBox.shrink();

    final Color color;
    final String label;
    final IconData icon;

    if (ping < 70) {
      color = VoidrauColors.cyan;
      label = s.qualityExcellent;
      icon = Icons.check_circle_outline_rounded;
    } else if (ping < 130) {
      color = const Color(0xFF64FFDA);
      label = s.qualityGood;
      icon = Icons.sentiment_satisfied_alt_rounded;
    } else if (ping < 220) {
      color = const Color(0xFFFFD166);
      label = s.qualityFair;
      icon = Icons.sentiment_neutral_rounded;
    } else {
      color = VoidrauColors.coral;
      label = s.qualityPoor;
      icon = Icons.report_problem_outlined;
    }

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
              Text(
                '$ping ms',
                style: const TextStyle(
                  fontFamily: 'Consolas', fontFamilyFallback: ['monospace'],
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                ),
              ),
            ],
          ),
          if (_peakDown > 0 || _peakUp > 0) ...[
            const Divider(height: 18),
            Row(
              children: [
                Text(
                  '${s.peakSpeed}:',
                  style: TextStyle(
                      color: VoidrauTheme.mutedOf(context), fontSize: 12),
                ),
                const Spacer(),
                if (_peakDown > 0)
                  Text(
                    '↓ ${_rate(_peakDown)}',
                    style: const TextStyle(
                      color: VoidrauColors.cyan,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                if (_peakDown > 0 && _peakUp > 0)
                  Text('  ·  ',
                    style: TextStyle(color: VoidrauTheme.mutedOf(context))),
                if (_peakUp > 0)
                  Text(
                    '↑ ${_rate(_peakUp)}',
                    style: const TextStyle(
                      color: VoidrauColors.coral,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // ── live meter ───────────────────────────────────────────────────────────

  Widget _traffic(VpnController c, S s) {
    final rate = c.rate;
    final connected = c.snapshot.phase == EnginePhase.connected;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(s.liveSpeed,
                  style: TextStyle(
                      color: VoidrauTheme.mutedOf(context),
                      fontWeight: FontWeight.w600)),
              const Spacer(),
              Text(connected ? s.active : s.ready,
                  style: TextStyle(
                    fontSize: 12,
                    color: connected
                        ? VoidrauColors.cyan
                        : VoidrauTheme.mutedOf(context),
                  )),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _big(
                  '↓',
                  _rate(rate.downBytesPerSec),
                  '${s.download} · ${_bytes(c.snapshot.downloadBytes)}',
                  VoidrauColors.cyan,
                ),
              ),
              Expanded(
                child: _big(
                  '↑',
                  _rate(rate.upBytesPerSec),
                  '${s.upload} · ${_bytes(c.snapshot.uploadBytes)}',
                  VoidrauColors.coral,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          RateSparkline(down: c.rate.downHistory, up: c.rate.upHistory),
        ],
      ),
    );
  }

  Widget _big(String arrow, String value, String caption, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$arrow $value',
          style: TextStyle(
              fontSize: 22, fontWeight: FontWeight.w800, color: color),
        ),
        const SizedBox(height: 2),
        Text(caption,
            style: TextStyle(
                fontSize: 11, color: VoidrauTheme.mutedOf(context))),
      ],
    );
  }

  // ── performance profile ──────────────────────────────────────────────────

  Widget _profile(VpnController c, S s, VpnSettings st) {
    final descriptions = {
      PerfProfile.eco: s.perfEcoHelp,
      PerfProfile.auto: s.perfAutoHelp,
      PerfProfile.turbo: s.perfTurboHelp,
      PerfProfile.extreme: s.perfExtremeHelp,
    };
    final labels = {
      PerfProfile.eco: s.perfEco,
      PerfProfile.auto: s.perfAuto,
      PerfProfile.turbo: s.perfTurbo,
      PerfProfile.extreme: s.perfExtreme,
    };
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.speed_rounded, color: VoidrauColors.cyan, size: 20),
          const SizedBox(height: 8),
          // An iOS packet-tunnel extension cannot use the big buffers, and the
          // native side pins the tier there: offering the choice would be a lie.
          if (Platform.isIOS)
            Text(s.perfIosNote,
                style: TextStyle(
                    color: VoidrauTheme.mutedOf(context), height: 1.4))
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: PerfProfile.values
                  .map((p) => ChoiceChip(
                        label: Text(labels[p]!),
                        selected: st.perf == p,
                        onSelected: (_) async {
                          await c.setPerf(p);
                          if (c.snapshot.phase == EnginePhase.connected) {
                            c.notifyToast(s.perfApplied);
                          }
                        },
                      ))
                  .toList(),
            ),
            const SizedBox(height: 10),
            Text(descriptions[st.perf]!,
                style: TextStyle(
                    color: VoidrauTheme.mutedOf(context), height: 1.4)),
          ],
          if (c.snapshot.phase == EnginePhase.connected)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: FilledButton.tonalIcon(
                onPressed: c.busy ? null : c.applyAndReconnect,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(s.applyNow),
              ),
            ),
        ],
      ),
    );
  }

  // ── MTU + TCP ────────────────────────────────────────────────────────────

  Widget _packets(VpnController c, S s, VpnSettings st) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.straighten_rounded,
              color: VoidrauColors.cyan, size: 20),
          const SizedBox(height: 8),
          _number(c, s, 'MTU', st.deviceMtu, s.mtuHelp, (v) {
            st.tunMtu = v;
          }, min: 1280, max: 9000),
          _number(c, s, s.coreMtuLabel, st.coreMtu, s.coreMtuHelp, (v) {
            st.coreMtu = v;
          }, min: 0, max: 1500),
          const Divider(height: 24),
          Text(s.tcpTuning,
              style: TextStyle(
                  color: VoidrauTheme.mutedOf(context),
                  fontWeight: FontWeight.w600)),
          _number(c, s, s.tcpConnect, st.tcpConnectSecs, null, (v) {
            st.tcpConnectSecs = v;
          }, min: 5, max: 120),
          _number(c, s, s.tcpKeepalive, st.tcpKeepaliveSecs, null, (v) {
            st.tcpKeepaliveSecs = v;
          }, min: 10, max: 600),
          _number(c, s, s.halfClose, st.halfCloseSecs, null, (v) {
            st.halfCloseSecs = v;
          }, min: 5, max: 300),
        ],
      ),
    );
  }

  Widget _switches(VpnController c, S s, VpnSettings st) {
    return _card(
      child: Column(
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: st.quicV2,
            title: Text(s.quicV2),
            subtitle: Text(s.quicV2Help),
            onChanged: (v) {
              st.quicV2 = v;
              c.persist();
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: st.ech,
            title: Text(s.ech),
            subtitle: Text(s.echHelp),
            onChanged: (v) {
              st.ech = v;
              c.persist();
            },
          ),
        ],
      ),
    );
  }

  // ── helpers ──────────────────────────────────────────────────────────────

  Widget _number(
    VpnController c,
    S s,
    String label,
    int value,
    String? help,
    ValueChanged<int> onChanged, {
    required int min,
    required int max,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: _SyncedNumberField(
        label: label,
        value: value,
        help: help,
        min: min,
        max: max,
        isFa: s.isFa,
        onChanged: onChanged,
        onPersistSoon: _persistSoon,
        onPersistNow: () {
          _persistDebounce?.cancel();
          c.persist();
        },
      ),
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: VoidrauTheme.surfaceOf(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: VoidrauTheme.lineOf(context)),
      ),
      child: child,
    );
  }

  static String _rate(double bytesPerSec) {
    if (bytesPerSec < 1024) return '${bytesPerSec.round()} B/s';
    if (bytesPerSec < 1024 * 1024) {
      return '${(bytesPerSec / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }

  static String _bytes(int bytes) {
    if (bytes <= 0) return '0';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var v = bytes.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 10 || i == 0 ? 0 : 1)} ${units[i]}';
  }
}

/// A numeric settings field with its own controller, synced to the stored
/// [value] whenever it changes elsewhere (reset, another page) while the
/// field is not being edited.
///
/// Typing never stores a clamped guess: an in-range value is stored (and
/// debounce-persisted by the caller) as soon as it parses, an out-of-range
/// or empty value stores nothing and is flagged with error text on blur /
/// submit. The old per-keystroke clamp stored e.g. 1024 while the field
/// still showed "2".
class _SyncedNumberField extends StatefulWidget {
  const _SyncedNumberField({
    required this.label,
    required this.value,
    required this.help,
    required this.min,
    required this.max,
    required this.isFa,
    required this.onChanged,
    required this.onPersistSoon,
    required this.onPersistNow,
  });

  final String label;
  final int value;
  final String? help;
  final int min;
  final int max;
  final bool isFa;
  final ValueChanged<int> onChanged;
  final VoidCallback onPersistSoon;
  final VoidCallback onPersistNow;

  @override
  State<_SyncedNumberField> createState() => _SyncedNumberFieldState();
}

class _SyncedNumberFieldState extends State<_SyncedNumberField> {
  late final TextEditingController _controller;
  final FocusNode _focus = FocusNode();
  bool _showError = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.value}');
    _focus.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(_SyncedNumberField old) {
    super.didUpdateWidget(old);
    // External change (reset / another page): follow it, unless the user
    // is mid-edit in this field — never clobber their typing.
    if (!_focus.hasFocus && _controller.text != '${widget.value}') {
      _controller.text = '${widget.value}';
      _showError = false;
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  int? get _parsed => int.tryParse(_controller.text.trim());

  bool get _valid {
    final n = _parsed;
    return n != null && n >= widget.min && n <= widget.max;
  }

  void _onFocusChange() {
    if (_focus.hasFocus) return;
    // Blur: validate, and persist a valid value even without "done".
    if (_valid) {
      widget.onChanged(_parsed!);
      widget.onPersistSoon();
      if (_showError) setState(() => _showError = false);
    } else if (!_showError) {
      setState(() => _showError = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: _controller,
      focusNode: _focus,
      keyboardType: TextInputType.number,
      // Numbers are LTR even in the Persian UI.
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.help,
        helperMaxLines: 3,
        errorText: _showError
            ? S(widget.isFa ? 'fa' : 'en')
                .numberRangeError(widget.min, widget.max)
            : null,
        isDense: true,
        filled: true,
        fillColor: VoidrauTheme.surfaceOf(context),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onChanged: (v) {
        final n = int.tryParse(v.trim());
        if (n != null && n >= widget.min && n <= widget.max) {
          widget.onChanged(n);
          widget.onPersistSoon();
          if (_showError) setState(() => _showError = false);
        }
        // Out of range / empty: store nothing; blur/submit shows why.
      },
      onFieldSubmitted: (_) {
        if (_valid) {
          widget.onChanged(_parsed!);
          widget.onPersistNow();
          if (_showError) setState(() => _showError = false);
        } else {
          setState(() => _showError = true);
        }
      },
    );
  }
}
