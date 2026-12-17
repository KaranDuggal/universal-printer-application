import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Shows the manual two-pass duplex printing guide.
///
/// [supportsDuplex] adapts the introduction: `false` explains that the
/// printer is single-sided, `true`/`null` present the steps as an optional
/// method for printing on both sides.
Future<void> showDuplexGuideDialog(
  BuildContext context, {
  bool? supportsDuplex,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => _DuplexGuideDialog(
      supportsDuplex: supportsDuplex,
    ),
  );
}

class _DuplexGuideDialog extends StatefulWidget {
  const _DuplexGuideDialog({this.supportsDuplex});

  final bool? supportsDuplex;

  @override
  State<_DuplexGuideDialog> createState() => _DuplexGuideDialogState();
}

class _DuplexGuideDialogState extends State<_DuplexGuideDialog>
    with TickerProviderStateMixin {
  late final AnimationController _intro;
  late final AnimationController _flip;
  bool _motionReduced = false;

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _flip = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4800),
    );
    _intro.forward();
    _flip.repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.of(context).disableAnimations;
    if (reduce == _motionReduced) return;
    _motionReduced = reduce;
    if (reduce) {
      _intro.value = 1;
      _flip.stop();
      _flip.value = 0;
    } else {
      _intro.forward(from: 0);
      _flip.repeat();
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    _flip.dispose();
    super.dispose();
  }

  Animation<double> _reveal(double begin, double end) {
    if (_motionReduced) return kAlwaysCompleteAnimation;
    return CurvedAnimation(
      parent: _intro,
      curve: Interval(begin, end, curve: Curves.easeOutCubic),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final intro = switch (widget.supportsDuplex) {
      false =>
        'This printer prints on one side of the paper at a time. '
            'To print on both sides, print in two passes:',
      true =>
        'This printer supports automatic duplex, but this app currently '
            'sends one-sided jobs. To print on both sides from this app, '
            'use this two-pass method:',
      null =>
        'The printer did not report whether it supports automatic duplex. '
            'If it prints on one side at a time, use this two-pass method:',
    };

    return AlertDialog(
      icon: Icon(Icons.auto_stories_outlined, color: scheme.primary),
      title: const Text('Printing on both sides'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Reveal(
                animation: _reveal(0.0, 0.35),
                child: _PaperFlipAnimation(
                  controller: _flip,
                  still: _motionReduced,
                ),
              ),
              const SizedBox(height: 14),
              _Reveal(
                animation: _reveal(0.05, 0.4),
                child: Text(
                  intro,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              const SizedBox(height: 16),
              _Reveal(
                animation: _reveal(0.15, 0.55),
                child: _DuplexStep(
                  number: 1,
                  title: 'Print the even pages',
                  body: 'Set Pages to Even pages only, turn Reverse page '
                      'order ON, then press Print. Wait until every sheet '
                      'has come out.',
                  chips: const ['Even pages only', 'Reverse ON'],
                  icon: Icons.looks_two_outlined,
                ),
              ),
              const SizedBox(height: 12),
              _Reveal(
                animation: _reveal(0.28, 0.68),
                child: const _DuplexStep(
                  number: 2,
                  title: 'Flip the stack',
                  body: 'Take the printed stack out, flip the whole stack '
                      'over, and put it back in the input tray. Do not '
                      'shuffle or reorder the sheets.',
                  chips: ['Flip the stack', 'Same order'],
                  icon: Icons.flip_rounded,
                ),
              ),
              const SizedBox(height: 12),
              _Reveal(
                animation: _reveal(0.41, 0.81),
                child: const _DuplexStep(
                  number: 3,
                  title: 'Print the odd pages',
                  body: 'Set Pages to Odd pages only, keep Reverse page '
                      'order ON, then press Print. The blank sides get the '
                      'odd pages.',
                  chips: ['Odd pages only', 'Reverse ON'],
                  icon: Icons.looks_one_outlined,
                ),
              ),
              const SizedBox(height: 14),
              _Reveal(
                animation: _reveal(0.55, 0.95),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.lightbulb_outline_rounded,
                          size: 18, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Try a 2-page document first to confirm which way '
                          'to flip the stack. Keep the same document and '
                          'paper size for both passes.',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Got it'),
        ),
      ],
    );
  }
}

class _Reveal extends StatelessWidget {
  const _Reveal({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.08),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    );
  }
}

/// Looping visual: a sheet shows the even pass, flips over, then shows the
/// odd pass. Respects the platform "reduce motion" setting (stays static).
class _PaperFlipAnimation extends StatelessWidget {
  const _PaperFlipAnimation({required this.controller, required this.still});

  final AnimationController controller;
  final bool still;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          colors: [
            scheme.primary.withValues(alpha: 0.10),
            scheme.tertiary.withValues(alpha: 0.07),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final t = still ? 0.0 : controller.value;
          final double angle;
          final String label;
          final IconData phaseIcon;
          final int phase;

          if (t < 0.35) {
            angle = 0;
            label = 'Pass 1 · Even pages';
            phaseIcon = Icons.looks_two_outlined;
            phase = 0;
          } else if (t < 0.50) {
            final progress =
                Curves.easeInOut.transform((t - 0.35) / 0.15);
            angle = math.pi * progress;
            label = 'Flip the stack';
            phaseIcon = Icons.flip_rounded;
            phase = 1;
          } else if (t < 0.85) {
            angle = math.pi;
            label = 'Pass 2 · Odd pages';
            phaseIcon = Icons.looks_one_outlined;
            phase = 2;
          } else {
            // Rotate the rest of the way back to face 1 for a seamless loop.
            final progress =
                Curves.easeInOut.transform((t - 0.85) / 0.15);
            angle = math.pi + math.pi * progress;
            label = 'Pass 2 · Odd pages';
            phaseIcon = Icons.looks_one_outlined;
            phase = 2;
          }

          final showBack = angle > math.pi / 2 && angle < 3 * math.pi / 2;
          final edgeOn = math.sin(angle).abs();
          final sheet = _sheet(scheme, back: showBack);

          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 132,
                child: Center(
                  child: Transform.scale(
                    scale: 1 - 0.08 * edgeOn,
                    child: Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.identity()
                        ..setEntry(3, 2, 0.0014)
                        ..rotateY(angle),
                      child: showBack
                          ? Transform(
                              alignment: Alignment.center,
                              transform: Matrix4.rotationY(math.pi),
                              child: sheet,
                            )
                          : sheet,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 260),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, animation) {
                  return FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.15),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  );
                },
                child: Row(
                  key: ValueKey(label),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(phaseIcon, size: 16, color: scheme.primary),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < 3; i++) ...[
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 280),
                      curve: Curves.easeOutCubic,
                      width: i == phase ? 22 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: i == phase
                            ? scheme.primary
                            : scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    if (i != 2) const SizedBox(width: 6),
                  ],
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _sheet(ColorScheme scheme, {required bool back}) {
    final label = back ? 'ODD' : 'EVEN';
    final pageNumber = back ? '1' : '2';
    final badgeColor = back ? scheme.tertiary : scheme.primary;
    return Container(
      width: 92,
      height: 122,
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.13),
            blurRadius: 10,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    color: badgeColor,
                    fontSize: 8,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              const Spacer(),
              Text(
                pageNumber,
                style: TextStyle(
                  color: badgeColor,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final fraction in const [1.0, 0.78, 0.9, 0.55]) ...[
            FractionallySizedBox(
              widthFactor: fraction,
              child: Container(
                height: 4,
                margin: const EdgeInsets.only(bottom: 5),
                decoration: BoxDecoration(
                  color: scheme.outlineVariant.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DuplexStep extends StatelessWidget {
  const _DuplexStep({
    required this.number,
    required this.title,
    required this.body,
    required this.chips,
    required this.icon,
  });

  final int number;
  final String title;
  final String body;
  final List<String> chips;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 12,
                backgroundColor: scheme.primary,
                foregroundColor: scheme.onPrimary,
                child: Text(
                  '$number',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
              Icon(icon, size: 18, color: scheme.primary),
            ],
          ),
          const SizedBox(height: 6),
          Text(body, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final chip in chips)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    chip,
                    style: TextStyle(
                      color: scheme.primary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
