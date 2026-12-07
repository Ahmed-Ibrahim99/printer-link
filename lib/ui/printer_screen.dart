import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../data/app_store.dart';
import '../print/print_source.dart';
import '../printer/drivers/driver.dart';
import '../printer/ipp.dart';
import '../printer/printer_controller.dart';
import '../printer/zjs_writer.dart';
import 'add_printer_screen.dart';
import 'help_screen.dart';
import 'preview_screen.dart';
import 'printers_screen.dart';
import 'theme.dart';
import 'widgets.dart';

class PrinterScreen extends StatelessWidget {
  const PrinterScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final p = scope.printer;
    final store = scope.store;
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([p, store]),
          builder: (context, _) {
            final id = p.deviceId;
            final dev = p.device;
            final (tone, chip) = printerChip(p);
            return Column(
              children: [
                const TopBar(title: 'Printer'),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    children: [
                      AppCard(
                        child: Column(
                          children: [
                            Row(
                              children: [
                                IconBox(p.isNetwork ? Icons.wifi_rounded : Icons.print_rounded, size: 48, radius: 16),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        p.isConnected ? p.displayName : 'No printer connected',
                                        style: AppText.bodyStrong,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        p.isNetwork
                                            ? (p.ipp?.location ??
                                                  p.network?.location ??
                                                  id?.manufacturer ??
                                                  'Network printer')
                                            : (id?.manufacturer ?? dev?.manufacturer ?? 'Connect over USB or Wi-Fi'),
                                        style: AppText.caption.copyWith(color: AppColors.ink2),
                                      ),
                                    ],
                                  ),
                                ),
                                StatusChip(tone: tone, label: chip),
                              ],
                            ),
                            const SizedBox(height: 12),
                            _kv('Connection', dev == null && !p.isNetwork ? '—' : p.connectionLabel),
                            if (p.isNetwork && p.network != null) _kv('Protocol', p.network!.protocolLabel),
                            _kv('Driver', p.isConnected ? p.driver.name : '—'),
                            if (p.ipp?.bestFormat != null && p.driver.id == 'ipp')
                              _kv(
                                'Format',
                                '${_formatName(p.ipp!.bestFormat!)} · ${p.ipp!.dpiFor(p.ipp!.bestFormat!)} dpi',
                              )
                            else if (!p.isNetwork)
                              _kv(
                                'Language',
                                id == null
                                    ? '—'
                                    : (id.commandSets.isEmpty ? 'ZjStream (JBIG)' : id.commandSets.join(', ')),
                              ),
                            if (p.ipp != null)
                              _kv(
                                'Supports',
                                [
                                  p.ipp!.colorSupported ? 'Colour' : 'Black & white',
                                  if (p.ipp!.duplexSupported) '2-sided',
                                ].join(' · '),
                              ),
                            if (p.escl != null || p.canScanPixma)
                              _kv('Scanner', p.escl != null ? 'eSCL (AirScan)' : 'Canon PIXMA'),
                            if (p.ipp?.markers.isNotEmpty == true)
                              _kv(
                                'Supplies',
                                p.ipp!.markers
                                    .where((m) => m.level >= 0)
                                    .map((m) => '${m.name} ${m.level}%')
                                    .join(' · '),
                              ),
                            if (!p.isNetwork)
                              _kv(
                                'Back channel',
                                p.isConnected ? (p.bidirectional ? 'Status reporting on' : 'One-way') : '—',
                              ),
                            for (final a in p.ipp?.alerts ?? const <PrinterAlert>[])
                              _kv(a.severe ? 'Needs attention' : 'Note', a.text),
                            if (id?.firmware != null) _kv('Firmware', id!.firmware!),
                            if (p.lastStatus?.display != null) _kv('Printer says', p.lastStatus!.friendly),
                          ],
                        ),
                      ),
                      if (p.isConnected && p.detectedDriverId == null && !p.driverIsManual) ...[
                        const SizedBox(height: 12),
                        TipBox(
                          warning: true,
                          text:
                              'PrintLink could not tell which language this printer speaks and is trying '
                              '${p.driver.name}. If nothing prints, choose another one under Printer language.',
                        ),
                      ],
                      if (p.isConnected) ...[
                        const SizedBox(height: 16),
                        AppCard(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                          child: SettingRow(
                            icon: Icons.translate_rounded,
                            title: 'Printer language',
                            subtitle: p.driverIsManual
                                ? '${p.driver.name} (chosen by you)'
                                : '${p.driver.name} (automatic)',
                            divider: false,
                            trailing: Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
                            onTap: () => _chooseDriver(context, p, store),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      AppCard(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        child: SettingRow(
                          icon: AppColors.isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
                          title: 'Appearance',
                          subtitle: 'Light, dark or follow the phone',
                          divider: false,
                          stacked: true,
                          trailing: Segmented<AppearanceMode>(
                            options: const {
                              AppearanceMode.system: 'System',
                              AppearanceMode.light: 'Light',
                              AppearanceMode.dark: 'Dark',
                            },
                            value: store.appearance,
                            onChanged: store.setAppearance,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      AppCard(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        child: Column(
                          children: [
                            SettingRow(
                              icon: Icons.print_outlined,
                              title: 'Printers',
                              subtitle: 'Switch printer, add a Wi-Fi printer',
                              trailing: Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
                              onTap: () =>
                                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PrintersScreen())),
                            ),
                            SettingRow(
                              icon: Icons.description_outlined,
                              title: 'Print test page',
                              subtitle: 'Check the connection and quality',
                              trailing: Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
                              onTap: () {
                                final src = TestPageSource(
                                  printerName: p.displayName,
                                  details: {
                                    'Connection': p.isConnected ? p.connectionLabel : 'not connected',
                                    if (id?.model != null) 'Model': id!.model!,
                                    if (id?.firmware != null) 'Firmware': id!.firmware!,
                                    'Date': DateTime.now().toString().substring(0, 16),
                                  },
                                );
                                Navigator.of(context)
                                    .push(MaterialPageRoute(builder: (_) => PreviewScreen(source: src)));
                              },
                            ),
                            SettingRow(
                              icon: Icons.crop_portrait_rounded,
                              title: 'Default paper',
                              stacked: true,
                              trailing: Segmented<PaperSize>(
                                options: const {
                                  PaperSize.a4: 'A4',
                                  PaperSize.letter: 'Letter',
                                  PaperSize.legal: 'Legal',
                                },
                                value: store.paper,
                                onChanged: (v) => store.setDefaults(paper: v),
                              ),
                            ),
                            SettingRow(
                              icon: Icons.contrast_rounded,
                              title: 'Print density',
                              subtitle: 'Lighter or darker output',
                              stacked: true,
                              trailing: Segmented<int>(
                                options: const {2: 'Light', 3: 'Normal', 4: 'Dark'},
                                value: store.density.clamp(2, 4),
                                onChanged: (v) => store.setDefaults(density: v),
                              ),
                            ),
                            SettingRow(
                              icon: Icons.eco_outlined,
                              title: 'Toner saver by default',
                              subtitle: 'Laser printers only',
                              trailing: Switch(
                                value: store.tonerSave,
                                onChanged: (v) => store.setDefaults(tonerSave: v),
                              ),
                            ),
                            SettingRow(
                              icon: Icons.help_outline_rounded,
                              title: 'Help & troubleshooting',
                              subtitle: 'Supported printers, connection tips',
                              divider: false,
                              trailing: Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
                              onTap: () =>
                                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HelpScreen())),
                            ),
                          ],
                        ),
                      ),
                      if (dev?.isHp ?? false) ...[
                        const SizedBox(height: 12),
                        const TipBox(
                          warning: true,
                          text:
                              'HP printer shows up as a CD-ROM? Turn off HP Smart Install once from a PC, '
                              'or open Connect and tap “Switch to printer mode”.',
                        ),
                      ],
                      const SizedBox(height: 16),
                      Theme(
                        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                        child: AppCard(
                          padding: EdgeInsets.zero,
                          child: ExpansionTile(
                            title: Text('Diagnostics', style: AppText.bodyStrong),
                            subtitle: Text(
                              'Device id and connection log',
                              style: AppText.caption.copyWith(color: AppColors.ink2),
                            ),
                            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            children: [
                              SelectableText(
                                'Device id: ${id?.raw.isNotEmpty == true ? id!.raw : '—'}\n\n${p.log.reversed.take(40).join('\n')}',
                                style: AppText.caption.copyWith(fontFamily: 'monospace', color: AppColors.ink2),
                              ),
                              const SizedBox(height: 8),
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  icon: const Icon(Icons.copy_rounded, size: 16),
                                  label: const Text('Copy'),
                                  onPressed: () => Clipboard.setData(
                                    ClipboardData(text: 'Device id: ${id?.raw}\n${p.log.join('\n')}'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                  child: p.isConnected
                      ? LlButton(
                          label: 'Reconnect',
                          icon: Icons.refresh_rounded,
                          primary: false,
                          onPressed: p.state == ConnState.busy
                              ? null
                              : () async {
                                  if (p.isNetwork && p.network != null) {
                                    await p.connectNetwork(p.network!);
                                  } else {
                                    await p.disconnect();
                                    await p.refresh();
                                  }
                                },
                        )
                      : LlButton(
                          label: 'Add a printer',
                          icon: Icons.add_rounded,
                          onPressed: () =>
                              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddPrinterScreen())),
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  static Future<void> _chooseDriver(BuildContext context, PrinterController p, AppStore store) async {
    final key = p.overrideKey;
    if (key == null) return;
    final detected = p.detectedDriverId == null ? null : driverById(p.detectedDriverId);
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text('Printer language', style: AppText.title),
            const SizedBox(height: 4),
            Text(
              'Pick what your printer understands. Automatic is right for most printers.',
              style: AppText.caption.copyWith(color: AppColors.ink2),
            ),
            const SizedBox(height: 8),
            _driverTile(
              c,
              'auto',
              'Automatic',
              detected == null ? 'Could not detect, uses PCL' : 'Detected: ${detected.name}',
              !p.driverIsManual,
            ),
            for (final d in allDrivers)
              _driverTile(c, d.id, d.name, d.description, p.driverIsManual && p.driver.id == d.id),
          ],
        ),
      ),
    );
    if (picked == null) return;
    await store.setDriverOverride(key, picked == 'auto' ? null : picked);
    await p.applyDriverChoice();
  }

  static Widget _driverTile(BuildContext c, String id, String title, String sub, bool selected) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title, style: AppText.bodyStrong),
    subtitle: Text(sub, style: AppText.caption.copyWith(color: AppColors.ink2)),
    trailing: selected ? Icon(Icons.check_circle_rounded, color: AppColors.primary) : null,
    onTap: () => Navigator.pop(c, id),
  );

  static String _formatName(String f) => switch (f) {
    'image/pwg-raster' => 'PWG raster',
    'image/urf' => 'Apple raster',
    'image/jpeg' => 'JPEG',
    _ => f,
  };

  static Widget _kv(String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(k, style: AppText.body.copyWith(color: AppColors.ink2)),
        const SizedBox(width: 16),
        Expanded(
          child: Text(v, textAlign: TextAlign.right, style: AppText.bodyStrong),
        ),
      ],
    ),
  );
}
