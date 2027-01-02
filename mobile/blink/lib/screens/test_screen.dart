import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../blp/controller.dart';
import '../blp/quality.dart';
import '../blp/stats.dart';
import '../diag.dart';
import '../native/sender_pipeline.dart';
import '../native/viewer_pipeline.dart';
import '../strings.dart';
import '../theme.dart';
import 'calibration_screen.dart';
import 'widgets.dart';

/// Measures, between the two real devices: the link (latency, jitter, loss,
/// delivered throughput), the picture (fps, bitrate, drops, size, aspect) and
/// control accuracy. Opened from the sender session or the viewer lobby.
class TestScreen extends StatefulWidget {
  final SessionController ctl;
  final SenderPipeline? sender; // set on the shared phone
  final ViewerPipeline? viewer; // set on the viewing device
  const TestScreen({super.key, required this.ctl, this.sender, this.viewer});
  @override
  State<TestScreen> createState() => _TestScreenState();
}

class _TestScreenState extends State<TestScreen> {
  bool _running = false;
  PingReport? _ping;
  ThroughputReport? _tp;
  String? _linkError;

  bool get _isSender => widget.sender != null;

  Future<void> _runLink() async {
    setState(() {
      _running = true;
      _ping = null;
      _tp = null;
      _linkError = null;
    });
    final ctl = widget.ctl;
    try {
      final p = await ctl.pingSeries();
      if (mounted) setState(() => _ping = p);
      ThroughputReport t;
      if (_isSender) {
        t = await ctl.throughputTest(); // sender -> viewer: the video direction
      } else {
        final before = ctl.incomingTest.value;
        await ctl.askPeerToTest();
        t = await _waitIncoming(before);
      }
      if (mounted) setState(() => _tp = t);
      Diag.log('link test: rtt avg ${p.avgMs.toStringAsFixed(1)} p95 ${p.p95Ms.toStringAsFixed(1)} '
          'jitter ${p.jitterMs.toStringAsFixed(1)} loss ${p.lossPct.toStringAsFixed(1)}% '
          'throughput ${t.mbps.toStringAsFixed(1)} Mbps');
    } catch (e) {
      Diag.log('link test failed: $e');
      if (mounted) setState(() => _linkError = e.toString());
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<ThroughputReport> _waitIncoming(ThroughputReport? before) {
    final c = Completer<ThroughputReport>();
    late VoidCallback l;
    l = () {
      final v = widget.ctl.incomingTest.value;
      if (v != null && !identical(v, before) && !c.isCompleted) c.complete(v);
    };
    widget.ctl.incomingTest.addListener(l);
    return c.future.timeout(const Duration(seconds: 25)).whenComplete(() => widget.ctl.incomingTest.removeListener(l));
  }

  Future<void> _openCalibration() async {
    await Navigator.of(context).push(slideRoute(CalibrationScreen(ctl: widget.ctl)));
  }

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: tr('test_center'),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _linkCard(),
        const SizedBox(height: 14),
        _pictureCard(),
        const SizedBox(height: 14),
        _controlCard(),
      ]),
    );
  }

  // ---------------------------------------------------------------- link

  Color _c(bool good, bool ok) => good ? Palette.ok : (ok ? Palette.warn : Palette.bad);

  Widget _kv(String k, String v, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(k, style: const TextStyle(color: Palette.textDim))),
          const SizedBox(width: 8),
          Flexible(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Text(v, style: TextStyle(fontWeight: FontWeight.w700, color: color)),
            ),
          ),
        ]),
      );

  Widget _linkCard() {
    final p = _ping;
    final t = _tp;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title(Icons.network_check_rounded, tr('test_link_title')),
        const SizedBox(height: 4),
        Text(tr('test_link_sub'), style: const TextStyle(color: Palette.textDim, fontSize: 12)),
        const SizedBox(height: 12),
        PrimaryButton(label: tr('test_run'), icon: Icons.play_arrow_rounded, busy: _running, onPressed: _runLink),
        if (_linkError != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_linkError!, style: const TextStyle(color: Palette.bad, fontSize: 12)),
          ),
        if (p != null) ...[
          const SizedBox(height: 14),
          _kv('RTT min / avg / p95 / max',
              '${p.minMs.toStringAsFixed(1)} / ${p.avgMs.toStringAsFixed(1)} / ${p.p95Ms.toStringAsFixed(1)} / ${p.maxMs.toStringAsFixed(1)} ms',
              color: _c(p.p95Ms < 30, p.p95Ms < 60)),
          _kv(tr('test_jitter'), '${p.jitterMs.toStringAsFixed(1)} ms', color: _c(p.jitterMs < 8, p.jitterMs < 20)),
          _kv(tr('test_loss'), '${p.lost} / ${p.sent} (${p.lossPct.toStringAsFixed(1)}%)', color: _c(p.lost == 0, p.lossPct < 3)),
        ],
        if (t != null) ...[
          _kv(tr('test_throughput'), '${t.mbps.toStringAsFixed(1)} Mbps'),
          const SizedBox(height: 10),
          Text(tr('test_supports'), style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          for (final q in const [QualityMode.low, QualityMode.mid, QualityMode.high]) _supportRow(q, t.mbps),
        ],
      ]),
    );
  }

  Widget _supportRow(QualityMode q, double mbps) {
    final prof = qualityProfiles[q]!;
    final s = supportFor(mbps, prof.kbps);
    final (icon, color, text) = switch (s) {
      Support.ok => (Icons.check_circle_rounded, Palette.ok, tr('sup_ok')),
      Support.marginal => (Icons.error_rounded, Palette.warn, tr('sup_marginal')),
      Support.no => (Icons.cancel_rounded, Palette.bad, tr('sup_no')),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text('${tr(switch (q) { QualityMode.low => 'q_low', QualityMode.mid => 'q_mid', _ => 'q_high' })}'
              '  ·  ${prof.maxSide}px ${prof.fps}fps ${(prof.kbps / 1000).toStringAsFixed(prof.kbps % 1000 == 0 ? 0 : 1)} Mbps'),
        ),
        Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w700)),
      ]),
    );
  }

  Widget _title(IconData icon, String text) => Row(children: [
        Icon(icon, color: Palette.accent),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
      ]);

  // ---------------------------------------------------------------- picture

  Widget _pictureCard() {
    final sender = widget.sender;
    final viewer = widget.viewer;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title(Icons.high_quality_rounded, tr('test_picture_title')),
        const SizedBox(height: 10),
        if (sender != null)
          ValueListenableBuilder<SenderSnapshot?>(
            valueListenable: sender.stats,
            builder: (_, s, __) {
              final aspect = aspectErrorPercent(sender.screenW, sender.screenH, sender.encW, sender.encH);
              return Column(children: [
                if (s == null) Text(tr('test_no_stream'), style: const TextStyle(color: Palette.textDim)),
                if (s != null) ...[
                  _kv(tr('test_fps_sent'), s.fps.toStringAsFixed(0)),
                  _kv(tr('test_kbps'), s.kbps.toStringAsFixed(0)),
                  _kv(tr('test_dropped'), '${s.dropped}', color: _c(s.dropped == 0, s.dropped < 30)),
                  _kv(tr('test_flush'), '${s.flushMs.toStringAsFixed(1)} ms', color: _c(s.flushMs < 15, s.flushMs < 40)),
                ],
                if (sender.encW > 0) ...[
                  _kv(tr('test_screen'), '${sender.screenW}×${sender.screenH}'),
                  _kv(tr('test_encoded'), '${sender.encW}×${sender.encH}'),
                  _kv(tr('test_aspect'), '${aspect.toStringAsFixed(2)}%', color: _c(aspect < 0.5, aspect < 1.5)),
                ],
                const SizedBox(height: 12),
                PrimaryButton(label: tr('test_pattern'), icon: Icons.grid_on_rounded, outlined: true, onPressed: _openCalibration),
              ]);
            },
          )
        else if (viewer != null)
          ValueListenableBuilder<StreamSnapshot?>(
            valueListenable: viewer.stats,
            builder: (_, s, __) {
              final sz = viewer.size.value;
              final rtt = widget.ctl.rtt.value;
              return Column(children: [
                _kv(tr('test_transport'), widget.ctl.udp.value ? 'UDP' : 'TCP'),
                if (s == null) Text(tr('test_no_stream'), style: const TextStyle(color: Palette.textDim)),
                if (s != null) ...[
                  _kv(tr('test_fps_recv'), s.fps.toStringAsFixed(0), color: _c(s.fps >= 24, s.fps >= 15)),
                  _kv(tr('test_kbps'), s.kbps.toStringAsFixed(0)),
                  _kv(tr('test_keys'), '${s.keyFrames}'),
                  _kv(tr('test_rejected'), '${s.rejected}', color: _c(s.rejected == 0, s.rejected < 20)),
                  _kv(tr('test_discarded'), '${s.discarded}', color: _c(s.discarded == 0, s.discarded < 20)),
                  _kv(tr('test_feed'), '${s.feedMs.toStringAsFixed(1)} ms'),
                  if (rtt != null)
                    _kv(tr('test_est_latency'), '≈ ${(rtt.inMicroseconds / 2000 + s.feedMs).toStringAsFixed(0)} ms'),
                ],
                if (sz != null) _kv(tr('test_encoded'), '${sz.$1}×${sz.$2}'),
              ]);
            },
          ),
        const SizedBox(height: 10),
        Text(tr('test_latency_hint'), style: const TextStyle(color: Palette.textDim, fontSize: 12)),
      ]),
    );
  }

  // ---------------------------------------------------------------- control

  Widget _controlCard() {
    final ctl = widget.ctl;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title(Icons.touch_app_rounded, tr('test_control_title')),
        const SizedBox(height: 6),
        Text(_isSender ? tr('test_control_sender') : tr('test_control_viewer'),
            style: const TextStyle(color: Palette.textDim, fontSize: 12)),
        if (_isSender) ...[
          const SizedBox(height: 12),
          PrimaryButton(label: tr('test_control_start'), icon: Icons.ads_click_rounded, onPressed: _openCalibration),
        ],
        const SizedBox(height: 12),
        ValueListenableBuilder<String?>(
          valueListenable: ctl.calReport,
          builder: (_, raw, __) {
            if (raw == null && !_isSender) return Text(tr('test_control_none'), style: const TextStyle(color: Palette.textDim));
            if (raw == null) return const SizedBox.shrink();
            CalReport? r;
            try {
              r = CalReport.fromJson(jsonDecode(raw) as Map<String, dynamic>);
            } catch (_) {
              r = null;
            }
            if (r == null) return const SizedBox.shrink();
            final v = verdictFor(r);
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              StatusPill(text: v.text, color: v.color),
              const SizedBox(height: 10),
              ControlReportView(report: r),
            ]);
          },
        ),
      ]),
    );
  }
}
