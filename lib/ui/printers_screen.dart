import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../net/network_printer.dart';
import '../printer/printer_controller.dart';
import 'add_printer_screen.dart';
import 'net_widgets.dart';
import 'theme.dart';
import 'widgets.dart';

/// Connected and saved printers (Figma 13).
class PrintersScreen extends StatefulWidget {
  const PrintersScreen({super.key});

  @override
  State<PrintersScreen> createState() => _PrintersScreenState();
}

class _PrintersScreenState extends State<PrintersScreen> {
  String? _connecting;

  Future<void> _use(NetworkPrinter p) async {
    final scope = AppScope.of(context);
    setState(() => _connecting = p.id);
    final ok = await scope.printer.connectNetwork(p);
    if (!mounted) return;
    setState(() => _connecting = null);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? '${scope.printer.displayName} is ready' : (scope.printer.error ?? 'Could not connect')),
      ),
    );
  }

  Future<void> _menu(NetworkPrinter p) async {
    final scope = AppScope.of(context);
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(p.name, style: AppText.headline),
              subtitle: Text('${p.host} · ${p.protocolLabel}'),
            ),
            ListTile(
              leading: const Icon(Icons.star_outline_rounded),
              title: const Text('Use by default'),
              onTap: () => Navigator.pop(c, 'default'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(c, 'rename'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: AppColors.danger),
              title: Text('Forget this printer', style: TextStyle(color: AppColors.danger)),
              onTap: () => Navigator.pop(c, 'forget'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'default':
        await scope.store.setDefaultPrinter(p);
      case 'rename':
        final name = await renameDialog(context, p.name);
        if (name != null && name.trim().isNotEmpty) {
          await scope.store.renamePrinter(p, name.trim());
        }
      case 'forget':
        await scope.store.forgetPrinter(p);
        if (scope.printer.network?.id == p.id) await scope.printer.disconnectNetwork();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final p = scope.printer;
    final store = scope.store;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListenableBuilder(
          listenable: Listenable.merge([p, store]),
          builder: (context, _) {
            final current = p.isNetwork ? p.network : null;
            final saved = store.savedPrinters.where((s) => s.id != current?.id && s.host != current?.host).toList();
            final (tone, chip) = printerChip(p);
            final showCurrent = p.isConnected || p.state == ConnState.connecting || (p.isNetwork && p.network != null);
            return Column(
              children: [
                const TopBar(title: 'Printers'),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    children: [
                      if (showCurrent) ...[
                        const SectionLabel('In use'),
                        AppCard(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                          child: PrinterRow(
                            icon: p.isNetwork ? Icons.wifi_rounded : Icons.usb_rounded,
                            title: p.displayName,
                            subtitle: '${p.connectionLabel} · ${p.driver.name}',
                            tags: [
                              StatusChip(tone: tone, label: chip),
                              if (p.canScan) const Tag('Scan'),
                            ],
                            divider: false,
                            trailing: current != null && store.defaultPrinterId == current.id
                                ? Icon(Icons.star_rounded, color: AppColors.warning)
                                : const SizedBox.shrink(),
                            onLongPress: current == null ? null : () => _menu(current),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (saved.isNotEmpty) ...[
                        const SectionLabel('Saved Wi‑Fi printers'),
                        AppCard(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                          child: Column(
                            children: [
                              for (var i = 0; i < saved.length; i++)
                                PrinterRow(
                                  icon: saved[i].manual ? Icons.language_rounded : Icons.print_rounded,
                                  dim: true,
                                  title: saved[i].name,
                                  subtitle: '${saved[i].host} · ${saved[i].protocolLabel}',
                                  tags: printerTags(saved[i]),
                                  divider: i < saved.length - 1,
                                  trailing: _connecting == saved[i].id
                                      ? const SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: CircularProgressIndicator(strokeWidth: 2.5),
                                        )
                                      : IconButton(
                                          tooltip: 'More',
                                          onPressed: () => _menu(saved[i]),
                                          icon: Icon(Icons.more_vert_rounded, color: AppColors.ink3),
                                        ),
                                  onTap: () => _use(saved[i]),
                                ),
                            ],
                          ),
                        ),
                      ],
                      if (!showCurrent && saved.isEmpty) ...[
                        const SizedBox(height: 40),
                        const StateHero(
                          icon: Icons.print_disabled_outlined,
                          title: 'No printers yet',
                          text: 'Plug in a USB printer or add one on your Wi‑Fi.',
                        ),
                      ],
                      const SizedBox(height: 12),
                      const TipBox(
                        text: 'A USB printer you plug in is used automatically. Long‑press a Wi‑Fi printer to rename it or make it the default.',
                      ),
                    ],
                  ),
                ),
                BottomBar(
                  child: LlButton(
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
}

Future<String?> renameDialog(BuildContext context, String current) {
  final c = TextEditingController(text: current);
  return showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Rename printer'),
      content: TextField(controller: c, autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Save')),
      ],
    ),
  );
}
