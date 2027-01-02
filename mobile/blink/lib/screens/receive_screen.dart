import 'dart:async';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../blp/control_test.dart';
import '../blp/controller.dart';
import '../blp/crypto.dart';
import '../blp/discovery.dart';
import '../blp/input.dart';
import '../blp/listener.dart';
import '../blp/net.dart';
import '../blp/quality.dart';
import '../connection_info.dart';
import '../diag.dart';
import '../native/bridge.dart';
import '../native/viewer_pipeline.dart';
import '../settings.dart';
import '../strings.dart';
import '../theme.dart';
import '../video_color.dart';
import 'file_panel.dart';
import 'game_overlay.dart';
import 'mode_select.dart';
import 'test_screen.dart';
import 'verify_card.dart';
import 'widgets.dart';

class ReceiveScreen extends StatefulWidget {
  final PairKind kind;
  const ReceiveScreen({super.key, required this.kind});
  @override
  State<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends State<ReceiveScreen> {
  String _code = ConnectionInfo.randomCode();
  BlpListener? _listener;
  ConnectionInfo? _info;
  bool _noNetwork = false;
  String? _startError;
  final ValueNotifier<Set<PermKind>> _pending = ValueNotifier({});
  // What the user asked for; restored automatically after a reconnect.
  final Set<PermKind> _wanted = {};
  QualityMode _pref = QualityMode.auto;

  int? _textureId;
  ViewerPipeline? _viewer;
  bool _game = false;
  int? _finger; // the one pointer that drives the remote screen
  final DiscoveryAdvertiser _advert = DiscoveryAdvertiser();
  List<({String name, String ip})> _ips = const [];
  Uint8List? _pk;
  bool _barOpen = true;
  Timer? _barTimer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final ips = await localIpv4All();
      final ip = ips.isEmpty ? null : ips.first.ip;
      if (ip == null) {
        Diag.log('receiver: no network address');
        if (mounted) setState(() => _noNetwork = true);
        return;
      }
      if (NativeBridge.available) {
        try {
          _textureId = await NativeBridge.instance.createDecoder();
        } catch (e) {
          Diag.log('createDecoder failed: $e');
          _textureId = null;
        }
      }
      final SimpleKeyPair kp = await newKeyPair();
      final pk = await publicBytes(kp);
      final l = BlpListener(keyPair: kp, code: _code, trust: AppSettings.instance);
      await l.start();
      _pk = pk;
      _ips = ips;
      if (l.state.value == ListenerState.listening) {
        _advert.start(AppSettings.instance.deviceName, ConnectionInfo.defaultPort);
      }
      l.state.addListener(() {
        if (!mounted) return;
        // Advertise only while waiting for a sender.
        if (l.state.value == ListenerState.listening) {
          _advert.start(AppSettings.instance.deviceName, ConnectionInfo.defaultPort);
        } else {
          _advert.stop();
        }
      });
      Diag.log('receiver: listening on $ip:${ConnectionInfo.defaultPort} state=${l.state.value.name}');
      l.state.addListener(() => Diag.log('receiver state: ${l.state.value.name}'));
      l.controller.addListener(() => _onController(l.controller.value));
      if (!mounted) {
        await l.stop();
        return;
      }
      setState(() {
        _listener = l;
        _info = ConnectionInfo(ip, ConnectionInfo.defaultPort, _code, pk);
      });
    } catch (e) {
      Diag.log('receiver start failed: $e');
      if (mounted) setState(() => _startError = e.toString());
    }
  }

  /// Fresh listener and a fresh pairing code.
  Future<void> _restart() async {
    final old = _listener;
    _advert.stop();
    _viewer?.detach();
    setState(() {
      _listener = null;
      _info = null;
      _viewer = null;
      _noNetwork = false;
      _startError = null;
      _code = ConnectionInfo.randomCode();
    });
    await old?.stop();
    if (mounted) await _start();
  }

  @override
  void dispose() {
    _restoreSystemUi();
    _barTimer?.cancel();
    _advert.stop();
    _viewer?.detach();
    _listener?.stop();
    if (NativeBridge.available && _textureId != null) NativeBridge.instance.releaseDecoder();
    super.dispose();
  }

  bool _isImmersive = false;

  /// Full screen for the shared picture; landscape when the source is wide (a PC).
  void _immersive(bool wide) {
    _isImmersive = true;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations(wide
        ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
        : [DeviceOrientation.portraitUp]);
  }

  void _restoreSystemUi() {
    if (!_isImmersive) return;
    _isImmersive = false;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }

  void _showBar() {
    _barTimer?.cancel();
    if (mounted) setState(() => _barOpen = true);
    _barTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _barOpen = false);
    });
  }

  void _onController(SessionController? ctl) {
    _viewer?.detach();
    if (ctl == null) {
      _restoreSystemUi();
      if (mounted) setState(() => _viewer = null);
      return;
    }
    Diag.log('receiver: sender authenticated');
    ctl.onCalReady = () => _onCalReady(ctl);
    if (NativeBridge.available && _textureId != null) {
      final v = ViewerPipeline(NativeBridge.instance, ctl)..attach();
      v.size.addListener(() {
        final s = v.size.value;
        if (s != null) {
          _immersive(s.$1 > s.$2);
          _showBar();
        }
      });
      if (mounted) setState(() => _viewer = v);
    }
    // Restore what the user had before a drop, once the new link is verified.
    var restored = false;
    ctl.verified.addListener(() {
      if (!ctl.verified.value || restored) return;
      restored = true;
      if (AppSettings.instance.useUdp) ctl.enableUdp();
      if (_pref != QualityMode.auto) ctl.setQuality(_pref);
      for (final k in {..._wanted}) {
        ctl.request(k).then((ok) {
          if (!ok) _wanted.remove(k);
        }, onError: (_) {});
      }
    });
  }

  /// The shared phone opened its calibration screen: offer to run the scripted taps.
  Future<void> _onCalReady(SessionController ctl) async {
    if (!mounted) return;
    if (!ctl.granted.value.contains(PermKind.control)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('cal_need_control_viewer'))));
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Palette.bg1,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        icon: const IconBadge(Icons.ads_click_rounded),
        content: Text(tr('cal_viewer_prompt'), textAlign: TextAlign.center),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('deny'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(minimumSize: const Size(120, 44)),
            child: Text(tr('cal_start')),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    Diag.log('control test: running');
    try {
      await runControlTest(ctl);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('cal_done'))));
      }
    } catch (e) {
      Diag.log('control test failed: $e');
    }
  }

  Future<void> _toggle(SessionController ctl, PermKind k) async {
    if (!ctl.verified.value) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('verify_first'))));
      return;
    }
    if (ctl.granted.value.contains(k)) {
      _wanted.remove(k);
      await ctl.end(k);
      return;
    }
    HapticFeedback.selectionClick();
    _pending.value = {..._pending.value, k};
    final ok = await ctl.request(k);
    if (ok) _wanted.add(k);
    _pending.value = {..._pending.value}..remove(k);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(ok ? tr('granted_msg') : tr('denied_msg'))));
  }

  String _qName(QualityMode q) => tr(switch (q) {
        QualityMode.auto => 'q_auto',
        QualityMode.low => 'q_low',
        QualityMode.mid => 'q_mid',
        QualityMode.high => 'q_high',
      });

  String _qSub(QualityMode q) {
    if (q == QualityMode.auto) return tr('q_auto_sub');
    final p = qualityProfiles[q]!;
    return '${p.maxSide}px · ${p.fps}fps · ${(p.kbps / 1000).toStringAsFixed(p.kbps % 1000 == 0 ? 0 : 1)} Mbps';
  }

  void _openQuality(SessionController ctl) {
    String? result;
    Duration? resultRtt;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: AnimatedBuilder(
              animation: ctl.quality,
              builder: (_, __) => Column(mainAxisSize: MainAxisSize.min, children: [
                Text(tr('quality'), style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                for (final q in QualityMode.values)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _QualityOption(
                      title: _qName(q),
                      subtitle: _qSub(q),
                      selected: ctl.quality.value == q,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        _pref = q;
                        ctl.setQuality(q);
                      },
                    ),
                  ),
                const SizedBox(height: 4),
                PrimaryButton(
                  label: tr('test_link'),
                  icon: Icons.speed_rounded,
                  outlined: true,
                  onPressed: () async {
                    var total = Duration.zero;
                    try {
                      for (var i = 0; i < 5; i++) {
                        total += await ctl.pingOnce();
                      }
                      resultRtt = total ~/ 5;
                      result = '${tr('test_avg')}: ${rttText(resultRtt)}';
                    } catch (e) {
                      Diag.log('link test failed: $e');
                      result = tr('failed');
                      resultRtt = null;
                    }
                    setSheet(() {});
                  },
                ),
                if (result != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      if (resultRtt != null) ...[SignalBars(rtt: resultRtt), const SizedBox(width: 10)],
                      Directionality(textDirection: TextDirection.ltr, child: Text(result!)),
                    ]),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ lobby (before streaming)

  Widget _statePill(ListenerState st) {
    switch (st) {
      case ListenerState.idle:
      case ListenerState.listening:
        return StatusPill(text: tr('listening'), color: Palette.accent, pulsing: true);
      case ListenerState.handshaking:
        return StatusPill(text: tr('handshaking'), color: Palette.warn, pulsing: true);
      case ListenerState.connected:
        return StatusPill(text: tr('connected_enc'), color: Palette.ok);
      case ListenerState.locked:
        return StatusPill(text: tr('locked'), color: Palette.bad);
      case ListenerState.error:
        return StatusPill(text: tr('listen_err'), color: Palette.bad);
    }
  }

  Widget _qrCard(ConnectionInfo info) => Column(children: [
        Entrance(
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(28),
              boxShadow: [BoxShadow(color: Palette.accent.withAlpha(90), blurRadius: 40, spreadRadius: 2)],
            ),
            child: QrImageView(data: info.encode(), size: 220, backgroundColor: Colors.white),
          ),
        ),
        const SizedBox(height: 14),
        Text(tr('show_qr_hint'), textAlign: TextAlign.center, style: const TextStyle(color: Palette.textDim)),
        const SizedBox(height: 14),
        Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
          CopyChip(label: tr('host'), value: '${info.host}:${info.port}'),
          CopyChip(label: tr('code'), value: info.code),
        ]),
        if (_ips.length > 1) ...[
          const SizedBox(height: 16),
          Text(tr('ip_choose'), style: const TextStyle(color: Palette.textDim, fontSize: 12)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
            for (final e in _ips)
              ChoiceChip(
                label: Directionality(textDirection: TextDirection.ltr, child: Text('${e.ip}  (${e.name})')),
                selected: e.ip == info.host,
                onSelected: (_) => setState(() => _info = ConnectionInfo(e.ip, info.port, info.code, _pk)),
              ),
          ]),
        ],
      ]);

  Widget _connectedPanel(SessionController ctl) {
    filesFor(this.context, ctl); // listen for incoming files
    return AnimatedBuilder(
      animation: Listenable.merge([ctl.rtt, ctl.granted, ctl.effective, ctl.quality, ctl.verified, _pending]),
      builder: (_, __) => Column(mainAxisSize: MainAxisSize.min, children: [
        const SecureBadge(),
        const SizedBox(height: 16),
        GlassCard(
          child: Row(children: [
            SignalBars(rtt: ctl.rtt.value),
            const SizedBox(width: 12),
            Expanded(child: Text(tr('rtt_live'))),
            Directionality(textDirection: TextDirection.ltr, child: Text(rttText(ctl.rtt.value), style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
        ),
        const SizedBox(height: 12),
        VerifyCard(key: ObjectKey(ctl), ctl: ctl),
        const SizedBox(height: 16),
        PermTile(
          icon: Icons.mouse_rounded,
          title: tr('remote'),
          subtitle: tr('remote_sub'),
          on: ctl.granted.value.contains(PermKind.control),
          busy: _pending.value.contains(PermKind.control),
          onTap: () => _toggle(ctl, PermKind.control),
        ),
        const SizedBox(height: 10),
        PermTile(
          icon: Icons.volume_up_rounded,
          title: tr('audio'),
          subtitle: tr('audio_sub'),
          on: ctl.granted.value.contains(PermKind.audio),
          busy: _pending.value.contains(PermKind.audio),
          onTap: () => _toggle(ctl, PermKind.audio),
        ),
        const SizedBox(height: 10),
        Material(
          color: Palette.surface,
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => _openQuality(ctl),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                const IconBadge(Icons.tune_rounded, size: 44, color: Colors.white24),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(tr('quality'), style: const TextStyle(fontWeight: FontWeight.w700)),
                    Text('${_qName(ctl.quality.value)} · ${tr('eff_quality')}: ${_qName(ctl.effective.value)}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.textDim)),
                  ]),
                ),
                const Icon(Icons.expand_less_rounded, color: Palette.textDim),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 14),
        PrimaryButton(
          label: tr('test_center'),
          icon: Icons.fact_check_rounded,
          outlined: true,
          onPressed: () => Navigator.of(context).push(slideRoute(TestScreen(ctl: ctl, viewer: _viewer))),
        ),
        const SizedBox(height: 20),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Pulse(child: const Icon(Icons.hourglass_top_rounded, size: 18, color: Palette.textDim)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(NativeBridge.available ? tr('waiting_stream') : tr('no_native'),
                textAlign: TextAlign.center, style: const TextStyle(color: Palette.textDim)),
          ),
        ]),
      ]),
    );
  }

  // ------------------------------------------------------------ full screen viewer

  /// Labelled toolbar button; shares the width, so nothing scrolls off screen.
  Widget _tool(IconData icon, String label, VoidCallback onTap, {bool active = false, bool busy = false, Color? color}) =>
      Expanded(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          margin: const EdgeInsets.symmetric(horizontal: 2),
          decoration: BoxDecoration(
            color: color,
            gradient: active ? const LinearGradient(colors: [Palette.accent, Palette.accent2]) : null,
            boxShadow: active ? const [BoxShadow(color: Color(0x662F7BFF), blurRadius: 12)] : null,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: busy
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      _showBar(); // restart the auto-hide countdown
                      onTap();
                    },
              child: SizedBox(
                height: 54,
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  busy
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(icon, size: 23),
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
          ),
        ),
      );

  Widget _panel(Widget child) => Material(
        color: const Color(0xE60B1020),
        borderRadius: BorderRadius.circular(18),
        child: Padding(padding: const EdgeInsets.all(4), child: child),
      );

  void _openMore(SessionController ctl, ViewerPipeline v) => showModalBottomSheet<void>(
        context: context,
        builder: (ctx) {
          Widget item(IconData icon, String title, VoidCallback run) => ListTile(
              leading: Icon(icon),
              title: Text(title),
              onTap: () {
                Navigator.pop(ctx);
                run();
              });
          final next = (AppSettings.instance.colorLevel + 1) % videoColorKeys.length;
          return SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              item(Icons.tune_rounded, tr('quality'), () => _openQuality(ctl)),
              item(Icons.palette_rounded, '${tr('colors')}: ${tr(videoColorKeys[AppSettings.instance.colorLevel])}',
                  () => setState(() {
                        AppSettings.instance.setColorLevel(next);
                      })),
              item(Icons.fact_check_rounded, tr('test_center'),
                  () => Navigator.of(context).push(slideRoute(TestScreen(ctl: ctl, viewer: v)))),
            ]),
          );
        },
      );

  Widget _overlay(BuildContext context, SessionController ctl, ViewerPipeline v) {
    final files = filesFor(this.context, ctl);
    return AnimatedBuilder(
      animation: Listenable.merge([ctl.rtt, ctl.granted, ctl.effective, _pending, files]),
      builder: (_, __) {
        final canCtl = ctl.granted.value.contains(PermKind.control);
        final moving = files.items.where((t) => t.status == 'f_active');
        final percent = moving.isEmpty || moving.first.size == 0 ? null : '${moving.first.done * 100 ~/ moving.first.size}%';
        final ping = Row(mainAxisSize: MainAxisSize.min, children: [
          SignalBars(rtt: ctl.rtt.value),
          const SizedBox(width: 6),
          Text(rttText(ctl.rtt.value), textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12)),
        ]);
        if (!_barOpen) {
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: GestureDetector(
              onTap: _showBar,
              child: _panel(Padding(
                padding: const EdgeInsets.all(6),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  ping,
                  if (percent != null) Text('  ⇅ $percent'),
                  const Icon(Icons.expand_more_rounded),
                ]),
              )),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.all(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              _panel(Row(children: [
                _tool(Icons.logout_rounded, tr('t_exit'), () => Navigator.of(context).maybePop(), color: const Color(0x55FF5A6A)),
                _tool(Icons.mouse_rounded, tr('t_control'), () => _toggle(ctl, PermKind.control),
                    active: canCtl, busy: _pending.value.contains(PermKind.control)),
                _tool(Icons.volume_up_rounded, tr('t_sound'), () => _toggle(ctl, PermKind.audio),
                    active: ctl.granted.value.contains(PermKind.audio), busy: _pending.value.contains(PermKind.audio)),
                _tool(Icons.sports_esports_rounded, tr('t_game'), () => setState(() => _game = !_game), active: _game),
                _tool(Icons.attach_file_rounded, percent ?? tr('t_files'),
                    () => showModalBottomSheet<void>(context: context, builder: (_) => FilePanel(files)),
                    active: percent != null),
                _tool(Icons.more_horiz_rounded, tr('t_more'), () => _openMore(ctl, v)),
                _tool(Icons.expand_less_rounded, tr('t_hide'), () {
                  _barTimer?.cancel();
                  setState(() => _barOpen = false);
                }),
              ])),
              const SizedBox(height: 6),
              _panel(Row(mainAxisSize: MainAxisSize.min, children: [
                if (canCtl) ...[
                  IconButton(onPressed: () => v.systemKey(1), tooltip: 'Back', icon: const Icon(Icons.arrow_back_rounded)),
                  IconButton(onPressed: () => v.systemKey(2), tooltip: 'Home', icon: const Icon(Icons.circle_outlined)),
                  IconButton(onPressed: () => v.systemKey(3), tooltip: 'Recents', icon: const Icon(Icons.crop_square_rounded)),
                ],
                Padding(padding: const EdgeInsets.all(8), child: ping),
              ])),
            ]),
          ),
        );
      },
    );
  }

  int _btn(PointerEvent e) {
    if (e.kind != PointerDeviceKind.mouse) return 0;
    if ((e.buttons & kSecondaryMouseButton) != 0) return 1;
    if ((e.buttons & kMiddleMouseButton) != 0) return 2;
    return 0;
  }

  Widget _fullscreen(BuildContext context, SessionController ctl, ViewerPipeline v, (int, int) sz) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(
          child: LayoutBuilder(builder: (ctx, c) {
            final view = Size(c.maxWidth, c.maxHeight);
            return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                if (_finger != null) return;
                _finger = e.pointer;
                v.pointer(InputKind.down, e.localPosition, view, button: _btn(e));
              },
              onPointerMove: (e) {
                if (e.pointer == _finger) v.pointer(InputKind.move, e.localPosition, view);
              },
              onPointerHover: (e) => v.pointer(InputKind.move, e.localPosition, view), // mouse moves the PC cursor
              onPointerUp: (e) {
                if (e.pointer != _finger) return;
                _finger = null;
                v.pointer(InputKind.up, e.localPosition, view);
              },
              onPointerCancel: (e) {
                if (e.pointer != _finger) return;
                _finger = null;
                v.pointer(InputKind.up, e.localPosition, view);
              },
              onPointerSignal: (s) {
                if (s is PointerScrollEvent) v.scroll(s.localPosition, s.scrollDelta.dy, view);
              },
              child: Center(
                child: AspectRatio(aspectRatio: sz.$1 / sz.$2, child: boostColors(AppSettings.instance.colorLevel, Texture(textureId: _textureId!))),
              ),
            );
          }),
        ),
        if (_game) Positioned.fill(child: GameOverlay(viewer: v, content: sz)),
        SafeArea(child: Align(alignment: Alignment.topCenter, child: _overlay(context, ctl, v))),
      ]),
    );
  }

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final l = _listener;
    final info = _info;

    if (l == null || info == null) {
      final failed = _noNetwork || _startError != null;
      return AppPage(
        title: tr('recv_screen'),
        child: failed
            ? GlassCard(
                borderColor: Palette.bad.withAlpha(140),
                child: Column(children: [
                  const Icon(Icons.wifi_off_rounded, color: Palette.bad, size: 40),
                  const SizedBox(height: 10),
                  Text(_noNetwork ? tr('no_network') : tr('listen_err'), textAlign: TextAlign.center),
                  if (_startError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(_startError!, style: const TextStyle(color: Palette.textDim, fontSize: 12)),
                      ),
                    ),
                  const SizedBox(height: 14),
                  PrimaryButton(label: tr('retry'), icon: Icons.refresh_rounded, onPressed: _restart),
                ]),
              )
            : const Center(child: CircularProgressIndicator()),
      );
    }

    return ValueListenableBuilder<ListenerState>(
      valueListenable: l.state,
      builder: (_, st, __) {
        final v = _viewer;
        final ctl = l.controller.value;
        if (st == ListenerState.connected && ctl != null && v != null && _textureId != null) {
          return ValueListenableBuilder<(int, int)?>(
            valueListenable: v.size,
            builder: (_, sz, __) => sz == null
                ? AppPage(title: tr('recv_screen'), child: _connectedPanel(ctl))
                : _fullscreen(context, ctl, v, sz),
          );
        }
        return AppPage(
          title: tr('recv_screen'),
          help: true,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _statePill(st),
            const SizedBox(height: 20),
            if (st == ListenerState.connected && ctl != null)
              _connectedPanel(ctl)
            else if (st == ListenerState.listening || st == ListenerState.handshaking || st == ListenerState.idle)
              _qrCard(info)
            else if (st == ListenerState.locked || st == ListenerState.error)
              PrimaryButton(label: tr('restart_listen'), icon: Icons.refresh_rounded, onPressed: _restart),
          ]),
        );
      },
    );
  }
}

class _QualityOption extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;
  const _QualityOption({required this.title, required this.subtitle, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      decoration: BoxDecoration(
        color: selected ? Palette.accent.withAlpha(40) : Palette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: selected ? Palette.accent : Palette.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                Directionality(
                  textDirection: Directionality.of(context),
                  child: Text(subtitle, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.textDim)),
                ),
              ]),
            ),
            Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                color: selected ? Palette.accent : Colors.white30),
          ]),
        ),
      ),
      ),
    );
  }
}
