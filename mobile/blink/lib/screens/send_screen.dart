import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../blp/controller.dart';
import '../blp/discovery.dart';
import '../blp/quality.dart';
import '../blp/session.dart';
import '../connection_info.dart';
import '../diag.dart';
import '../native/bridge.dart';
import '../native/sender_pipeline.dart';
import '../settings.dart';
import '../strings.dart';
import '../theme.dart';
import 'file_panel.dart';
import 'mode_select.dart';
import 'test_screen.dart';
import 'verify_card.dart';
import 'widgets.dart';

class SendScreen extends StatefulWidget {
  final PairKind kind;
  const SendScreen({super.key, required this.kind});
  @override
  State<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends State<SendScreen> {
  final DiscoveryScanner _scanner = DiscoveryScanner();

  @override
  void initState() {
    super.initState();
    _scanner.start();
  }

  @override
  void dispose() {
    _scanner.stop();
    super.dispose();
  }

  Future<void> _scan(BuildContext context) async {
    final info = await Navigator.of(context).push<ConnectionInfo>(slideRoute(const QrScanScreen()));
    if (info != null && context.mounted) _gotInfo(context, info);
  }

  Future<void> _manual(BuildContext context) async {
    final info = await Navigator.of(context).push<ConnectionInfo>(slideRoute(const ManualEntryScreen()));
    if (info != null && context.mounted) _gotInfo(context, info);
  }

  void _gotInfo(BuildContext context, ConnectionInfo info) {
    Diag.log('sender: target ${info.host}:${info.port} pinnedKey=${info.pk != null}');
    Navigator.of(context).push(slideRoute(ConnectScreen(info: info)));
  }

  Future<String?> _askCode(FoundDevice d) {
    final c = TextEditingController();
    String? err;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: Palette.bg1,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          icon: const IconBadge(Icons.password_rounded),
          title: Text(d.name, textAlign: TextAlign.center),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(tr('nearby_enter_code'), textAlign: TextAlign.center, style: const TextStyle(color: Palette.textDim)),
            const SizedBox(height: 14),
            TextField(
              controller: c,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [AsciiDigitsFormatter(), FilteringTextInputFormatter.digitsOnly],
              maxLength: 6,
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 26, letterSpacing: 6, fontWeight: FontWeight.w700),
              decoration: InputDecoration(counterText: '', errorText: err),
              onSubmitted: (_) {
                if (ConnectionInfo.validCode(c.text)) Navigator.pop(ctx, c.text.trim());
              },
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('deny'))),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(120, 44)),
              onPressed: () {
                if (ConnectionInfo.validCode(c.text)) {
                  Navigator.pop(ctx, c.text.trim());
                } else {
                  setD(() => err = tr('err_code'));
                }
              },
              child: Text(tr('continue')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pick(FoundDevice d) async {
    final code = await _askCode(d);
    if (code == null || !mounted) return;
    final info = ConnectionInfo.fromParts(d.host, '${d.port}', code);
    if (info != null) _gotInfo(context, info);
  }

  Widget _nearby() => ValueListenableBuilder<List<FoundDevice>>(
        valueListenable: _scanner.devices,
        builder: (_, list, __) => GlassCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Pulse(child: const Icon(Icons.radar_rounded, color: Palette.accent)),
              const SizedBox(width: 10),
              Expanded(child: Text(tr('nearby_title'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
            ]),
            const SizedBox(height: 8),
            if (list.isEmpty)
              Text(tr('nearby_searching'), style: const TextStyle(color: Palette.textDim, fontSize: 13))
            else
              for (final d in list)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Material(
                    color: Palette.surface,
                    borderRadius: BorderRadius.circular(16),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => _pick(d),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Row(children: [
                          const IconBadge(Icons.devices_rounded, size: 40),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(d.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                              Directionality(
                                textDirection: TextDirection.ltr,
                                child: Text('${d.host}:${d.port}', style: const TextStyle(color: Palette.textDim, fontSize: 12)),
                              ),
                            ]),
                          ),
                          const Icon(Icons.chevron_right_rounded, color: Palette.textDim),
                        ]),
                      ),
                    ),
                  ),
                ),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: tr('send_screen'),
      help: true,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _nearby(),
        const SizedBox(height: 16),
        // Camera scanning only on phones; a PC sender uses nearby list / manual entry.
        if (!isDesktop) ...[
          PressCard(
            leading: const IconBadge(Icons.qr_code_scanner_rounded),
            title: tr('scan_qr'),
            subtitle: tr('qr_sub'),
            delayMs: 60,
            onTap: () => _scan(context),
          ),
          const SizedBox(height: 16),
        ],
        PressCard(
          leading: const IconBadge(Icons.keyboard_rounded),
          title: tr('manual'),
          subtitle: tr('manual_sub'),
          delayMs: 160,
          onTap: () => _manual(context),
        ),
      ]),
    );
  }
}

