import 'package:material_ui/material_ui.dart';

import 'add_ip_screen.dart';
import 'connect_screen.dart';
import 'theme.dart';
import 'widgets.dart';
import 'wifi_direct_screen.dart';
import 'wifi_printers_screen.dart';

/// Chooses how the printer is connected (Figma 10).
class AddPrinterScreen extends StatelessWidget {
  const AddPrinterScreen({super.key});

  @override
  Widget build(BuildContext context) {
    void go(Widget w) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => w));
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const TopBar(title: 'Add a printer'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  Text('How is your printer connected?', style: AppText.title),
                  const SizedBox(height: 4),
                  Text(
                    'PrintLink works with USB and Wi‑Fi printers and scanners from HP, Canon, Epson, Brother, '
                    'Samsung and more.',
                    style: AppText.body.copyWith(color: AppColors.ink2),
                  ),
                  const SizedBox(height: 16),
                  _Option(
                    icon: Icons.wifi_rounded,
                    title: 'Wi‑Fi network',
                    subtitle: 'Find printers on the same Wi‑Fi as your phone',
                    badge: 'Recommended',
                    onTap: () => go(const WifiPrintersScreen()),
                  ),
                  _Option(
                    icon: Icons.usb_rounded,
                    title: 'USB cable',
                    subtitle: 'Plug in with an OTG adapter. No network needed',
                    onTap: () => go(const ConnectScreen()),
                  ),
                  _Option(
                    icon: Icons.router_outlined,
                    title: 'Wi‑Fi Direct',
                    subtitle: 'The printer makes its own network (DIRECT‑xx‑…)',
                    color: AppColors.violet,
                    onTap: () => go(const WifiDirectScreen()),
                  ),
                  _Option(
                    icon: Icons.language_rounded,
                    title: 'Enter IP address',
                    subtitle: 'For printers on another subnet, VPN or office network',
                    color: AppColors.ink2,
                    onTap: () => go(const AddIpScreen()),
                  ),
                  const SizedBox(height: 4),
                  const TipBox(
                    text:
                        'Not sure? A Wi‑Fi symbol on the printer’s panel means it can print wirelessly. '
                        'Otherwise use the USB cable.',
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

class _Option extends StatelessWidget {
  const _Option({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.badge,
    this.color,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final String? badge;
  final Color? color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: AppColors.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Row(
            children: [
              IconBox(icon, size: 48, radius: 16, fg: color),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(title, style: AppText.headline.copyWith(fontSize: 15)),
                        if (badge != null) Tag(badge!, bg: AppColors.successBg, fg: AppColors.success),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(subtitle, style: AppText.caption.copyWith(color: AppColors.ink2)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
            ],
          ),
        ),
      ),
    ),
  );
}
