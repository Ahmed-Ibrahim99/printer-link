import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../net/discovery.dart';
import 'theme.dart';
import 'widgets.dart';
import 'wifi_printers_screen.dart';

/// How to print over a printer's own Wi-Fi Direct network (Figma 12c).
class WifiDirectScreen extends StatelessWidget {
  const WifiDirectScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final platform = AppScope.of(context).printer.netPlatform ?? ChannelNetPlatform();
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const TopBar(title: 'Wi‑Fi Direct'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    decoration: BoxDecoration(color: AppColors.tint, borderRadius: BorderRadius.circular(28)),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconBox(Icons.smartphone_rounded, size: 60, radius: 20, bg: AppColors.surface),
                        const SizedBox(width: 14),
                        Icon(Icons.wifi_rounded, color: AppColors.violet, size: 28),
                        const SizedBox(width: 14),
                        IconBox(Icons.print_rounded, size: 60, radius: 20, bg: AppColors.surface, fg: AppColors.violet),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text('Connect straight to the printer', style: AppText.title),
                  const SizedBox(height: 4),
                  Text(
                    'No router needed. Your phone joins the printer’s own Wi‑Fi network for printing.',
                    style: AppText.body.copyWith(color: AppColors.ink2),
                  ),
                  const SizedBox(height: 16),
                  const StepsCard(
                    steps: [
                      ('Turn on Wi‑Fi Direct on the printer', 'Usually under Wireless or Network settings'),
                      ('Join the “DIRECT‑xx‑…” network', 'The password is on the printer’s screen or info page'),
                      ('Come back and search', 'PrintLink finds the printer on that network'),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const TipBox(text: 'While joined, your phone has no internet over Wi‑Fi. Mobile data keeps working.'),
                ],
              ),
            ),
            BottomBar(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LlButton(label: 'Join network', icon: Icons.wifi_rounded, onPressed: platform.openWifiSettings),
                  const SizedBox(height: 10),
                  LlButton(
                    label: 'Search for printers',
                    icon: Icons.search_rounded,
                    primary: false,
                    onPressed: () =>
                        Navigator.of(context)
                            .pushReplacement(MaterialPageRoute(builder: (_) => const WifiPrintersScreen())),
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
