import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import 'star_balance_pill.dart';

/// Gemeinsame Level-Complete-Ansicht: Ergebnis-Panel, Konfetti, Sterne, Buttons.
class LevelCompleteOverlay extends StatefulWidget {
  const LevelCompleteOverlay({
    super.key,
    required this.title,
    required this.actions,
    this.primaryAction,
    this.ratingStars = 0,
    this.earnedStars = 0,
    this.fallbackSubtitle,
    this.onReady,
  });

  final String title;

  /// 1–3 Qualitäts-Sterne, die nacheinander erscheinen.
  final int ratingStars;

  /// Verdiente Wallet-Sterne (+N). 0 = keine Anzeige (z.B. Daily-Aufgabe).
  final int earnedStars;

  /// Wenn weder Rating noch Earn: Fallback-Text.
  final String? fallbackSubtitle;

  /// Optionaler Hero-CTA oben (z. B. „Als Puzzle spielen“).
  final Widget? primaryAction;

  /// Untere Aktionen — bei 2+ Stück nebeneinander (Speichern | Fertig).
  final List<Widget> actions;

  /// Nach Fade-in + Stern-Reveal + Earn-Count (Buttons sichtbar).
  final VoidCallback? onReady;

  @override
  State<LevelCompleteOverlay> createState() => LevelCompleteOverlayState();
}

