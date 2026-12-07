import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../net/discovery.dart';
import '../net/network_printer.dart';
import 'add_ip_screen.dart';
import 'net_widgets.dart';
import 'theme.dart';
import 'widgets.dart';
import 'wifi_direct_screen.dart';

/// Finds printers on the phone's Wi-Fi network (Figma 12a, 12b, 12e, 12f).
class WifiPrintersScreen extends StatefulWidget {
  const WifiPrintersScreen({super.key, this.discovery});

  /// For tests; defaults to DNS-SD + subnet probe on the real network.
  final PrinterDiscovery? discovery;

  @override
  State<WifiPrintersScreen> createState() => _WifiPrintersScreenState();
}

class _WifiPrintersScreenState extends State<WifiPrintersScreen> {
  WifiState? _wifi;
  List<NetworkPrinter> _found = const [];
  bool _searching = false;
  StreamSubscription<List<NetworkPrinter>>? _sub;
  String? _connecting;
  late NetPlatform _platform;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _platform = AppScope.of(context).printer.netPlatform ?? ChannelNetPlatform();
    _start();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    await _sub?.cancel();
    final wifi = await _platform.wifiState();
    if (!mounted) return;
    setState(() {
      _wifi = wifi;
      _found = const [];
      _searching = wifi.connected;
    });
    if (!wifi.connected) return;
    final d = widget.discovery ?? PrinterDiscovery(_platform);
    _sub = d.search().listen(
      (l) {
        if (mounted) setState(() => _found = l);
      },
      onDone: () {
        if (mounted) setState(() => _searching = false);
      },
    );
  }

  Future<void> _connect(NetworkPrinter p) async {
    if (_connecting != null) return;
    final scope = AppScope.of(context);
    setState(() => _connecting = p.id);
    await _sub?.cancel();
    final ok = await scope.printer.connectNetwork(p);
    if (!mounted) return;
    setState(() {
      _connecting = null;
      _searching = false;
    });
    final messenger = ScaffoldMessenger.of(context);
    if (ok) {
      await scope.store.savePrinter(scope.printer.network ?? p);
      messenger.showSnackBar(SnackBar(content: Text('${scope.printer.displayName} is ready')));
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } else {
      messenger.showSnackBar(SnackBar(content: Text(scope.printer.error ?? 'Could not connect to ${p.name}')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final wifi = _wifi;
    final network = _found.where((p) => !p.direct).toList();
    final direct = _found.where((p) => p.direct).toList();
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            TopBar(
              title: 'Wi‑Fi printers',
              trailing: wifi?.connected == true && !_searching
                  ? IconButton(
                      tooltip: 'Search again',
                      onPressed: _start,
                      icon: Icon(Icons.refresh_rounded, color: AppColors.primary),
                    )
                  : null,
            ),
            Expanded(
              child: wifi == null
                  ? const Center(child: CircularProgressIndicator())
                  : !wifi.connected
                  ? _NotOnWifi(platform: _platform, onRetry: _start)
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                      children: [
                        if (_searching) ...[
                          Radar(found: _found.length),
                          const SizedBox(height: 16),
                          Text('Looking for printers…', style: AppText.title, textAlign: TextAlign.center),
                          const SizedBox(height: 4),
                          Text(
                            'Searching your Wi‑Fi for AirPrint, IPP and Mopria printers and scanners.',
                            style: AppText.body.copyWith(color: AppColors.ink2),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                        ],
                        if (!_searching && _found.isEmpty) ...[
                          const SizedBox(height: 12),
                          const StateHero(
                            icon: Icons.search_off_rounded,
                            warning: true,
                            title: 'No printers found',
                            text: 'The printer may be asleep, on another network, or have network discovery switched off.',
                          ),
                          const SizedBox(height: 20),
                          const StepsCard(
                            steps: [
                              ('Wake the printer', 'Press any button or print from its panel'),
                              ('Same Wi‑Fi?', 'Guest networks often block printers'),
                              ('Use its IP address', 'Print a network report from the printer’s menu'),
                            ],
                          ),
                        ],
                        if (network.isNotEmpty) ...[
                          SectionLabel(_searching ? 'Found so far' : 'On your Wi‑Fi · ${network.length} found'),
                          _list(network),
                        ],
                        if (direct.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          const SectionLabel('Wi‑Fi Direct'),
                          _list(direct),
                        ],
                        if (!wifi.hasInternet) ...[
                          const SizedBox(height: 12),
                          const TipBox(
                            text:
                                'This Wi‑Fi has no internet — probably a printer’s Wi‑Fi Direct network. '
                                'PrintLink talks to the printer over it; mobile data keeps working.',
                          ),
                        ],
                      ],
                    ),
            ),
            if (wifi != null)
              BottomBar(
                child: Row(
                  children: [
                    Expanded(
                      child: LlButton(
                        label: 'Add by IP',
                        icon: Icons.language_rounded,
                        primary: !wifi.connected ? false : _found.isEmpty && !_searching,
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddIpScreen())),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: LlButton(
                        label: 'Wi‑Fi Direct',
                        icon: Icons.router_outlined,
                        primary: false,
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WifiDirectScreen())),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _list(List<NetworkPrinter> items) => AppCard(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    child: Column(
      children: [
        for (var i = 0; i < items.length; i++)
          PrinterRow(
            icon: items[i].direct ? Icons.router_outlined : Icons.print_rounded,
            iconColor: items[i].direct ? AppColors.violet : null,
            title: items[i].model != null && items[i].name.startsWith('Printer at ') ? items[i].model! : items[i].name,
            subtitle: '${items[i].host} · ${items[i].protocolLabel}',
            tags: printerTags(items[i]),
            divider: i < items.length - 1,
            trailing: _connecting == items[i].id
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                : null,
            onTap: () => _connect(items[i]),
          ),
      ],
    ),
  );
}

class _NotOnWifi extends StatelessWidget {
  const _NotOnWifi({required this.platform, required this.onRetry});
  final NetPlatform platform;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
    children: [
      const StateHero(
        icon: Icons.wifi_off_rounded,
        danger: true,
        title: 'Turn on Wi‑Fi',
        text: 'Your phone isn’t on Wi‑Fi. Connect to the same network as your printer to find it.',
      ),
      const SizedBox(height: 24),
      LlButton(
        label: 'Open Wi‑Fi settings',
        icon: Icons.wifi_rounded,
        onPressed: () async {
          await platform.openWifiSettings();
        },
      ),
      const SizedBox(height: 10),
      LlButton(label: 'Check again', icon: Icons.refresh_rounded, primary: false, onPressed: onRetry),
      const SizedBox(height: 20),
      const TipBox(icon: Icons.usb_rounded, text: 'Printer has no Wi‑Fi? Use a USB cable with an OTG adapter instead.'),
    ],
  );
}
