import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../net/network_printer.dart';
import 'theme.dart';
import 'widgets.dart';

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
        border: divider ? Border(bottom: BorderSide(color: AppColors.border)) : null,
      ),
      child: Row(
        children: [
          IconBox(icon, size: 44, radius: 14, bg: dim ? AppColors.bg : null, fg: dim ? AppColors.ink3 : iconColor),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: AppText.bodyStrong, maxLines: 2, overflow: TextOverflow.ellipsis),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: AppText.caption.copyWith(color: AppColors.ink2),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (tags.isNotEmpty) ...[const SizedBox(height: 5), Wrap(spacing: 6, runSpacing: 4, children: tags)],
              ],
            ),
          ),
          const SizedBox(width: 8),
          trailing ?? Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
        ],
      ),
    ),
  );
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
