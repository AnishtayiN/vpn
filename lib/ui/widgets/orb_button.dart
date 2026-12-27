import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/engine_state.dart';
import '../../theme/voidrau_theme.dart';

class OrbButton extends StatefulWidget {
  const OrbButton({
    super.key,
    required this.phase,
    required this.label,
    required this.hint,
    required this.onTap,
    this.mercury = true,
    this.size = 250,
    this.focusNode,
  });

  final EnginePhase phase;
  final String label;
  final String hint;
  final VoidCallback onTap;
  final bool mercury;

  /// Responsive diameter (C2): the Connect page passes
  /// `min(250, width * 0.62)` so the orb never overflows small screens,
  /// landscape, or large text scales.
  final double size;

  /// Optional external focus node (Phase 8): the orb is keyboard
  /// activatable (Enter/Space while focused), so a caller — or a test —
  /// may own the node. Null uses an internal one.
  final FocusNode? focusNode;

  @override
  State<OrbButton> createState() => _OrbButtonState();
}

class _OrbButtonState extends State<OrbButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  /// Phase-change gradient transition (improvement 9): the orb's palette is
  /// lerped from the old phase's colors to the new one's over 400 ms
  /// instead of cutting hard. All palettes are normalised to three entries
  /// so the lerp is index-wise.
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 400),
  );
  late List<Color> _fromColors = _palette(widget.phase);
  late List<Color> _toColors = _palette(widget.phase);

  bool _pressed = false;
  bool _focused = false;

  /// Internal focus node, used only when the caller passes none. Always
  /// created/disposed by this state; an external node stays the caller's.
  final FocusNode _ownFocusNode = FocusNode(debugLabel: 'OrbButton');
  FocusNode get _focusNode => widget.focusNode ?? _ownFocusNode;

  /// Phase 8: Enter/Space activate the orb while it has keyboard focus
  /// (desktop/web, switch access). Key-down only, so holding Space does
  /// not toggle the tunnel repeatedly on key repeat.
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      widget.onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static List<Color> _palette(EnginePhase phase) {
    switch (phase) {
      case EnginePhase.error:
        return const [Color(0xFFFF6B74), Color(0xFF761527), Color(0xFF761527)];
      case EnginePhase.connected:
        return const [Color(0xFF2AE5F5), Color(0xFF0867E8), Color(0xFF082E83)];
      case EnginePhase.connecting:
      case EnginePhase.scanning:
      case EnginePhase.reconnecting:
      case EnginePhase.preparing:
        return const [
          VoidrauColors.cyan,
          VoidrauColors.violet,
          VoidrauColors.blue,
        ];
      case EnginePhase.disconnected:
      case EnginePhase.disconnecting:
        return const [Color(0xFFFF7680), Color(0xFF9D152C), Color(0xFF9D152C)];
    }
  }

  /// C1: `letterSpacing` breaks Arabic-script joining, so Persian labels
  /// ('اتصال' / 'قطع اتصال') get 0 spacing; Latin labels keep the 1.4
  /// tracking that makes them look spaced-out.
  static bool _isArabicScript(String text) => RegExp(
        r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
      ).hasMatch(text);

  @override
  void initState() {
    super.initState();
    _updateAnimation();
  }

  @override
  void didUpdateWidget(covariant OrbButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.phase != widget.phase) {
      _fromColors = _currentColors;
      _toColors = _palette(widget.phase);
      _fade.forward(from: 0);
      _updateAnimation();
    }
  }

  /// The palette currently on screen (the lerp's live value).
  List<Color> get _currentColors => List.generate(
        3,
        (i) => Color.lerp(_fromColors[i], _toColors[i], _fade.value)!,
      );

  /// Phase 6: repeat() only while a transition is in flight (busy, or the
  /// brief disconnecting). Connected is the steady state the user stares
  /// at for hours — it used to animate at 60 fps with two blur masks per
  /// frame; now it freezes on the last frame (after the 400 ms palette
  /// fade) like disconnected/error already did.
  void _updateAnimation() {
    final live = switch (widget.phase) {
      EnginePhase.connecting ||
      EnginePhase.scanning ||
      EnginePhase.reconnecting ||
      EnginePhase.preparing ||
      EnginePhase.disconnecting =>
        true,
      EnginePhase.connected ||
      EnginePhase.disconnected ||
      EnginePhase.error =>
        false,
    };
    if (live) {
      _c.repeat();
    } else {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _fade.dispose();
    _ownFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connected = widget.phase == EnginePhase.connected;
    final busy = widget.phase == EnginePhase.connecting ||
        widget.phase == EnginePhase.scanning ||
        widget.phase == EnginePhase.reconnecting ||
        widget.phase == EnginePhase.preparing;

    final arabic = _isArabicScript(widget.label);
    final inner = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          connected ? Icons.shield : Icons.power_settings_new,
          size: 42,
          color: Colors.white,
        ),
        const SizedBox(height: 10),
        Text(
          widget.label,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 20,
            // C1: no tracking on Persian, 1.4 only for Latin.
            letterSpacing: arabic ? 0 : 1.4,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          widget.hint,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.78),
            fontSize: 13,
          ),
        ),
      ],
    );

    return Semantics(
      button: true,
      label: '${widget.label}. ${widget.hint}',
      onTap: widget.onTap,
      // Phase 6: isolate the orb's repaint (glow shadow + mercury blurs)
      // from the rest of the Connect page while it animates.
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: Listenable.merge([_c, _fade]),
          builder: (context, _) {
            final colors = _currentColors;
            return Focus(
              focusNode: _focusNode,
              onKeyEvent: _onKeyEvent,
              onFocusChange: (focused) =>
                  setState(() => _focused = focused),
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.mediumImpact();
                  widget.onTap();
                },
                onTapDown: (_) => setState(() => _pressed = true),
                onTapUp: (_) => setState(() => _pressed = false),
                onTapCancel: () => setState(() => _pressed = false),
                child: AnimatedScale(
                  scale: _pressed ? 0.93 : 1.0,
                  duration: const Duration(milliseconds: 120),
                  child: SizedBox(
                    width: widget.size,
                    height: widget.size,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        // Phase 8: visible ring while keyboard-focused.
                        border: _focused
                            ? Border.all(color: Colors.white, width: 3)
                            : null,
                        gradient: SweepGradient(
                          colors: [...colors, colors.first],
                          transform: busy
                              ? GradientRotation(_c.value * 6.283)
                              : const GradientRotation(-0.6),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: (connected
                                    ? VoidrauColors.cyan
                                    : VoidrauColors.coral)
                                .withValues(alpha: 0.35),
                            blurRadius: 42,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: widget.mercury
                                  ? [
                                      colors[(_c.value * colors.length).floor() %
                                          colors.length],
                                      colors.last,
                                      colors.first,
                                    ]
                                  : colors,
                            ),
                          ),
                          child: widget.mercury
                              ? CustomPaint(
                                  painter:
                                      _MercuryPainter(t: _c.value, colors: colors),
                                  child: inner,
                                )
                              : inner,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _MercuryPainter extends CustomPainter {
  _MercuryPainter({required this.t, required this.colors});

  final double t;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.shortestSide / 2;
    final highlight = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.4),
        colors: [
          Colors.white.withValues(alpha: 0.35),
          colors.first.withValues(alpha: 0.12),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: c, radius: r));
    canvas.drawCircle(c, r, highlight);
    final blob = Paint()
      ..color = colors.last.withValues(alpha: 0.28)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18);
    canvas.drawCircle(
      Offset(
        c.dx + math.sin(t * math.pi * 2) * r * 0.22,
        c.dy + math.cos(t * math.pi * 2.4) * r * 0.18,
      ),
      r * 0.46,
      blob,
    );
    final blob2 = Paint()
      ..color = colors.first.withValues(alpha: 0.22)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14);
    canvas.drawCircle(
      Offset(
        c.dx + math.cos(t * math.pi * 2.7) * r * 0.2,
        c.dy + math.sin(t * math.pi * 1.7) * r * 0.16,
      ),
      r * 0.32,
      blob2,
    );
  }

  @override
  bool shouldRepaint(covariant _MercuryPainter old) =>
      old.t != t || old.colors != colors;
}
