import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../printer/printer_controller.dart';
import 'help_screen.dart';
import 'theme.dart';
import 'widgets.dart';
import 'wifi_printers_screen.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key});

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  bool _working = false;
  PrinterController? _printer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final p = AppScope.of(context).printer;
    if (_printer != p) {
      _printer?.removeListener(_onChange);
      _printer = p..addListener(_onChange);
    }
  }

  @override
  void dispose() {
    _printer?.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    final p = _printer!;
    if (p.isReady && mounted && ModalRoute.of(context)?.isCurrent == true) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${p.displayName} is connected')));
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _search() async {
    setState(() => _working = true);
    final p = _printer!;
    if (p.state == ConnState.needsPermission) {
      await p.connect();
    } else {
      await p.refresh();
    }
    if (mounted) setState(() => _working = false);
  }

  Future<void> _eject() async {
    setState(() => _working = true);
    final ok = await _printer!.ejectSmartInstall();
    if (!mounted) return;
    setState(() => _working = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? 'Switching the printer to print mode… it reconnects in a few seconds.'
            : 'Could not switch modes. Turn off Smart Install once from a PC (see Help).')));
    if (ok) {
      await Future<void>.delayed(const Duration(seconds: 4));
      await _printer!.refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppScope.of(context).printer;
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: p,
          builder: (context, _) {
            final state = p.state;
            final (tone, chip) = switch (state) {
              ConnState.needsPermission => (ChipTone.busy, 'Printer found'),
              ConnState.searching || ConnState.connecting => (ChipTone.busy, p.statusText),
              ConnState.error => (ChipTone.error, 'Connection problem'),
              ConnState.smartInstall => (ChipTone.error, 'Smart Install mode'),
              ConnState.ready || ConnState.busy => (ChipTone.ready, 'Connected'),
              ConnState.noDevice => (ChipTone.offline, 'Waiting for printer'),
            };
            final title = switch (state) {
              ConnState.needsPermission => 'Allow USB access',
              ConnState.smartInstall => 'One more step',
              ConnState.error => 'Let’s fix the connection',
              _ => 'Plug in your printer',
            };
            final text = switch (state) {
              ConnState.needsPermission =>
                'Android needs your permission before PrintLink can talk to the printer. Tap the button and choose “OK”.',
              ConnState.smartInstall =>
                'The printer is in HP Smart Install mode and shows up as a CD-ROM. PrintLink can switch it to printer mode.',
              ConnState.error => p.error ?? 'Something went wrong. Unplug the cable, plug it back in and try again.',
              _ => 'Connect your printer to the phone with its USB cable and an OTG adapter. PrintLink works with HP, Canon, Brother and most other USB printers. No Wi-Fi or drivers needed.',
            };
            return Column(children: [
              const TopBar(title: 'Connect printer'),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                  children: [
                    const _Illustration(),
                    const SizedBox(height: 22),
                    Center(child: StatusChip(tone: tone, label: chip)),
                    const SizedBox(height: 10),
                    Text(title, textAlign: TextAlign.center, style: AppText.display),
                    const SizedBox(height: 8),
                    Text(text, textAlign: TextAlign.center, style: AppText.body.copyWith(color: AppColors.ink2)),
                    const SizedBox(height: 22),
                    AppCard(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Column(children: const [
                        _Step(1, 'Turn the printer on', 'Wait until it is ready (lights stop blinking)'),
                        _Step(2, 'Connect the USB cable', 'Use a USB-C / Micro-USB OTG adapter'),
                        _Step(3, 'Allow USB access', 'Tap “OK” when Android asks'),
                      ]),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: Column(children: [
                  if (state == ConnState.smartInstall)
                    LlButton(label: 'Switch to printer mode', icon: Icons.swap_horiz_rounded, loading: _working, onPressed: _eject)
                  else
                    LlButton(
                      label: state == ConnState.needsPermission ? 'Allow USB access' : 'Search for printer',
                      icon: state == ConnState.needsPermission ? Icons.usb_rounded : Icons.refresh_rounded,
                      loading: _working || state == ConnState.connecting,
                      onPressed: _search,
                    ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: LlButton(
                        label: 'Use Wi-Fi',
                        icon: Icons.wifi_rounded,
                        primary: false,
                        onPressed: () => Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => const WifiPrintersScreen())),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: LlButton(
                        label: 'Help',
                        icon: Icons.help_outline_rounded,
                        primary: false,
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HelpScreen())),
                      ),
                    ),
                  ]),
                ]),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

class _Illustration extends StatefulWidget {
  const _Illustration();

  @override
  State<_Illustration> createState() => _IllustrationState();
}

class _IllustrationState extends State<_Illustration> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget dots(bool reverse) => AnimatedBuilder(
          animation: _c,
          builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 0; i < 3; i++)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.primary.withValues(
                      alpha: (((_c.value * 3 - (reverse ? 2 - i : i)) % 3) < 1) ? 0.9 : 0.3),
                ),
              ),
          ]),
        );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
      decoration: BoxDecoration(color: AppColors.tint, borderRadius: BorderRadius.circular(28)),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        IconBox(Icons.smartphone_rounded, size: 64, radius: 20, bg: AppColors.surface),
        const SizedBox(width: 8),
        dots(false),
        const SizedBox(width: 6),
        IconBox(Icons.usb_rounded, size: 36, radius: 999, bg: AppColors.primary, fg: Colors.white),
        const SizedBox(width: 6),
        dots(true),
        const SizedBox(width: 8),
        IconBox(Icons.print_rounded, size: 64, radius: 20, bg: AppColors.surface),
      ]),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step(this.n, this.title, this.subtitle);
  final int n;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: AppColors.primary, shape: BoxShape.circle),
            child: Text('$n', style: AppText.label.copyWith(color: Colors.white)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: AppText.bodyStrong),
              Text(subtitle, style: AppText.caption.copyWith(color: AppColors.ink2)),
            ]),
          ),
        ]),
      );
}
