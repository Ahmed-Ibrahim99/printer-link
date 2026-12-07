import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'widgets.dart';

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  static const _items = <(IconData, String, String)>[
    (
      Icons.cable_rounded,
      'What do I need?',
      'Wi-Fi printers: just the same Wi-Fi network for the phone and the printer. USB printers: a USB A-to-B '
          'printer cable and a USB OTG adapter for your phone (USB-C or Micro-USB). Your phone must support USB '
          'OTG; most Android phones do.'
    ),
    (
      Icons.wifi_rounded,
      'Printing over Wi-Fi',
      'Tap the printer card, then Add a printer › Wi-Fi network. PrintLink finds AirPrint, IPP Everywhere and '
          'Mopria printers by itself, and older network printers on port 9100. If yours is not listed, choose '
          'Enter IP address and type the address printed on the printer’s network report. Printers in Wi-Fi '
          'Direct mode (DIRECT-xx-…) work too: join their network in Android’s Wi-Fi settings first.'
    ),
    (
      Icons.devices_other_rounded,
      'Which printers work?',
      'Over Wi-Fi: nearly every network printer made in the last ten years (HP, Canon, Epson, Brother, Samsung, '
          'Xerox, Kyocera, Ricoh, Lexmark…) through IPP / AirPrint / Mopria, plus PCL and PostScript printers on '
          'port 9100. Over USB: driverless printers (IPP over USB), HP host-based LaserJets (P1102, P1566, P1606…), '
          'Canon PIXMA inkjets of the MP140 / MP150 family, PCL and PostScript printers. Printers that only '
          'speak a secret language of their own over USB (for example Canon LBP lasers or older Epson inkjets '
          'without IPP) are not supported.'
    ),
    (
      Icons.usb_off_rounded,
      'The app says “Not connected”',
      'Turn the printer on and wait until it is ready. Unplug and re-plug the OTG adapter. '
          'Some phones turn OTG off after a few minutes: check Settings › Connected devices › OTG.'
    ),
    (
      Icons.translate_rounded,
      'Nothing prints, or pages full of strange characters',
      'The printer may need another language. Open Settings › Printer language and try another choice, '
          'for example PCL, then print the test page again.'
    ),
    (
      Icons.document_scanner_outlined,
      'Scanning',
      'Scanning works with multifunction printers that support eSCL (AirScan / Mopria Scan) over Wi-Fi or USB — '
          'most HP, Canon, Epson, Brother and Samsung models from recent years — including the document feeder '
          'and 2-sided scanning where the scanner has them, and with Canon PIXMA MP140-family printers over USB. '
          'Put the page face down in the top-left corner of the glass and tap Scan on the Home screen.'
    ),
    (
      Icons.album_outlined,
      'An HP printer shows up as a CD-ROM (Smart Install)',
      'Some HP LaserJets pretend to be a CD with Windows drivers. On the Connect screen tap “Switch to printer mode”. '
          'If that does not help, disable Smart Install once: connect the printer to a Windows PC, run '
          'the HP Smart Install Utility (SIUtility) and choose “Disable Smart Install”.'
    ),
    (
      Icons.hourglass_bottom_rounded,
      'Printing stops or nothing comes out',
      'Make sure paper is loaded, the covers are closed and there is ink or toner. If an error light blinks, '
          'fix it on the printer and try again. The first page after power-on can take a while to warm up.'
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
          'pictures and “Text” for documents. Toner saver (laser printers) makes everything lighter.'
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
