import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../data/app_store.dart';
import '../print/print_job.dart';
import 'theme.dart';
import 'widgets.dart';

class PrintingScreen extends StatefulWidget {
  const PrintingScreen({super.key, required this.job});
  final PrintJob job;

  @override
  State<PrintingScreen> createState() => _PrintingScreenState();
}

class _PrintingScreenState extends State<PrintingScreen> {
  bool _started = false;
  bool _recorded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final store = AppScope.of(context).store;
    widget.job.addListener(() => _onJob(store));
    // start after this frame: run() notifies listeners synchronously
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.job.run());
  }

  void _onJob(AppStore store) {
    final j = widget.job;
    if (j.isFinished && !_recorded) {
      _recorded = true;
      if (j.phase == JobPhase.done) {
        HapticFeedback.mediumImpact();
      }
      if (j.phase != JobPhase.cancelled) {
        store.addRecent(
          RecentJob(
            title: j.source.title,
            kind: j.source.kind,
            pages: j.phase == JobPhase.done ? j.totalSheets : j.sheetsSent,
            time: DateTime.now(),
            ok: j.phase == JobPhase.done,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    return PopScope(
      canPop: job.isFinished,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmCancel();
      },
      child: Scaffold(
        body: SafeArea(
          child: ListenableBuilder(
            listenable: job,
            builder: (context, _) => AnimatedSwitcher(
              duration: const Duration(milliseconds: 350),
              child: job.phase == JobPhase.done
                  ? _Done(key: const ValueKey('done'), job: job)
                  : job.isFinished
                  ? _Failed(key: const ValueKey('failed'), job: job)
                  : _Progress(key: const ValueKey('progress'), job: job, onCancel: _confirmCancel),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmCancel() async {
    if (widget.job.isFinished) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Cancel printing?'),
        content: const Text('Pages already sent may still come out of the printer.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep printing')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Cancel job')),
        ],
      ),
    );
    if (ok == true) await widget.job.cancel();
  }
}

class _Progress extends StatelessWidget {
  const _Progress({super.key, required this.job, required this.onCancel});
  final PrintJob job;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final pct = (job.fraction * 100).round();
    final current = math.min(job.sheetsSent + 1, math.max(job.totalSheets, 1));
    final step = job.stepIndex;
    final printer = AppScope.of(context).printer;
    return Column(
      children: [
        TopBar(title: 'Printing', leadingIcon: Icons.close_rounded, onBack: onCancel),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            children: [
              Center(
                child: SizedBox(
                  width: 210,
                  height: 210,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: job.fraction),
                    duration: const Duration(milliseconds: 400),
                    builder: (context, v, _) => CustomPaint(
                      painter: _RingPainter(v),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('$pct%', style: AppText.display),
                            Text(
                              job.totalSheets == 0 ? 'Starting' : 'Page $current of ${job.totalSheets}',
                              style: AppText.label.copyWith(color: AppColors.ink2),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const Center(
                child: StatusChip(tone: ChipTone.busy, label: 'Printing'),
              ),
              const SizedBox(height: 8),
              Text(
                job.phase == JobPhase.sending ? 'Sending to printer…' : 'Preparing pages…',
                textAlign: TextAlign.center,
                style: AppText.title,
              ),
              const SizedBox(height: 6),
              Text(
                'Keep the cable connected. Pages come out one by one.',
                textAlign: TextAlign.center,
                style: AppText.body.copyWith(color: AppColors.ink2),
              ),
              const SizedBox(height: 20),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Column(
                  children: [
                    _StepRow('Preparing pages', 'Rendered at 600 dpi', step > 0 ? 1 : (step == 0 ? 0 : -1)),
                    _StepRow(
                      'Compressing',
                      'JBIG for ${printer.displayName}',
                      step >= 2 ? 1 : (step >= 0 && job.sheetsSent == 0 ? 0 : 1),
                    ),
                    _StepRow('Sending over USB', _mb(job.bytesSent), step == 2 ? 0 : (step > 2 ? 1 : -1)),
                    _StepRow('Finished', step >= 3 ? (job.message ?? 'Finishing') : '—', step >= 3 ? 0 : -1),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: LlButton(label: 'Cancel printing', icon: Icons.close_rounded, primary: false, onPressed: onCancel),
        ),
      ],
    );
  }

  static String _mb(int b) =>
      b < 1024 * 1024 ? '${(b / 1024).toStringAsFixed(0)} KB sent' : '${(b / 1048576).toStringAsFixed(1)} MB sent';
}

/// state: 1 done, 0 active, -1 pending
class _StepRow extends StatelessWidget {
  const _StepRow(this.title, this.subtitle, this.state);
  final String title;
  final String subtitle;
  final int state;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 9),
    child: Row(
      children: [
        if (state == 1)
          IconBox(Icons.check_rounded, size: 30, radius: 999, bg: AppColors.successBg, fg: AppColors.success)
        else if (state == 0)
          Container(
            width: 30,
            height: 30,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: AppColors.tint, shape: BoxShape.circle),
            child: const CircularProgressIndicator(strokeWidth: 2),
          )
        else
          IconBox(Icons.schedule_rounded, size: 30, radius: 999, bg: AppColors.bg, fg: AppColors.ink3),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: AppText.bodyStrong.copyWith(color: state < 0 ? AppColors.ink3 : AppColors.ink)),
              Text(
                subtitle,
                style: AppText.caption.copyWith(color: AppColors.ink2),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value);
  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 16.0;
    final rect = Offset.zero & size;
    final r = rect.deflate(stroke / 2);
    canvas.drawArc(
      r,
      0,
      math.pi * 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = AppColors.tint,
    );
    if (value > 0) {
      canvas.drawArc(
        r,
        -math.pi / 2,
        math.pi * 2 * value,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          // primary at both ends so the round start cap has no colour seam
          ..shader = SweepGradient(
            colors: [AppColors.primary, AppColors.violet, AppColors.primary],
            stops: [0.0, 0.6, 1.0],
            transform: const GradientRotation(-math.pi / 2),
          ).createShader(rect),
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.value != value;
}

class _Done extends StatelessWidget {
  const _Done({super.key, required this.job});
  final PrintJob job;

  @override
  Widget build(BuildContext context) {
    final s = job.settings;
    final secs = job.elapsed.inSeconds;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 60, 20, 20),
            children: [
              Center(
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.6, end: 1),
                  duration: const Duration(milliseconds: 500),
                  curve: Curves.elasticOut,
                  builder: (context, v, child) => Transform.scale(scale: v, child: child),
                  child: Container(
                    width: 150,
                    height: 150,
                    decoration: BoxDecoration(color: AppColors.successBg, shape: BoxShape.circle),
                    alignment: Alignment.center,
                    child: Container(
                      width: 96,
                      height: 96,
                      decoration: BoxDecoration(
                        color: AppColors.success,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.success.withValues(alpha: 0.35),
                            blurRadius: 24,
                            offset: const Offset(0, 10),
                            spreadRadius: -6,
                          ),
                        ],
                      ),
                      child: const Icon(Icons.check_rounded, color: Colors.white, size: 48),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text('All done!', textAlign: TextAlign.center, style: AppText.display),
              const SizedBox(height: 6),
              Text(
                '${job.totalSheets} ${job.totalSheets == 1 ? 'page was' : 'pages were'} sent to your ${AppScope.of(context).printer.displayName}.',
                textAlign: TextAlign.center,
                style: AppText.body.copyWith(color: AppColors.ink2),
              ),
              const SizedBox(height: 20),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Column(
                  children: [
                    _kv('Document', job.source.title),
                    _kv(
                      'Pages',
                      '${s.selectedPages(job.source.pageCount).length} × ${s.copies} ${s.copies == 1 ? 'copy' : 'copies'}',
                    ),
                    _kv('Paper', s.paper.label),
                    _kv('Time', secs < 1 ? 'Under a second' : '$secs seconds'),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: Column(
            children: [
              LlButton(
                label: 'Print something else',
                icon: Icons.print_rounded,
                onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst),
              ),
              const SizedBox(height: 10),
              LlButton(label: 'Print again', primary: false, onPressed: () => Navigator.of(context).pop()),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kv(String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 9),
    child: Row(
      children: [
        Text(k, style: AppText.body.copyWith(color: AppColors.ink2)),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            v,
            textAlign: TextAlign.right,
            style: AppText.bodyStrong,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ),
  );
}

class _Failed extends StatelessWidget {
  const _Failed({super.key, required this.job});
  final PrintJob job;

  @override
  Widget build(BuildContext context) {
    final cancelled = job.phase == JobPhase.cancelled;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 60, 20, 20),
            children: [
              Center(
                child: Container(
                  width: 130,
                  height: 130,
                  decoration: BoxDecoration(
                    color: cancelled ? AppColors.border : AppColors.dangerBg,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    cancelled ? Icons.block_rounded : Icons.error_outline_rounded,
                    size: 56,
                    color: cancelled ? AppColors.ink2 : AppColors.danger,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                cancelled ? 'Printing cancelled' : 'Printing failed',
                textAlign: TextAlign.center,
                style: AppText.display,
              ),
              const SizedBox(height: 8),
              Text(
                job.message ?? '',
                textAlign: TextAlign.center,
                style: AppText.body.copyWith(color: AppColors.ink2),
              ),
              if (job.sheetsSent > 0) ...[
                const SizedBox(height: 8),
                Text(
                  '${job.sheetsSent} of ${job.totalSheets} pages were sent.',
                  textAlign: TextAlign.center,
                  style: AppText.caption.copyWith(color: AppColors.ink2),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: Column(
            children: [
              LlButton(
                label: 'Back to preview',
                icon: Icons.refresh_rounded,
                onPressed: () => Navigator.of(context).pop(),
              ),
              const SizedBox(height: 10),
              LlButton(
                label: 'Back to home',
                primary: false,
                onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