// ------------------------------------------------------------------ QR scan

class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});
  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> with SingleTickerProviderStateMixin {
  @override
  void initState() {
    super.initState();
    Diag.log('qr: scanner opened');
  }

  final MobileScannerController _mc = MobileScannerController();
  late final AnimationController _line =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2200))..repeat(reverse: true);
  bool _done = false;
  bool _torch = false;
  String? _error;

  @override
  void dispose() {
    _line.dispose();
    _mc.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture cap) {
    if (_done) return;
    for (final b in cap.barcodes) {
      final raw = b.rawValue;
      if (raw == null) continue;
      final info = ConnectionInfo.parse(raw);
      if (info != null) {
        _done = true;
        HapticFeedback.mediumImpact();
        Navigator.of(context).pop(info);
        return;
      }
      if (_error == null) {
        Diag.log('qr: read but rejected, starts with "${raw.substring(0, raw.length < 12 ? raw.length : 12)}"');
        setState(() => _error = tr('bad_qr'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Text(tr('scan_qr')),
        actions: [
          IconButton(
            tooltip: tr('torch'),
            icon: Icon(_torch ? Icons.flash_on_rounded : Icons.flash_off_rounded),
            onPressed: () async {
              try {
                await _mc.toggleTorch();
                if (mounted) setState(() => _torch = !_torch);
              } catch (e) {
                Diag.log('torch: $e');
              }
            },
          ),
        ],
      ),
      body: Stack(fit: StackFit.expand, children: [
        MobileScanner(
          controller: _mc,
          onDetect: _onDetect,
          errorBuilder: (c, e, w) {
            Diag.log('scanner error: $e');
            return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(tr('cam_denied'), textAlign: TextAlign.center)));
          },
        ),
        IgnorePointer(child: CustomPaint(painter: _FramePainter(_line))),
        Positioned(
          left: 24,
          right: 24,
          bottom: 48,
          child: SafeArea(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: _error == null
                  ? Text(tr('scan_hint'), key: const ValueKey('hint'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 16))
                  : StatusPill(key: const ValueKey('err'), text: _error!, color: Palette.bad),
            ),
          ),
        ),
      ]),
    );
  }
}

