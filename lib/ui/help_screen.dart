import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'widgets.dart';

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  static const _items = <(IconData, String, String)>[
    (
      Icons.cable_rounded,
      'What do I need?',
      'A USB A-to-B printer cable (the one that came with the printer) and a USB OTG adapter for your phone '
          '(USB-C or Micro-USB, depending on the phone). Your phone must support USB OTG; most Android phones do.'
    ),
    (
      Icons.usb_off_rounded,
      'The app says “Not connected”',
      'Turn the printer on and wait until the green Ready light is steady. Unplug and re-plug the OTG adapter. '
          'Some phones turn OTG off after a few minutes: check Settings › Connected devices › OTG.'
    ),
    (
      Icons.album_outlined,
      'The printer shows up as a CD-ROM (HP Smart Install)',
      'The P1102 can pretend to be a CD with Windows drivers. On the Connect screen tap “Switch to printer mode”. '
          'If that does not help, disable Smart Install once: connect the printer to a Windows PC, run '
          'the HP Smart Install Utility (SIUtility) and choose “Disable Smart Install”.'
    ),
    (
      Icons.hourglass_bottom_rounded,
      'Printing stops or nothing comes out',
      'Make sure paper is loaded and the toner door is closed. If the orange Attention light is on, open and close '
          'the door, then try again. The first page after power-on can take up to 15 seconds while the fuser warms up.'
    ),
    (
      Icons.battery_charging_full_rounded,
      'Battery and power',
      'The printer has its own power supply; the phone only sends data, so printing uses very little battery.'
    ),
    (
      Icons.contrast_rounded,
      'Prints are too light or too dark',
      'Use Darkness in the print preview or set a default Print density on the Printer screen. Choose “Photo” for '
          'pictures and “Text” for documents. Toner saver makes everything lighter.'
    ),
    (
      Icons.devices_other_rounded,
      'Which printers work?',
      'LaserLink speaks HP’s ZjStream language used by the LaserJet Pro P1102, P1102w, P1106, P1108, P1566 and P1606dn. '
          'Other host-based printers need different drivers.'
    ),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Column(children: [
            const TopBar(title: 'Help'),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                itemCount: _items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, i) {
                  final (icon, q, a) = _items[i];
                  return Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: AppCard(
                      padding: EdgeInsets.zero,
                      child: ExpansionTile(
                        initiallyExpanded: i == 0,
                        leading: IconBox(icon, size: 40, radius: 12),
                        title: Text(q, style: AppText.bodyStrong),
                        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        expandedCrossAxisAlignment: CrossAxisAlignment.start,
                        children: [Text(a, style: AppText.body.copyWith(color: AppColors.ink2, height: 1.5))],
                      ),
                    ),
                  );
                },
              ),
            ),
          ]),
        ),
      );
}