class LevelCompleteOverlayState extends State<LevelCompleteOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _fade;
  late final AnimationController _confetti;
  late final AnimationController _stars;
  late final AnimationController _earn;
  late final AnimationController _panelPulse;
  late final Animation<double> _fadeAnim;
  late final Animation<double> _scaleAnim;
  late final Animation<double> _earnAnim;
  bool _showActions = false;
  bool _showEarn = false;
  bool _dismissing = false;

  int get _rating => widget.ratingStars.clamp(0, 3);
  int get _earned => widget.earnedStars.clamp(0, 999);

  @override
  void initState() {
    super.initState();
    _fade = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _confetti = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    )..repeat();
    final starMs = _rating <= 0 ? 1 : (420 + _rating * 380);
    _stars = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: starMs),
    );
    _earn = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 720),
    );
    _panelPulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);
    _fadeAnim = CurvedAnimation(parent: _fade, curve: Curves.easeOutCubic);
    _scaleAnim = Tween<double>(begin: 0.88, end: 1.0).animate(
      CurvedAnimation(parent: _fade, curve: Curves.easeOutBack),
    );
    _earnAnim = CurvedAnimation(parent: _earn, curve: Curves.easeOutCubic);
    _runIntro();
  }

  Future<void> _runIntro() async {
    await _fade.forward();
    if (!mounted) return;

    if (_rating > 0) {
      await _stars.forward();
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 180));
      if (!mounted) return;
    }

    if (_earned > 0) {
      setState(() => _showEarn = true);
      HapticFeedback.lightImpact();
      await _earn.forward();
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 160));
      if (!mounted) return;
    }

    setState(() => _showActions = true);
    widget.onReady?.call();
  }

  /// Sanft ausblenden, dann [true] zurückgeben.
  Future<void> fadeOut() async {
    if (_dismissing) return;
    _dismissing = true;
    if (mounted) setState(() => _showActions = false);
    await _fade.reverse();
  }

  @override
  void dispose() {
    _fade.dispose();
    _confetti.dispose();
    _stars.dispose();
    _earn.dispose();
    _panelPulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final tStrings = AppStrings.of(context);
    final maxPanelW = landscape ? 460.0 : 380.0;

    return AnimatedBuilder(
      animation: Listenable.merge([
        _fade,
        _confetti,
        _stars,
        _earn,
        _panelPulse,
      ]),
      builder: (context, _) {
        final t = _fadeAnim.value;
        final earnCount = _showEarn
            ? (_earned * _earnAnim.value).round().clamp(0, _earned)
            : 0;
        final earnOpacity = _showEarn ? _earnAnim.value.clamp(0.0, 1.0) : 0.0;
        final glowBoost = 0.55 + 0.45 * _panelPulse.value;

        return Opacity(
          opacity: t,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(
                color: Colors.black.withValues(alpha: 0.55 * t),
              ),
              IgnorePointer(
                child: _ConfettiRain(
                  progress: _confetti.value,
                  intensity: t,
                ),
              ),
              SafeArea(
                child: Center(
                  child: Transform.scale(
                    scale: _scaleAnim.value,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: maxPanelW,
                        maxHeight: size.height * (landscape ? 0.92 : 0.88),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: landscape ? 24 : 18,
                          vertical: landscape ? 12 : 16,
                        ),
                        child: _LevelCompletePanel(
                          glowBoost: glowBoost,
                          child: SingleChildScrollView(
                            physics: const BouncingScrollPhysics(),
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                landscape ? 22 : 20,
                                landscape ? 20 : 22,
                                landscape ? 22 : 20,
                                landscape ? 18 : 20,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    widget.title,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: const Color(0xFFFFD56A),
                                      fontSize: landscape ? 30 : 34,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.0,
                                      height: 1.1,
                                      shadows: [
                                        Shadow(
                                          color: const Color(0xFFFFD56A)
                                              .withValues(alpha: 0.45),
                                          blurRadius: 16,
                                        ),
                                        const Shadow(
                                          color: Color(0xAA000000),
                                          blurRadius: 8,
                                          offset: Offset(0, 2),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (_rating > 0) ...[
                                    SizedBox(height: landscape ? 16 : 20),
                                    _StarResultStage(
                                      count: _rating,
                                      progress: _stars.value,
                                      compact: landscape,
                                    ),
                                  ],
                                  if (_earned > 0) ...[
                                    SizedBox(height: landscape ? 12 : 14),
                                    Opacity(
                                      opacity: earnOpacity,
                                      child: Transform.translate(
                                        offset: Offset(0, 10 * (1 - earnOpacity)),
                                        child: Transform.scale(
                                          scale: 0.9 + 0.1 * earnOpacity,
                                          child: _EarnRewardChip(
                                            count: earnCount,
                                            label: tStrings
                                                .youEarnedStars(earnCount),
                                            compact: landscape,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ] else if (_rating <= 0 &&
                                      (widget.fallbackSubtitle ?? '')
                                          .isNotEmpty) ...[
                                    const SizedBox(height: 12),
                                    Text(
                                      widget.fallbackSubtitle!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: Colors.white
                                            .withValues(alpha: 0.92),
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                        shadows: const [
                                          Shadow(
                                            color: Color(0xAA000000),
                                            blurRadius: 8,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                  AnimatedOpacity(
                                    opacity: _showActions ? 1 : 0,
                                    duration: const Duration(milliseconds: 280),
                                    child: IgnorePointer(
                                      ignoring: !_showActions,
                                      child: Padding(
                                        padding: EdgeInsets.only(
                                          top: landscape ? 18 : 22,
                                        ),
                                        child: _LevelCompleteActions(
                                          primaryAction: widget.primaryAction,
                                          actions: widget.actions,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Oben optional Hero-CTA, darunter Aktionen untereinander (volle Breite).
class _LevelCompleteActions extends StatelessWidget {
  const _LevelCompleteActions({
    required this.actions,
    this.primaryAction,
  });

  final Widget? primaryAction;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final stacked = <Widget>[
      if (primaryAction != null) primaryAction!,
      ...actions,
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < stacked.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          stacked[i],
        ],
      ],
    );
  }
}

/// Spiel-Ergebnis-Rahmen: dunkler Verlauf, Goldrand, Glow.
class _LevelCompletePanel extends StatelessWidget {
  const _LevelCompletePanel({
    required this.child,
    required this.glowBoost,
  });

  final Widget child;
  final double glowBoost;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFFFD56A).withValues(alpha: 0.22 * glowBoost),
            blurRadius: 28,
            spreadRadius: 1,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: Stack(
          children: [
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xFF243A58),
                      Color(0xFF15263D),
                      Color(0xFF0E1A2C),
                    ],
                    stops: [0.0, 0.55, 1.0],
                  ),
                ),
              ),
            ),
            Positioned(
              top: -40,
              left: -20,
              right: -20,
              height: 120,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFFFFD56A).withValues(alpha: 0.18),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _PanelSparklePainter(progress: glowBoost),
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(28),
                border: Border.all(
                  color: const Color(0xFFFFE7A0).withValues(alpha: 0.88),
                  width: 1.6,
                ),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.white.withValues(alpha: 0.10),
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.18),
                  ],
                  stops: const [0.0, 0.22, 1.0],
                ),
              ),
              child: child,
            ),
          ],
        ),
      ),
    );
  }
}

class _PanelSparklePainter extends CustomPainter {
  _PanelSparklePainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < 14; i++) {
      final seed = i * 17.3;
      final x = (math.sin(seed) * 0.5 + 0.5) * size.width;
      final y = (math.cos(seed * 1.3) * 0.5 + 0.5) * size.height * 0.7;
      final twinkle = 0.25 + 0.75 * ((math.sin(progress * math.pi * 2 + seed) + 1) / 2);
      paint.color = Color.fromRGBO(255, 236, 170, 0.12 + 0.18 * twinkle);
      canvas.drawCircle(Offset(x, y), 1.2 + (i % 3) * 0.6, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _PanelSparklePainter oldDelegate) =>
      oldDelegate.progress != progress;
}

/// Podium mit Sockeln — Sterne poppen nacheinander rein.
class _StarResultStage extends StatelessWidget {
  const _StarResultStage({
    required this.count,
    required this.progress,
    this.compact = false,
  });

  final int count;
  final double progress;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final starSize = compact ? 64.0 : 76.0;
    final gap = compact ? 10.0 : 14.0;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.28),
            Colors.black.withValues(alpha: 0.12),
          ],
        ),
        border: Border.all(
          color: const Color(0xFFFFD56A).withValues(alpha: 0.28),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 14 : 18,
          vertical: compact ? 12 : 16,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) SizedBox(width: gap),
              _StarSlot(
                index: i,
                count: count,
                progress: progress,
                size: starSize,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StarSlot extends StatelessWidget {
  const _StarSlot({
    required this.index,
    required this.count,
    required this.progress,
    required this.size,
  });

  final int index;
  final int count;
  final double progress;
  final double size;

  @override
  Widget build(BuildContext context) {
    final slot = 1.0 / count;
    final start = index * slot * 0.9;
    final local = ((progress - start) / (slot * 0.85)).clamp(0.0, 1.0);
    final pop = Curves.easeOutBack.transform(local);
    final glow = Curves.easeOut.transform(local);

    return SizedBox(
      width: size,
      height: size + 10,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          Positioned(
            bottom: 0,
            child: Container(
              width: size * 0.72,
              height: 10,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: LinearGradient(
                  colors: [
                    const Color(0xFFFFD56A).withValues(alpha: 0.15 + 0.35 * glow),
                    const Color(0xFFFFD56A).withValues(alpha: 0.05),
                  ],
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFFFFD56A)
                        .withValues(alpha: 0.25 * glow),
                    blurRadius: 12,
                    spreadRadius: 1,
                  ),
                ],
              ),
            ),
          ),
          Opacity(
            opacity: local <= 0 ? 0 : (local * 4).clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(0, (1 - pop) * 28),
              child: Transform.scale(
                scale: 0.45 + 0.55 * pop,
                child: Transform.rotate(
                  angle: (1 - pop) * math.pi * 1.4,
                  child: Image.asset(
                    StarBalancePill.asset,
                    width: size,
                    height: size,
                    filterQuality: FilterQuality.high,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EarnRewardChip extends StatelessWidget {
  const _EarnRewardChip({
    required this.count,
    required this.label,
    this.compact = false,
  });

  final int count;
  final String label;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0x33FFE7A0),
            Color(0x22FFD56A),
            Color(0x18E0A93A),
          ],
        ),
        border: Border.all(
          color: const Color(0xFFFFD56A).withValues(alpha: 0.55),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 14 : 16,
          vertical: compact ? 10 : 12,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              StarBalancePill.asset,
              width: compact ? 28 : 32,
              height: compact ? 28 : 32,
              filterQuality: FilterQuality.medium,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '+$count',
                    style: TextStyle(
                      color: const Color(0xFFFFF4C8),
                      fontSize: compact ? 26 : 30,
                      fontWeight: FontWeight.w900,
                      height: 1.0,
                      letterSpacing: 0.6,
                      shadows: [
                        Shadow(
                          color: const Color(0xFFFFD56A).withValues(alpha: 0.45),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    label,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.9),
                      fontSize: compact ? 13 : 14,
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConfettiRain extends StatelessWidget {
  const _ConfettiRain({
    required this.progress,
    required this.intensity,
  });

  final double progress;
  final double intensity;

  static const _colors = <Color>[
    Color(0xFFFFD56A),
    Color(0xFFFF85A1),
    Color(0xFFC9A6FF),
    Color(0xFF6EE0FF),
    Color(0xFFB6F5C8),
    Color(0xFFFFB347),
    Color(0xFFFF6B9D),
  ];

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Stack(
      children: List.generate(42, (i) {
        final seed = i * 19.7;
        final x = ((math.sin(seed) * 0.5 + 0.5) + i * 0.017) % 1.0;
        final speed = 0.55 + (i % 7) * 0.08;
        final drift = math.sin(progress * math.pi * 2 + seed) * 18;
        final y = ((progress * speed) + (i * 0.07)) % 1.15 - 0.08;
        final pieceSize = 5.0 + (i % 5) * 2.4;
        final spin = progress * (4 + i % 5) + seed;
        final opacity =
            (intensity * (0.55 + (i % 4) * 0.1)).clamp(0.0, 0.95);

        return Positioned(
          left: size.width * x + drift,
          top: size.height * y,
          child: Opacity(
            opacity: opacity,
            child: Transform.rotate(
              angle: spin,
              child: i.isEven
                  ? Icon(
                      Icons.auto_awesome_rounded,
                      size: pieceSize,
                      color: _colors[i % _colors.length],
                    )
                  : Container(
                      width: pieceSize * 0.7,
                      height: pieceSize * 1.15,
                      decoration: BoxDecoration(
                        color: _colors[i % _colors.length],
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
            ),
          ),
        );
      }),
    );
  }
}

/// Spieliger Aktions-Button mit Press-Bounce (kein Material-Ripple).
class LevelCompleteActionButton extends StatefulWidget {
  const LevelCompleteActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.filled = true,
    this.prominent = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool filled;

  /// Hero-CTA: breiter, höher, stärkerer Schatten.
  final bool prominent;

  @override
  State<LevelCompleteActionButton> createState() =>
      _LevelCompleteActionButtonState();
}

class _LevelCompleteActionButtonState extends State<LevelCompleteActionButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _press;

  @override
  void initState() {
    super.initState();
    _press = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 90),
      reverseDuration: const Duration(milliseconds: 180),
    );
  }

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  void _onTapDown(TapDownDetails _) => _press.forward();

  void _onTapCancel() => _press.reverse();

  Future<void> _onTapUp(TapUpDetails _) async {
    await _press.reverse();
    if (!mounted) return;
    HapticFeedback.lightImpact();
    widget.onPressed();
  }

  @override
  Widget build(BuildContext context) {
    final height = widget.prominent ? 56.0 : 48.0;
    final fontSize = widget.prominent ? 16.0 : 15.0;
    final radius = widget.prominent ? 18.0 : 16.0;

    return AnimatedBuilder(
      animation: _press,
      builder: (context, child) {
        final t = Curves.easeOut.transform(_press.value);
        final scale = 1.0 - 0.08 * t;
        return Transform.scale(scale: scale, child: child);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _onTapDown,
        onTapUp: _onTapUp,
        onTapCancel: _onTapCancel,
        child: SizedBox(
          width: double.infinity,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              gradient: widget.filled
                  ? const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color(0xFFFFF0C2),
                        Color(0xFFFFD56A),
                        Color(0xFFE0A93A),
                      ],
                    )
                  : null,
              color: widget.filled ? null : const Color(0xFF2A3D58),
              border: Border.all(
                color: widget.filled
                    ? const Color(0xFFFFE7A0)
                    : Colors.white.withValues(alpha: 0.72),
                width: widget.filled ? 1.2 : 1.5,
              ),
              boxShadow: widget.filled
                  ? [
                      BoxShadow(
                        color: const Color(0xFFFFD56A).withValues(
                          alpha: widget.prominent ? 0.5 : 0.35,
                        ),
                        blurRadius: widget.prominent ? 18 : 12,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.28),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
            ),
            child: SizedBox(
              height: height,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: widget.prominent ? 20 : 12,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      widget.icon,
                      size: widget.prominent ? 22 : 20,
                      color: widget.filled
                          ? const Color(0xFF3A2810)
                          : Colors.white.withValues(alpha: 0.92),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        widget.label,
                        textAlign: TextAlign.center,
                        maxLines: widget.prominent ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: widget.filled
                              ? const Color(0xFF3A2810)
                              : Colors.white.withValues(alpha: 0.95),
                          fontSize: fontSize,
                          fontWeight: FontWeight.w800,
                          height: 1.15,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