class _FramePainter extends CustomPainter {
  _FramePainter(this.line) : super(repaint: line);
  final Animation<double> line;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide * 0.68;
    final rect = Rect.fromCenter(center: size.center(Offset.zero), width: side, height: side);
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(24));
    final scrim = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()..addRRect(rr),
    );
    canvas.drawPath(scrim, Paint()..color = const Color(0xAA000000));

    final p = Paint()
      ..color = Palette.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    const c = 36.0;
    const r = 24.0;
    final l = rect.left, t = rect.top, rg = rect.right, b = rect.bottom;
    canvas.drawPath(
        Path()
          ..moveTo(l, t + c)
          ..lineTo(l, t + r)
          ..arcTo(Rect.fromLTWH(l, t, 2 * r, 2 * r), math.pi, math.pi / 2, false)
          ..lineTo(l + c, t),
        p);
    canvas.drawPath(
        Path()
          ..moveTo(rg - c, t)
          ..lineTo(rg - r, t)
          ..arcTo(Rect.fromLTWH(rg - 2 * r, t, 2 * r, 2 * r), -math.pi / 2, math.pi / 2, false)
          ..lineTo(rg, t + c),
        p);
    canvas.drawPath(
        Path()
          ..moveTo(rg, b - c)
          ..lineTo(rg, b - r)
          ..arcTo(Rect.fromLTWH(rg - 2 * r, b - 2 * r, 2 * r, 2 * r), 0, math.pi / 2, false)
          ..lineTo(rg - c, b),
        p);
    canvas.drawPath(
        Path()
          ..moveTo(l + c, b)
          ..lineTo(l + r, b)
          ..arcTo(Rect.fromLTWH(l, b - 2 * r, 2 * r, 2 * r), math.pi / 2, math.pi / 2, false)
          ..lineTo(l, b - c),
        p);

    final y = rect.top + 14 + (side - 28) * line.value;
    final sweep = Paint()
      ..strokeWidth = 2.5
      ..shader = const LinearGradient(colors: [Color(0x004C8DFF), Palette.accent, Color(0x004C8DFF)])
          .createShader(Rect.fromLTWH(rect.left, y - 1, side, 2));
    canvas.drawLine(Offset(rect.left + 14, y), Offset(rect.right - 14, y), sweep);
  }

  @override
  bool shouldRepaint(_FramePainter old) => false;
}

// ------------------------------------------------------------------ manual entry

class ManualEntryScreen extends StatefulWidget {
  const ManualEntryScreen({super.key});
  @override
  State<ManualEntryScreen> createState() => _ManualEntryScreenState();
}

class _ManualEntryScreenState extends State<ManualEntryScreen> {
  final _host = TextEditingController();
  final _port = TextEditingController(text: '${ConnectionInfo.defaultPort}');
  final _code = TextEditingController();
  String? _eHost;
  String? _ePort;
  String? _eCode;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final r = ConnectionInfo.parseLoose(data?.text ?? '');
    if (!mounted) return;
    if (r == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('paste_empty'))));
      return;
    }
    setState(() {
      if (r.host != null) _host.text = r.host!;
      if (r.port != null) _port.text = r.port!;
      if (r.code != null) _code.text = r.code!;
      _eHost = _ePort = _eCode = null;
    });
  }

  void _submit() {
    final eh = ConnectionInfo.validHost(_host.text) ? null : tr('err_host');
    final ep = ConnectionInfo.validPort(_port.text) ? null : tr('err_port');
    final ec = ConnectionInfo.validCode(_code.text) ? null : tr('err_code');
    setState(() {
      _eHost = eh;
      _ePort = ep;
      _eCode = ec;
    });
    if (eh != null || ep != null || ec != null) {
      HapticFeedback.heavyImpact();
      return;
    }
    final info = ConnectionInfo.fromParts(_host.text, _port.text, _code.text);
    if (info != null) Navigator.of(context).pop(info);
  }

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: tr('manual'),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        PrimaryButton(label: tr('paste'), icon: Icons.content_paste_rounded, outlined: true, onPressed: _paste),
        const SizedBox(height: 18),
        TextField(
          controller: _host,
          inputFormatters: [AsciiDigitsFormatter()],
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textDirection: TextDirection.ltr,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(labelText: tr('host'), errorText: _eHost, prefixIcon: const Icon(Icons.lan_rounded)),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _port,
          keyboardType: TextInputType.number,
          inputFormatters: [AsciiDigitsFormatter(), FilteringTextInputFormatter.digitsOnly],
          textDirection: TextDirection.ltr,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(labelText: tr('port'), errorText: _ePort, prefixIcon: const Icon(Icons.numbers_rounded)),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _code,
          keyboardType: TextInputType.number,
          inputFormatters: [AsciiDigitsFormatter(), FilteringTextInputFormatter.digitsOnly],
          maxLength: 6,
          textDirection: TextDirection.ltr,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            labelText: tr('code'),
            errorText: _eCode,
            counterText: '',
            prefixIcon: const Icon(Icons.password_rounded),
          ),
        ),
        const SizedBox(height: 22),
        PrimaryButton(label: tr('continue'), icon: Icons.link_rounded, onPressed: _submit),
      ]),
    );
  }
}

// ------------------------------------------------------------------ live session (sender)

