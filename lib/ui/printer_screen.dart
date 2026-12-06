import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';
import '../print/print_source.dart';
import '../data/app_store.dart';
import '../printer/drivers/driver.dart';
import '../printer/printer_controller.dart';
import '../printer/zjs_writer.dart';
import 'connect_screen.dart';
import 'help_screen.dart';
import 'preview_screen.dart';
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
            final (tone, chip) = switch (p.state) {
              ConnState.ready when p.hasAttention => (ChipTone.error, p.statusText),
              ConnState.ready => (ChipTone.ready, 'Ready'),
              ConnState.busy => (ChipTone.busy, 'Printing'),
              ConnState.error || ConnState.smartInstall => (ChipTone.error, p.statusText),
              _ => (ChipTone.offline, p.statusText),
            };
            return Column(children: [
              const TopBar(title: 'Printer'),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  children: [
                    AppCard(
                      child: Column(children: [
                        Row(children: [
                          const IconBox(Icons.print_rounded, size: 48, radius: 16),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(p.isConnected ? p.displayName : 'No printer connected',
                                  style: AppText.bodyStrong, maxLines: 1, overflow: TextOverflow.ellipsis),
                              Text(id?.manufacturer ?? dev?.manufacturer ?? 'Connect over USB OTG',
                                  style: AppText.caption.copyWith(color: AppColors.ink2)),
                            ]),
                          ),
                          StatusChip(tone: tone, label: chip),
                        ]),
                        const SizedBox(height: 12),
                        _kv('Connection', dev == null ? '—' : 'USB · ${dev.vidPid}'),
                        _kv('Language', id == null ? '—' : (id.commandSets.isEmpty ? 'ZjStream (JBIG)' : id.commandSets.join(', '))),
                        _kv('Resolution', '600 × 600 dpi'),
                        _kv('Back channel', p.isConnected ? (p.bidirectional ? 'Status reporting on' : 'One-way') : '—'),
                        if (id?.firmware != null) _kv('Firmware', id!.firmware!),
                        if (p.lastStatus?.display != null) _kv('Printer says', p.lastStatus!.friendly),
                      ]),
                    ),
                    if (p.isConnected && p.detectedDriverId == null && !p.driverIsManual) ...[
                      const SizedBox(height: 12),
                      _Tip(
                        color: AppColors.warningBg,
                        iconColor: AppColors.warning,
                        text: 'LaserLink could not tell which language this printer speaks and is trying '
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
                          subtitle: p.driverIsManual ? '${p.driver.name} (chosen by you)' : '${p.driver.name} (automatic)',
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
                      child: Column(children: [
                        SettingRow(
                          icon: Icons.description_outlined,
                          title: 'Print test page',
                          subtitle: 'Check the connection and quality',
                          trailing: Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
                          onTap: () {
                            final src = TestPageSource(printerName: p.displayName, details: {
                              'Connection': dev == null ? 'not connected' : 'USB ${dev.vidPid}',
                              if (id?.model != null) 'Model': id!.model!,
                              if (id?.firmware != null) 'Firmware': id!.firmware!,
                              'Date': DateTime.now().toString().substring(0, 16),
                            });
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => PreviewScreen(source: src)));
                          },
                        ),
                        SettingRow(
                          icon: Icons.crop_portrait_rounded,
                          title: 'Default paper',
                          stacked: true,
                          trailing: Segmented<PaperSize>(
                            options: const {PaperSize.a4: 'A4', PaperSize.letter: 'Letter', PaperSize.legal: 'Legal'},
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
                          trailing: Switch(value: store.tonerSave, onChanged: (v) => store.setDefaults(tonerSave: v)),
                        ),
                        SettingRow(
                          icon: Icons.help_outline_rounded,
                          title: 'Help & troubleshooting',
                          subtitle: 'Smart Install, OTG tips',
                          divider: false,
                          trailing: Icon(Icons.chevron_right_rounded, color: AppColors.ink3),
                          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HelpScreen())),
                        ),
                      ]),
                    ),
                    const SizedBox(height: 12),
                    _Tip(
                      color: AppColors.warningBg,
                      iconColor: AppColors.warning,
                      text: 'Printer shows up as a CD-ROM? Turn off HP Smart Install once from a PC, or open Connect and tap “Switch to printer mode”.',
                    ),
                    const SizedBox(height: 16),
                    Theme(
                      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                      child: AppCard(
                        padding: EdgeInsets.zero,
                        child: ExpansionTile(
                          title: Text('Diagnostics', style: AppText.bodyStrong),
                          subtitle: Text('Device id and connection log', style: AppText.caption.copyWith(color: AppColors.ink2)),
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
                                    ClipboardData(text: 'Device id: ${id?.raw}\n${p.log.join('\n')}')),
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
                                await p.disconnect();
                                await p.refresh();
                              },
                      )
                    : LlButton(
                        label: 'Connect printer',
                        icon: Icons.usb_rounded,
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectScreen())),
                      ),
              ),
            ]);
          },
        ),
      ),
    );
  }

  static Future<void> _chooseDriver(BuildContext context, PrinterController p, AppStore store) async {
    final dev = p.device;
    if (dev == null) return;
    final detected = p.detectedDriverId == null ? null : driverById(p.detectedDriverId);
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          Text('Printer language', style: AppText.title),
          const SizedBox(height: 4),
          Text('Pick what your printer understands. Automatic is right for most printers.',
              style: AppText.caption.copyWith(color: AppColors.ink2)),
          const SizedBox(height: 8),
          _driverTile(c, 'auto', 'Automatic', detected == null ? 'Could not detect, uses PCL' : 'Detected: ${detected.name}',
              !p.driverIsManual),
          for (final d in allDrivers) _driverTile(c, d.id, d.name, d.description, p.driverIsManual && p.driver.id == d.id),
        ]),
      ),
    );
    if (picked == null) return;
    await store.setDriverOverride(dev.vidPid, picked == 'auto' ? null : picked);
    await p.applyDriverChoice();
  }

  static Widget _driverTile(BuildContext c, String id, String title, String sub, bool selected) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: AppText.bodyStrong),
        subtitle: Text(sub, style: AppText.caption.copyWith(color: AppColors.ink2)),
        trailing: selected ? Icon(Icons.check_circle_rounded, color: AppColors.primary) : null,
        onTap: () => Navigator.pop(c, id),
      );

  static Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(k, style: AppText.body.copyWith(color: AppColors.ink2)),
          const SizedBox(width: 16),
          Expanded(child: Text(v, textAlign: TextAlign.right, style: AppText.bodyStrong)),
        ]),
      );
}

class _Tip extends StatelessWidget {
  const _Tip({required this.text, required this.color, required this.iconColor});
  final String text;
  final Color color;
  final Color iconColor;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(18)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline_rounded, color: iconColor, size: 22),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: AppText.caption.copyWith(color: AppColors.ink, height: 1.45))),
        ]),
      );
}
