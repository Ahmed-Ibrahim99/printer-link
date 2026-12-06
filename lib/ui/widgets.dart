import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// Figma "Button" (Primary / Secondary), 54 px high.
class LlButton extends StatelessWidget {
  const LlButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.primary = true,
    this.loading = false,
    this.danger = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool primary;
  final bool loading;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    final Color bg = primary ? (danger ? AppColors.danger : AppColors.primary) : (danger ? AppColors.dangerBg : AppColors.tint);
    final Color fg = primary ? AppColors.onPrimary : (danger ? AppColors.danger : AppColors.primary);
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 150),
      opacity: enabled ? 1 : 0.5,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          boxShadow: primary && enabled
              ? [BoxShadow(color: bg.withValues(alpha: 0.28), blurRadius: 20, offset: const Offset(0, 8), spreadRadius: -6)]
              : null,
        ),
        child: Material(
          color: bg,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: enabled
                ? () {
                    HapticFeedback.selectionClick();
                    onPressed!();
                  }
                : null,
            child: SizedBox(
              height: 54,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (loading)
                    SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: fg))
                  else if (icon != null)
                    Icon(icon, size: 20, color: fg),
                  if (loading || icon != null) const SizedBox(width: 8),
                  Flexible(
                    child: Text(label,
                        overflow: TextOverflow.ellipsis, style: AppText.headline.copyWith(color: fg)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Rounded square holding an icon.
class IconBox extends StatelessWidget {
  const IconBox(this.icon,
      {super.key, this.size = 44, this.bg, this.fg, this.radius = 14});

  final IconData icon;
  final double size;

  /// Defaults to the palette's tint / primary colours.
  final Color? bg;
  final Color? fg;
  final double radius;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: bg ?? AppColors.tint, borderRadius: BorderRadius.circular(radius)),
        alignment: Alignment.center,
        child: Icon(icon, size: size * 0.5, color: fg ?? AppColors.primary),
      );
}

enum ChipTone { ready, busy, offline, error }

/// Figma "Status Chip".
class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.tone, required this.label});

  final ChipTone tone;
  final String label;

  @override
  Widget build(BuildContext context) {
    final (fg, bg) = switch (tone) {
      ChipTone.ready => (AppColors.success, AppColors.successBg),
      ChipTone.busy => (AppColors.warning, AppColors.warningBg),
      ChipTone.offline => (AppColors.ink2, AppColors.border),
      ChipTone.error => (AppColors.danger, AppColors.dangerBg),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        _Dot(color: fg, pulse: tone == ChipTone.busy),
        const SizedBox(width: 6),
        Text(label, style: AppText.caption.copyWith(color: fg)),
      ]),
    );
  }
}

class _Dot extends StatefulWidget {
  const _Dot({required this.color, required this.pulse});
  final Color color;
  final bool pulse;

  @override
  State<_Dot> createState() => _DotState();
}

class _DotState extends State<_Dot> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void initState() {
    super.initState();
    if (widget.pulse) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_Dot old) {
    super.didUpdateWidget(old);
    if (widget.pulse && !_c.isAnimating) _c.repeat(reverse: true);
    if (!widget.pulse && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: widget.pulse ? Tween(begin: 0.35, end: 1.0).animate(_c) : const AlwaysStoppedAnimation(1),
        child: Container(width: 8, height: 8, decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle)),
      );
}

/// White rounded card with hairline border.
class AppCard extends StatelessWidget {
  const AppCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.color});

  final Widget child;
  final EdgeInsets padding;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        // A Material (not a coloured box) so ink splashes and list tiles
        // inside the card render correctly.
        child: Material(
          color: color ?? AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: AppColors.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(padding: padding, child: child),
        ),
      );
}

/// Figma "Action Tile".
class ActionTile extends StatelessWidget {
  const ActionTile({super.key, required this.icon, required this.title, required this.subtitle, this.onTap});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20), side: BorderSide(color: AppColors.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              IconBox(icon),
              const SizedBox(height: 14),
              Text(title, style: AppText.headline, maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Text(subtitle, style: AppText.caption.copyWith(color: AppColors.ink2),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
        ),
      );
}

