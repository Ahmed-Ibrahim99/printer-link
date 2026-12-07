import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../net/discovery.dart';
import '../net/network_printer.dart';
import 'theme.dart';
import 'widgets.dart';

/// Adds a printer by IP address or host name (Figma 12d).
class AddIpScreen extends StatefulWidget {
  const AddIpScreen({super.key, this.discovery});
  final PrinterDiscovery? discovery;

  @override
  State<AddIpScreen> createState() => _AddIpScreenState();
}

class _AddIpScreenState extends State<AddIpScreen> {
  final _host = TextEditingController();
  final _name = TextEditingController();
  String _protocol = 'auto';
  bool _checking = false;
  bool _adding = false;
  NetworkPrinter? _result;
  String? _error;

  @override
  void dispose() {
    _host.dispose();
    _name.dispose();
    super.dispose();
  }

  static final _hostPattern = RegExp(r'^[A-Za-z0-9.\-:\[\]]+$');

  PrinterDiscovery get _discovery =>
      widget.discovery ?? PrinterDiscovery(AppScope.of(context).printer.netPlatform ?? ChannelNetPlatform());

  Future<NetworkPrinter?> _check() async {
    final host = _host.text.trim().replaceAll(RegExp(r'^(ipps?|https?)://'), '').split('/').first;
    if (host.isEmpty || !_hostPattern.hasMatch(host)) {
      setState(() => _error = 'Enter an address like 192.168.1.34 or printer.local');
      return null;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _checking = true;
      _error = null;
      _result = null;
    });
    await AppScope.of(context).printer.netPlatform?.preferWifi(true);
    final p = await _discovery.checkAddress(host, protocol: _protocol, name: _name.text);
    if (!mounted) return null;
    setState(() {
      _checking = false;
      _result = p;
      _error = p == null
          ? 'No printer answered at $host${_protocol == 'auto' ? '' : ' (${_label(_protocol)})'}. '
                'Check the address and that the printer is on.'
          : null;
    });
    return p;
  }

  Future<void> _add() async {
    final p = _result ?? await _check();
    if (p == null || !mounted) return;
    final scope = AppScope.of(context);
    setState(() => _adding = true);
    final named = _name.text.trim().isNotEmpty ? p.copyWith(name: _name.text.trim(), manual: true) : p;
    final ok = await scope.printer.connectNetwork(named);
    if (!mounted) return;
    setState(() => _adding = false);
    await scope.store.savePrinter(ok ? (scope.printer.network ?? named) : named);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok ? '${scope.printer.displayName} added' : 'Saved, but: ${scope.printer.error ?? 'could not connect'}',
        ),
      ),
    );
    Navigator.of(context).popUntil((r) => r.isFirst);
  }

  static String _label(String p) => switch (p) {
    'ipp' => 'IPP',
    'ipps' => 'IPPS',
    'raw' => 'RAW 9100',
    _ => 'Auto',
  };

  InputDecoration _deco(String hint) => InputDecoration(
    hintText: hint,
    filled: true,
    fillColor: AppColors.surface,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: AppColors.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: AppColors.primary, width: 2),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final r = _result;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const TopBar(title: 'Add by IP address'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  Text('Enter the printer’s address', style: AppText.title),
                  const SizedBox(height: 4),
                  Text(
                    'Find it on the printer’s network status page or in your router’s device list.',
                    style: AppText.body.copyWith(color: AppColors.ink2),
                  ),
                  const SizedBox(height: 18),
                  Text('IP address or host name', style: AppText.label.copyWith(color: AppColors.ink2)),
                  const SizedBox(height: 6),
                  TextField(
                    key: const ValueKey('ip-field'),
                    controller: _host,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    style: AppText.bodyStrong,
                    decoration: _deco('e.g. 192.168.1.34 or printer.local'),
                    onChanged: (_) => setState(() => _result = null),
                    onSubmitted: (_) => _check(),
                  ),
                  const SizedBox(height: 16),
                  Text('Protocol', style: AppText.label.copyWith(color: AppColors.ink2)),
                  const SizedBox(height: 6),
                  Segmented<String>(
                    expand: true,
                    options: const {'auto': 'Auto', 'ipp': 'IPP', 'ipps': 'IPPS', 'raw': 'RAW 9100'},
                    value: _protocol,
                    onChanged: (v) => setState(() {
                      _protocol = v;
                      _result = null;
                    }),
                  ),
                  const SizedBox(height: 16),
                  Text('Name (optional)', style: AppText.label.copyWith(color: AppColors.ink2)),
                  const SizedBox(height: 6),
                  TextField(controller: _name, style: AppText.bodyStrong, decoration: _deco('e.g. Office printer')),
                  const SizedBox(height: 16),
                  if (_error != null)
                    TipBox(text: _error!, icon: Icons.error_outline_rounded, warning: true)
                  else if (r != null)
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: AppColors.successBg, borderRadius: BorderRadius.circular(18)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.check_rounded, color: AppColors.success, size: 18),
                              const SizedBox(width: 8),
                              Text('Printer answered', style: AppText.label.copyWith(color: AppColors.success)),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            [
                              r.model ?? r.name,
                              r.protocolLabel,
                              if (r.color == true) 'colour',
                              if (r.duplex == true) '2‑sided',
                              if (r.hasScanner) 'scanner (eSCL)',
                            ].join(' · '),
                            style: AppText.caption.copyWith(color: AppColors.ink),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            BottomBar(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LlButton(
                    label: 'Add printer',
                    icon: Icons.add_rounded,
                    loading: _adding,
                    onPressed: _checking ? null : _add,
                  ),
                  const SizedBox(height: 10),
                  LlButton(
                    label: 'Test connection',
                    icon: Icons.refresh_rounded,
                    primary: false,
                    loading: _checking,
                    onPressed: _adding ? null : _check,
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
