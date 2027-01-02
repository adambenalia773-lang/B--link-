import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../blp/controller.dart';
import '../blp/session.dart';
import '../blp/stats.dart';
import '../diag.dart';
import '../strings.dart';
import '../theme.dart';
import 'widgets.dart';

/// Shown on the SHARED phone. It is both:
///  - a test pattern (colour bars, grid, circle, moving bar, millisecond timer)
///    that the viewer inspects for picture accuracy and smoothness, and
///  - a touch recorder: targets that the viewer taps remotely; the landing
///    points are compared with where they should be.
class CalibrationScreen extends StatefulWidget {
  final SessionController ctl;
  const CalibrationScreen({super.key, required this.ctl});
  @override
  State<CalibrationScreen> createState() => _CalibrationScreenState();
}

class _CalibrationScreenState extends State<CalibrationScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _anim =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2000))..repeat();
  final Stopwatch _clock = Stopwatch()..start();
  final List<PtrEv> _ev = [];
  CalReport? _report;
  int _downs = 0;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    widget.ctl.onCalEnd = _finish;
    widget.ctl.sendCal(msgCalReady);
    Diag.log('calibration: opened, viewer notified');
  }

  @override
  void dispose() {
    widget.ctl.onCalEnd = null;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _anim.dispose();
    super.dispose();
  }

  void _rec(int kind, PointerEvent e, double dpr) {
    if (_report != null) return;
    _ev.add(PtrEv(kind, e.position.dx * dpr, e.position.dy * dpr, _clock.elapsedMilliseconds));
    if (kind == 0) setState(() => _downs++);
  }

  void _finish() {
    if (!mounted) return;
    final view = View.of(context);
    final size = view.physicalSize;
    final rep = evaluateControl(_ev, size.width, size.height);
    Diag.log('calibration: taps ${rep.taps}/${rep.tapsExpected} mean ${rep.meanPx.toStringAsFixed(1)}px '
        'max ${rep.maxPx.toStringAsFixed(1)}px drag moves ${rep.dragMoves}');
    setState(() => _report = rep);
    final json = jsonEncode(rep.toJson());
    widget.ctl.calReport.value = json; // shown in the test center on this side too
    widget.ctl.sendCal(msgCalReport, utf8.encode(json));
  }

  @override
  Widget build(BuildContext context) {
    final dpr = View.of(context).devicePixelRatio;
    final controlOk = widget.ctl.allowed.value.contains(PermKind.control);
    return Scaffold(
      backgroundColor: const Color(0xFF101010),
      body: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _rec(0, e, dpr),
        onPointerMove: (e) => _rec(1, e, dpr),
        onPointerUp: (e) => _rec(2, e, dpr),
        child: Stack(children: [
          Positioned.fill(
            child: CustomPaint(painter: _PatternPainter(_anim, _clock, _downs)),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: _panel(controlOk),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _panel(bool controlOk) {
    final r = _report;
    final theme = Theme.of(context);
    if (r == null) {
      return GlassCard(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(controlOk ? tr('cal_waiting') : tr('cal_need_control_sender'), textAlign: TextAlign.center),
          const SizedBox(height: 10),
          Text('${tr('cal_taps')}: $_downs', style: theme.textTheme.bodySmall),
          const SizedBox(height: 10),
          PrimaryButton(label: tr('cal_close'), outlined: true, onPressed: () => Navigator.of(context).maybePop()),
        ]),
      );
    }
    final v = verdictFor(r);
    return GlassCard(
      borderColor: v.color,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        StatusPill(text: v.text, color: v.color),
        const SizedBox(height: 10),
        ControlReportView(report: r),
        const SizedBox(height: 10),
        PrimaryButton(label: tr('cal_close'), onPressed: () => Navigator.of(context).maybePop()),
      ]),
    );
  }
}

/// Starting thresholds (to be tuned with real measurements): mean error under
/// 0.8% of the screen width is good, under 2% usable.
({Color color, String text}) verdictFor(CalReport r) {
  if (r.taps < r.tapsExpected) return (color: Palette.bad, text: tr('cal_missed'));
  if (r.meanPct <= 0.8 && r.maxPct <= 2.0) return (color: Palette.ok, text: tr('cal_good'));
  if (r.meanPct <= 2.0) return (color: Palette.warn, text: tr('cal_usable'));
  return (color: Palette.bad, text: tr('cal_poor'));
}

class ControlReportView extends StatelessWidget {
  final CalReport report;
  const ControlReportView({super.key, required this.report});