/// Figma "Setting Row" plus a trailing control.
class SettingRow extends StatelessWidget {
  const SettingRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.divider = true,
    this.onTap,
    this.stacked = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool divider;
  final VoidCallback? onTap;

  /// Put a wide [trailing] control under the title instead of beside it.
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final head = Row(children: [
      IconBox(icon, size: 40, radius: 12),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: AppText.bodyStrong),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(subtitle!, style: AppText.caption.copyWith(color: AppColors.ink2)),
            ),
        ]),
      ),
      if (trailing != null && !stacked) ...[const SizedBox(width: 8), trailing!],
    ]);
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: stacked && trailing != null
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              head,
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(left: 52),
                child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: trailing),
              ),
            ])
          : head,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
          border: divider ? Border(bottom: BorderSide(color: AppColors.border)) : null),
      child: onTap == null ? row : InkWell(onTap: onTap, child: row),
    );
  }
}

/// Figma "Stepper".
class LlStepper extends StatelessWidget {
  const LlStepper({super.key, required this.value, required this.onChanged, this.min = 1, this.max = 99});

  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  Widget _btn(IconData icon, VoidCallback? onTap, String semantics) => Semantics(
        button: true,
        label: semantics,
        child: Material(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: SizedBox(
                width: 32,
                height: 32,
                child: Icon(icon, size: 16, color: onTap == null ? AppColors.ink3 : AppColors.ink)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _btn(Icons.remove_rounded, value > min ? () => onChanged(value - 1) : null, 'Fewer'),
          SizedBox(width: 32, child: Text('$value', textAlign: TextAlign.center, style: AppText.headline)),
          _btn(Icons.add_rounded, value < max ? () => onChanged(value + 1) : null, 'More'),
        ]),
      );
}

/// Figma "Segmented Control".
class Segmented<T> extends StatelessWidget {
  const Segmented({super.key, required this.options, required this.value, required this.onChanged});

  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(12)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in options.entries)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (e.key != value) {
                    HapticFeedback.selectionClick();
                    onChanged(e.key);
                  }
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: e.key == value ? AppColors.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    boxShadow: e.key == value
                        ? const [BoxShadow(color: Color(0x140D1426), blurRadius: 3, offset: Offset(0, 1))]
                        : null,
                  ),
                  child: Text(e.value,
                      style: AppText.label.copyWith(color: e.key == value ? AppColors.ink : AppColors.ink2)),
                ),
              ),
          ],
        ),
      );
}

/// Screen top bar with a rounded back button (Figma "Top Bar").
class TopBar extends StatelessWidget {
  const TopBar({super.key, required this.title, this.trailing, this.leadingIcon = Icons.chevron_left_rounded, this.onBack});

  final String title;
  final Widget? trailing;
  final IconData leadingIcon;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(children: [
          Semantics(
            button: true,
            label: 'Back',
            child: Material(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: onBack ?? () => Navigator.of(context).maybePop(),
                child: SizedBox(width: 40, height: 40, child: Icon(leadingIcon, color: AppColors.ink)),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(title, style: AppText.title, overflow: TextOverflow.ellipsis)),
          ?trailing,
        ]),
      );
}

/// Small rounded pill used in top bars.
class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.color, this.onTap});
  final String text;
  final Color? color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Text(text, style: AppText.label.copyWith(color: color ?? AppColors.ink)),
          ),
        ),
      );
}

/// Bottom bar holding the primary action (Figma "Bottom Bar").
class BottomBar extends StatelessWidget {
  const BottomBar({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          boxShadow: [BoxShadow(color: Color(0x140D1433), blurRadius: 20, offset: Offset(0, -6))],
        ),
        padding: EdgeInsets.fromLTRB(24, 14, 24, 14 + MediaQuery.paddingOf(context).bottom),
        child: child,
      );
}
