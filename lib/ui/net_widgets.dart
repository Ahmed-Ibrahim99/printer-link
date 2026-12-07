import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../net/network_printer.dart';
import 'theme.dart';
import 'widgets.dart';

/// Small rounded label ("Scan", "Colour", "Ready").
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.bg, this.fg});
  final String text;
  final Color? bg;
  final Color? fg;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: bg ?? AppColors.tint, borderRadius: BorderRadius.circular(999)),
        child: Text(text, style: AppText.caption.copyWith(fontSize: 11, color: fg ?? AppColors.primary, height: 1.2)),
      );
}

/// Capability tags for a network printer.
List<Widget> printerTags(NetworkPrinter p) => [
      if (p.hasIpp || p.hasRaw) const Tag('Print'),
      if (p.hasScanner) const Tag('Scan'),
      if (p.color == true) const Tag('Colour'),
      if (p.color == false) Tag('Mono', bg: AppColors.bg, fg: AppColors.ink2),
      if (p.duplex == true) const Tag('2‑sided'),
    ];

/// One row in a list of printers.
class PrinterRow extends StatelessWidget {
  const PrinterRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.tags = const [],
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.divider = true,
    this.dim = false,
    this.iconColor,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final List<Widget> tags;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool divider;
  final bool dim;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
              border: divider ? Border(bottom: BorderSide(color: AppColors.border)) : null),
          child: Row(children: [
            IconBox(icon,
                size: 44,
                radius: 14,
                bg: dim ? AppColors.bg : null,
                fg: dim ? AppColors.ink3 : iconColor),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: AppText.bodyStrong, maxLines: 2, overflow: TextOverflow.ellipsis),
                if (subtitle != null)
                  Text(subtitle!, style: AppText.caption.copyWith(color: AppColors.ink2), maxLines: 2, overflow: TextOverflow.ellipsis),
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Wrap(spacing: 6, runSpacing: 4, children: tags),
                ],
              ]),
            ),
            const SizedBox(width: 8),
            trailing ?? Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
          ]),
        ),
      );
}

/// Section label ("ON YOUR WI‑FI").
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
        child: Text(text.toUpperCase(), style: AppText.overline.copyWith(color: AppColors.ink3)),
      );
}

/// Info / warning box (Figma "Tip").
class TipBox extends StatelessWidget {
  const TipBox({super.key, required this.text, this.icon = Icons.info_outline_rounded, this.warning = false});
  final String text;
  final IconData icon;
  final bool warning;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: warning ? AppColors.warningBg : AppColors.tint, borderRadius: BorderRadius.circular(18)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: warning ? AppColors.warning : AppColors.primary, size: 20),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: AppText.caption.copyWith(color: AppColors.ink, height: 1.45))),
        ]),
      );
}

/// Numbered steps card (Figma "Steps").
class StepsCard extends StatelessWidget {
  const StepsCard({super.key, required this.steps});
  final List<(String, String?)> steps;

  @override
  Widget build(BuildContext context) => AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Column(children: [
          for (var i = 0; i < steps.length; i++)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                  border: i < steps.length - 1 ? Border(bottom: BorderSide(color: AppColors.border)) : null),
              child: Row(children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: AppColors.primary, shape: BoxShape.circle),
                  child: Text('${i + 1}', style: AppText.caption.copyWith(color: AppColors.onPrimary, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(steps[i].$1, style: AppText.label),
                    if (steps[i].$2 != null) Text(steps[i].$2!, style: AppText.caption.copyWith(color: AppColors.ink2)),
                  ]),
                ),
              ]),
            ),
        ]),
      );
}

/// Big centred icon + title + text, for empty and error states.
class StateHero extends StatelessWidget {
  const StateHero({super.key, required this.icon, required this.title, required this.text, this.danger = false, this.warning = false});
  final IconData icon;
  final String title;
  final String text;
  final bool danger;
  final bool warning;

  @override
  Widget build(BuildContext context) => Column(children: [
        IconBox(icon,
            size: 84,
            radius: 26,
            bg: danger ? AppColors.dangerBg : warning ? AppColors.warningBg : null,
            fg: danger ? AppColors.danger : warning ? AppColors.warning : null),
        const SizedBox(height: 16),
        Text(title, style: AppText.title, textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Text(text, style: AppText.body.copyWith(color: AppColors.ink2), textAlign: TextAlign.center),
      ]);
}

/// Animated "searching the network" radar (Figma 12a).
class Radar extends StatefulWidget {
  const Radar({super.key, this.found = 0});
  final int found;

  @override
  State<Radar> createState() => _RadarState();
}

class _RadarState extends State<Radar> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 3))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
        height: 200,
        decoration: BoxDecoration(color: AppColors.tint, borderRadius: BorderRadius.circular(28)),
        clipBehavior: Clip.antiAlias,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) => CustomPaint(
            painter: _RadarPainter(_c.value, AppColors.primary),
            child: Center(
              child: Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(color: AppColors.primary, borderRadius: BorderRadius.circular(18)),
                child: Icon(Icons.smartphone_rounded, color: AppColors.onPrimary, size: 26),
              ),
            ),
          ),
        ),
      );
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(this.t, this.color);
  final double t;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final r in [60.0, 105.0, 150.0]) {
      ring.color = color.withValues(alpha: 0.22);
      canvas.drawCircle(c, r, ring);
    }
    // expanding pulse
    for (var k = 0; k < 2; k++) {
      final p = (t + k / 2) % 1.0;
      ring.color = color.withValues(alpha: (1 - p) * 0.35);
      canvas.drawCircle(c, 30 + p * 140, ring);
    }
    final sweep = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi / 2,
        colors: [color.withValues(alpha: 0), color.withValues(alpha: 0.22)],
        transform: GradientRotation(t * 2 * math.pi),
      ).createShader(Rect.fromCircle(center: c, radius: 150));
    canvas.drawArc(Rect.fromCircle(center: c, radius: 150), t * 2 * math.pi, math.pi / 2, true, sweep);
  }

  @override
  bool shouldRepaint(_RadarPainter old) => old.t != t;
}