  @override
  Widget build(BuildContext context) {
    final r = report;
    String f(double v) => v.toStringAsFixed(1);
    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(k, style: const TextStyle(color: Palette.textDim))),
            const SizedBox(width: 8),
            Flexible(
              child: Directionality(textDirection: TextDirection.ltr, child: Text(v, style: const TextStyle(fontWeight: FontWeight.w600))),
            ),
          ]),
        );
    return Column(children: [
      row(tr('cal_taps'), '${r.taps} / ${r.tapsExpected}'),
      row(tr('cal_mean'), '${f(r.meanPx)} px (${r.meanPct.toStringAsFixed(2)}%)'),
      row(tr('cal_max'), '${f(r.maxPx)} px (${r.maxPct.toStringAsFixed(2)}%)'),
      row(tr('cal_bias'), 'x ${f(r.biasX)}  y ${f(r.biasY)} px'),
      row(tr('cal_drag'), r.dragSeen
          ? '${tr('cal_drag_end')} ${f(r.dragEndPx)} px · ${tr('cal_drag_line')} ${f(r.dragOffLinePx)} px · ${r.dragMoves} ${tr('cal_moves')}'
          : tr('cal_drag_none')),
    ]);
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter(this.anim, this.clock, this.downs) : super(repaint: anim);
  final Animation<double> anim;
  final Stopwatch clock;
  final int downs;

  void _text(Canvas c, String s, Offset at, double size, {Color color = Colors.white, bool center = true}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(color: color, fontSize: size, fontWeight: FontWeight.w700)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, center ? at - Offset(tp.width / 2, tp.height / 2) : at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;

    // colour bars (for colour accuracy)
    const bars = [Colors.white, Color(0xFFFFFF00), Color(0xFF00FFFF), Color(0xFF00FF00), Color(0xFFFF00FF), Color(0xFFFF0000), Color(0xFF0000FF), Colors.black];
    final bw = w / bars.length;
    for (var i = 0; i < bars.length; i++) {
      canvas.drawRect(Rect.fromLTWH(i * bw, 0, bw + 1, h * 0.035), Paint()..color = bars[i]);
    }

    // 10% grid (for geometry / aspect)
    final grid = Paint()
      ..color = const Color(0x33FFFFFF)
      ..strokeWidth = 1;
    for (var i = 1; i < 10; i++) {
      canvas.drawLine(Offset(w * i / 10, 0), Offset(w * i / 10, h), grid);
      canvas.drawLine(Offset(0, h * i / 10), Offset(w, h * i / 10), grid);
    }

    // fine lines (for sharpness)
    final fine = Paint()
      ..color = Colors.white
      ..strokeWidth = 1;
    for (var i = 0; i < 24; i++) {
      final y = h * 0.045 + i * 2.0;
      canvas.drawLine(Offset(w * 0.2, y), Offset(w * 0.8, y), fine);
    }

    // a true circle (looks oval if the aspect ratio is wrong)
    final cc = Offset(w / 2, h * 0.30);
    canvas.drawCircle(cc, math.min(w, h) * 0.16, Paint()
      ..color = Palette.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4);

    // targets for the remote taps
    for (var k = 0; k < calGrid.length; k++) {
      final p = Offset(calGrid[k].$1 * (w - 1), calGrid[k].$2 * (h - 1));
      final next = k == downs;
      final done = k < downs;
      final col = done ? Palette.ok : (next ? Palette.warn : Colors.white70);
      canvas.drawCircle(p, 26, Paint()
        ..color = col
        ..style = PaintingStyle.stroke
        ..strokeWidth = next ? 5 : 3);
      canvas.drawLine(p - const Offset(12, 0), p + const Offset(12, 0), Paint()..color = col..strokeWidth = 2);
      canvas.drawLine(p - const Offset(0, 12), p + const Offset(0, 12), Paint()..color = col..strokeWidth = 2);
      _text(canvas, '${k + 1}', p + const Offset(0, 44), 16, color: col);
    }

    // drag lane
    final a = Offset(calDragStart.$1 * (w - 1), calDragStart.$2 * (h - 1));
    final b = Offset(calDragEnd.$1 * (w - 1), calDragEnd.$2 * (h - 1));
    canvas.drawLine(a, b, Paint()
      ..color = Palette.accent2
      ..strokeWidth = 3);
    canvas.drawCircle(a, 14, Paint()..color = Palette.accent2);
    canvas.drawCircle(b, 14, Paint()
      ..color = Palette.accent2
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3);

    // moving bar at constant speed (for smoothness)
    final x = anim.value * w;
    canvas.drawRect(Rect.fromLTWH(x - 6, h * 0.80, 12, h * 0.07), Paint()..color = Colors.white);

    // millisecond timer: photograph both screens, the difference is the real latency
    _text(canvas, '${clock.elapsedMilliseconds} ms', Offset(w / 2, h * 0.58), 44);
  }

  @override
  bool shouldRepaint(_PatternPainter old) => old.downs != downs;
}