/// Connects, runs the encrypted handshake, then shows live link state, the
/// share button and what the viewer is allowed to do.
class ConnectScreen extends StatefulWidget {
  final ConnectionInfo info;
  const ConnectScreen({super.key, required this.info});
  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  SessionController? _ctl;
  String? _error;
  bool _sharing = false;
  bool _starting = false;
  bool _batteryRestricted = false;
  final SenderPipeline? _pipe = NativeBridge.available ? SenderPipeline(NativeBridge.instance) : null;
  bool _disposed = false;
  bool _reconnecting = false;
  bool _everUp = false;
  Set<PermKind> _remembered = {};
  DateTime? _lostAt;

  @override
  void initState() {
    super.initState();
    _pipe?.onStopped = () {
      Diag.log('capture stopped by system/user');
      if (mounted) setState(() => _sharing = false);
    };
    _pipe?.onError = (m) {
      Diag.log('native: $m');
      if (mounted && !m.startsWith('encoder')) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${tr('native_error')}: $m')));
      }
    };
    _run();
  }

  Future<void> _run() async {
    if (mounted) {
      setState(() {
        _error = null;
        _ctl = null;
      });
    }
    try {
      Diag.log('sender: connecting ${widget.info.host}:${widget.info.port}');
      final s = await BlpSession.connect(widget.info);
      final ctl = SessionController(s, onRequest: _ask, trust: AppSettings.instance);
      _attach(ctl);
      unawaited(ctl.run());
      if (mounted) {
        setState(() => _ctl = ctl);
      } else {
        unawaited(ctl.close());
      }
    } catch (e) {
      Diag.log('sender: connect failed: $e');
      if (mounted) setState(() => _error = e.toString());
    }
  }

  void _attach(SessionController ctl) {
    ctl.rtt.addListener(() => _everUp = true);
    // Resume the same capture on a new link, but only once it is verified again
    // (automatic with the session token kept in memory).
    ctl.verified.addListener(() {
      if (ctl.verified.value && _sharing) _pipe?.bind(ctl);
    });
    // Remember what the user approved, so a reconnect does not re-ask.
    ctl.allowed.addListener(() {
      if (ctl.link.value == LinkState.up) _remembered = {...ctl.allowed.value};
    });
    ctl.link.addListener(() {
      if (ctl.link.value == LinkState.down) {
        Diag.log('sender: link down');
        _pipe?.unbind();
        _lostAt = DateTime.now();
        if (ctl.peerLeft || ctl.rejected) {
          _stopSharing();
        } else if (_everUp && !_disposed) {
          _autoReconnect();
        }
      }
    });
  }

  Future<void> _autoReconnect() async {
    if (_reconnecting) return;
    _reconnecting = true;
    if (mounted) setState(() {});
    const delaysMs = [500, 1000, 2000, 4000, 4000, 4000, 4000, 4000, 4000, 4000];
    var n = 0;
    for (final ms in delaysMs) {
      await Future<void>.delayed(Duration(milliseconds: ms));
      if (_disposed) break;
      n++;
      try {
        final s = await BlpSession.connect(widget.info);
        if (_disposed) {
          await s.close();
          break;
        }
        final ctl = SessionController(s, onRequest: _ask, trust: AppSettings.instance);
        _attach(ctl);
        unawaited(ctl.run());
        _reconnecting = false;
        Diag.log('sender: reconnected after $n attempt(s)');
        if (mounted) setState(() => _ctl = ctl);
        return;
      } catch (_) {}
    }
    Diag.log('sender: reconnect gave up');
    _reconnecting = false;
    await _stopSharing();
    if (mounted) setState(() {});
  }

  Future<void> _stopSharing() async {
    if (!_sharing) return;
    _sharing = false;
    try {
      await _pipe?.stopCapture();
    } catch (e) {
      Diag.log('stop capture: $e');
    }
    if (mounted) setState(() {});
  }

  Future<bool> _ask(PermKind k) async {
    final lost = _lostAt;
    if (lost != null &&
        _remembered.contains(k) &&
        DateTime.now().difference(lost) < const Duration(seconds: 60)) {
      return true; // same user approved this moments ago, before the drop
    }
    if (!mounted) return false;
    HapticFeedback.mediumImpact();
    final r = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Palette.bg1,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        icon: IconBadge(k == PermKind.control ? Icons.mouse_rounded : Icons.volume_up_rounded),
        content: Text(tr(k == PermKind.control ? 'req_control' : 'req_audio'), textAlign: TextAlign.center),
        actionsAlignment: MainAxisAlignment.spaceEvenly,
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('deny'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(minimumSize: const Size(120, 44)),
            child: Text(tr('allow')),
          ),
        ],
      ),
    );
    return r ?? false;
  }

  Future<void> _toggleShare(SessionController ctl) async {
    final pipe = _pipe;
    if (pipe == null || (!_sharing && !ctl.verified.value)) return; // stopping is always allowed
    if (_sharing) {
      await pipe.stopCapture();
      if (mounted) setState(() => _sharing = false);
      return;
    }
    // Accessibility is mandatory: remote control cannot work without it.
    if (!await NativeBridge.instance.isAccessibilityEnabled()) {
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: Palette.bg1,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          icon: const IconBadge(Icons.accessibility_new_rounded),
          content: Text(tr('a11y_needed'), textAlign: TextAlign.center),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('deny'))),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(minimumSize: const Size(140, 44)),
              child: Text(tr('a11y_open')),
            ),
          ],
        ),
      );
      if (go == true) await NativeBridge.instance.openAccessibilitySettings();
      return;
    }
    setState(() => _starting = true);
    try {
      _batteryRestricted = !await NativeBridge.instance.isBatteryUnrestricted();
      final ok = await pipe.startCapture(ctl.effective.value);
      Diag.log('capture start requested: $ok');
      if (ok) {
        pipe.bind(ctl);
        if (mounted) setState(() => _sharing = true);
      }
    } catch (e) {
      Diag.log('capture start failed: $e');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pipe?.stopCapture();
    _ctl?.close();
    super.dispose();
  }

  String _qName(QualityMode m) => tr(switch (m) {
        QualityMode.auto => 'q_auto',
        QualityMode.low => 'q_low',
        QualityMode.mid => 'q_mid',
        QualityMode.high => 'q_high',
      });

  Widget _retryCard(String title, String? detail) => GlassCard(
        borderColor: Palette.bad.withAlpha(140),
        child: Column(children: [
          const Icon(Icons.error_outline_rounded, color: Palette.bad, size: 40),
          const SizedBox(height: 8),
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          if (detail != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SelectableText(detail, textAlign: TextAlign.center, style: const TextStyle(color: Palette.textDim, fontSize: 12)),
              ),
            ),
          const SizedBox(height: 16),
          PrimaryButton(label: tr('retry'), icon: Icons.refresh_rounded, onPressed: _run),
        ]),
      );

  Widget _shareCard(SessionController ctl) => GlassCard(
        borderColor: _sharing ? Palette.bad.withAlpha(150) : null,
        child: Column(children: [
          Row(children: [
            if (_sharing)
              StatusPill(text: tr('live'), color: Palette.bad, pulsing: true)
            else
              const Icon(Icons.screen_share_outlined, color: Palette.textDim),
            const SizedBox(width: 12),
            Expanded(child: Text(_sharing ? tr('sharing') : tr('share_idle'), style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: 14),
          if (_pipe == null)
            Text(tr('no_native'), style: const TextStyle(color: Palette.textDim))
          else
            PrimaryButton(
              label: _sharing ? tr('share_stop') : tr('share_start'),
              icon: _sharing ? Icons.stop_circle_outlined : Icons.play_circle_outline_rounded,
              danger: _sharing,
              busy: _starting,
              onPressed: _sharing || ctl.verified.value ? () => _toggleShare(ctl) : null,
            ),
          if (_pipe != null && !ctl.verified.value)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(tr('verify_first'), style: const TextStyle(color: Palette.textDim, fontSize: 12))),
          if (_batteryRestricted)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(children: [
                Text(tr('battery_warn'), textAlign: TextAlign.center, style: const TextStyle(color: Palette.warn, fontSize: 12)),
                const SizedBox(height: 8),
                PrimaryButton(
                  label: tr('battery_fix'),
                  icon: Icons.battery_saver_rounded,
                  outlined: true,
                  onPressed: () async {
                    await NativeBridge.instance.openBatterySettings();
                  },
                ),
              ]),
            ),
        ]),
      );

  Widget _permCard(SessionController ctl) => GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('allowed_list'), style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          if (ctl.allowed.value.isEmpty)
            Text(tr('perm_none'), style: const TextStyle(color: Palette.textDim))
          else
            for (final k in ctl.allowed.value)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  IconBadge(k == PermKind.control ? Icons.mouse_rounded : Icons.volume_up_rounded, size: 40),
                  const SizedBox(width: 12),
                  Expanded(child: Text(tr(k == PermKind.control ? 'remote' : 'audio'), style: const TextStyle(fontWeight: FontWeight.w600))),
                  TextButton(onPressed: () => ctl.end(k), child: Text(tr('revoke'), style: const TextStyle(color: Palette.bad))),
                ]),
              ),
        ]),
      );

  Widget _liveView(SessionController ctl) => AnimatedBuilder(
        animation: Listenable.merge([ctl.link, ctl.rtt, ctl.allowed, ctl.effective, ctl.quality, ctl.verified]),
        builder: (_, __) {
          if (ctl.link.value == LinkState.down) {
            if (_reconnecting) {
              return GlassCard(
                child: Row(children: [
                  const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.5)),
                  const SizedBox(width: 16),
                  Expanded(child: Text(tr('reconnecting'))),
                ]),
              );
            }
            if (ctl.rejected) {
              return GlassCard(child: Text(tr('rejected_msg'), textAlign: TextAlign.center));
            }
            final title = ctl.peerLeft ? tr('peer_left') : (ctl.rtt.value == null ? tr('failed') : tr('link_lost'));
            return _retryCard(title, null);
          }
          final rtt = ctl.rtt.value;
          if (rtt == null) return const ConnectSteps(stage: 1);
          return Column(mainAxisSize: MainAxisSize.min, children: [
            const SecureBadge(),
            const SizedBox(height: 12),
            StatusPill(text: tr('connected_enc'), color: Palette.ok),
            const SizedBox(height: 16),
            GlassCard(
              child: Row(children: [
                SignalBars(rtt: rtt),
                const SizedBox(width: 12),
                Expanded(child: Text(tr('rtt_live'))),
                Directionality(textDirection: TextDirection.ltr, child: Text(rttText(rtt), style: const TextStyle(fontWeight: FontWeight.w700))),
              ]),
            ),
            const SizedBox(height: 12),
            VerifyCard(key: ObjectKey(ctl), ctl: ctl),
            const SizedBox(height: 12),
            _shareCard(ctl),
            const SizedBox(height: 12),
            _permCard(ctl),
            const SizedBox(height: 12),
            GlassCard(child: FilePanel(filesFor(context, ctl))),
            const SizedBox(height: 12),
            PrimaryButton(
              label: tr('test_center'),
              icon: Icons.fact_check_rounded,
              outlined: true,
              onPressed: () => Navigator.of(context).push(slideRoute(TestScreen(ctl: ctl, sender: _pipe))),
            ),
            const SizedBox(height: 12),
            StatusPill(text: '${tr('eff_quality')}: ${_qName(ctl.effective.value)}', color: Palette.accent),
          ]);
        },
      );

  @override
  Widget build(BuildContext context) {
    final ctl = _ctl;
    final Widget body;
    if (_error != null) {
      body = _retryCard(tr('failed'), _error);
    } else if (ctl == null) {
      body = const ConnectSteps(stage: 0);
    } else {
      body = _liveView(ctl);
    }
    return PopScope(
      canPop: !_sharing,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(tr('leave_sharing'), textAlign: TextAlign.center),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('stay'))),
              TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('share_stop'))),
            ],
          ),
        );
        if (leave != true || !mounted) return;
        await _stopSharing();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.of(context).pop();
        });
      },
      child: AppPage(title: tr('send_screen'), child: body),
    );
  }
}
