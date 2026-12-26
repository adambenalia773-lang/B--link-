import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../connection_info.dart';
import '../diag.dart';
import '../strings.dart';
import '../theme.dart';

/// Must run before digitsOnly, which would otherwise drop Arabic digits.
class AsciiDigitsFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) =>
      newValue.copyWith(text: toAsciiDigits(newValue.text));
}

/// Fade + small slide, used for every page change.
Route<T> slideRoute<T>(Widget page) => PageRouteBuilder<T>(
      pageBuilder: (_, __, ___) => page,
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      transitionsBuilder: (_, anim, __, child) {
        final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(begin: const Offset(0.05, 0), end: Offset.zero).animate(curved),
            child: child,
          ),
        );
      },
    );

// ------------------------------------------------------------ background / page

class AppBackground extends StatelessWidget {
  final Widget child;
  const AppBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Palette.bg1, Palette.bg0]),
      ),
      child: Stack(children: [
        Positioned(top: -120, right: -80, child: _Glow(Palette.accent2, 320)),
        Positioned(bottom: -140, left: -100, child: _Glow(Palette.accent, 360)),
        Positioned.fill(child: child),
      ]),
    );
  }
}

class _Glow extends StatelessWidget {
  final Color color;
  final double size;
  const _Glow(this.color, this.size);
  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [color.withAlpha(70), color.withAlpha(0)]),
          ),
        ),
      );
}

/// Standard page: gradient background, transparent app bar, centered column
/// capped in width (looks right on a phone and on a PC window).
class AppPage extends StatelessWidget {
  final String title;
  final Widget child;
  final List<Widget> actions;
  final bool showDiag;
  final bool help;
  final double maxWidth;
  const AppPage({
    super.key,
    required this.title,
    required this.child,
    this.actions = const [],
    this.showDiag = true,
    this.help = false,
    this.maxWidth = 560,
  });

  @override
  Widget build(BuildContext context) {
    return AppBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: Text(title),
          actions: [
            ...actions,
            if (help)
              IconButton(
                tooltip: tr('help_title'),
                icon: const Icon(Icons.help_outline_rounded, size: 22),
                onPressed: () => showConnectHelp(context),
              ),
            if (showDiag)
              IconButton(
                tooltip: tr('diag_title'),
                icon: const Icon(Icons.bug_report_outlined, size: 20),
                onPressed: () => Navigator.of(context).push(slideRoute(const DiagScreen())),
              ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (ctx, c) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: c.maxHeight - 32),
                child: Center(
                  child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class DiagScreen extends StatelessWidget {
  const DiagScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: tr('diag_title'),
      showDiag: false,
      maxWidth: 760,
      actions: [
        IconButton(
          tooltip: tr('diag_copy'),
          icon: const Icon(Icons.copy_all_rounded),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: Diag.dump()));
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('copied'))));
          },
        ),
        IconButton(icon: const Icon(Icons.delete_outline), onPressed: Diag.clear),
      ],
      child: ValueListenableBuilder<List<String>>(
        valueListenable: Diag.entries,
        builder: (_, list, __) => list.isEmpty
            ? Padding(padding: const EdgeInsets.all(24), child: Text(tr('diag_empty'), textAlign: TextAlign.center))
            : GlassCard(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: SelectableText(
                    list.reversed.join('\n'),
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.4),
                  ),
                ),
              ),
      ),
    );
  }
}

// ------------------------------------------------------------ motion helpers

class Entrance extends StatefulWidget {
  final Widget child;
  final int delayMs;
  const Entrance({super.key, required this.child, this.delayMs = 0});
  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 450));

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(Duration(milliseconds: widget.delayMs), () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: CurvedAnimation(parent: _c, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 0.08), end: Offset.zero)
            .animate(CurvedAnimation(parent: _c, curve: Curves.easeOutCubic)),
        child: widget.child,
      ),
    );
  }
}

/// Gentle looping scale/fade, for "alive" indicators.
class Pulse extends StatefulWidget {
  final Widget child;
  final double min;
  final Duration duration;
  const Pulse({super.key, required this.child, this.min = 0.85, this.duration = const Duration(milliseconds: 1400)});
  @override
  State<Pulse> createState() => _PulseState();
}

class _PulseState extends State<Pulse> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: widget.duration)..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = CurvedAnimation(parent: _c, curve: Curves.easeInOut);
    return AnimatedBuilder(
      animation: t,
      builder: (_, child) => Opacity(
        opacity: 0.55 + 0.45 * t.value,
        child: Transform.scale(scale: widget.min + (1 - widget.min) * t.value, child: child),
      ),
      child: widget.child,
    );
  }
}

// ------------------------------------------------------------ building blocks

class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final Color? borderColor;
  const GlassCard({super.key, required this.child, this.padding = const EdgeInsets.all(18), this.borderColor});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: padding,
        decoration: BoxDecoration(
          color: Palette.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: borderColor ?? Palette.border),
        ),
        child: Material(type: MaterialType.transparency, child: child),
      );
}

class IconBadge extends StatelessWidget {
  final IconData icon;
  final double size;
  final Color? color;
  const IconBadge(this.icon, {super.key, this.size = 56, this.color});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: color == null ? Palette.gradient : null,
          color: color,
          borderRadius: BorderRadius.circular(size * 0.3),
          boxShadow: [BoxShadow(color: (color ?? Palette.accent).withAlpha(70), blurRadius: 16, offset: const Offset(0, 6))],
        ),
        child: Icon(icon, color: Colors.white, size: size * 0.5),
      );
}

/// Two device badges joined by a pulsing swap arrow.
class DevicePairIcon extends StatelessWidget {
  final IconData left;
  final IconData right;
  const DevicePairIcon(this.left, this.right, {super.key});

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: TextDirection.ltr,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          IconBadge(left),
          const SizedBox(width: 10),
          Pulse(child: const Icon(Icons.swap_horiz_rounded, size: 30, color: Palette.textDim)),
          const SizedBox(width: 10),
          IconBadge(right),
        ]),
      );
}

class StatusPill extends StatelessWidget {
  final String text;
  final Color color;
  final bool pulsing;
  const StatusPill({super.key, required this.text, required this.color, this.pulsing = false});

  @override
  Widget build(BuildContext context) {
    final dot = Container(width: 9, height: 9, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: color.withAlpha(36),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withAlpha(120)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        pulsing ? Pulse(min: 0.6, child: dot) : dot,
        const SizedBox(width: 8),
        Flexible(child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w600))),
      ]),
    );
  }
}

/// 4-bar link indicator from the round-trip time.
class SignalBars extends StatelessWidget {
  final Duration? rtt;
  const SignalBars({super.key, required this.rtt});

  int get level {
    final r = rtt;
    if (r == null) return 0;
    final ms = r.inMicroseconds / 1000.0;
    return ms < 15 ? 4 : ms < 40 ? 3 : ms < 80 ? 2 : 1;
  }

  @override
  Widget build(BuildContext context) {
    final l = level;
    final color = l >= 3 ? Palette.ok : (l == 2 ? Palette.warn : Palette.bad);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 4; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 5,
              height: 7.0 + i * 5,
              margin: const EdgeInsets.symmetric(horizontal: 1.5),
              decoration: BoxDecoration(color: i < l ? color : Colors.white24, borderRadius: BorderRadius.circular(2)),
            ),
        ],
      ),
    );
  }
}

String rttText(Duration? r) => r == null ? '…' : '${(r.inMicroseconds / 1000).toStringAsFixed(1)} ms';

class PrimaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool busy;
  final bool danger;
  final bool outlined;
  const PrimaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.busy = false,
    this.danger = false,
    this.outlined = false,
  });

  @override
  Widget build(BuildContext context) {
    final handler = busy || onPressed == null
        ? null
        : () {
            HapticFeedback.selectionClick();
            onPressed!();
          };
    final iconW = busy
        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
        : (icon == null ? null : Icon(icon));
    if (outlined) {
      return OutlinedButton.icon(onPressed: handler, icon: iconW ?? const SizedBox.shrink(), label: Text(label));
    }
    return FilledButton.icon(
      onPressed: handler,
      icon: iconW ?? const SizedBox.shrink(),
      label: Text(label),
      style: danger ? FilledButton.styleFrom(backgroundColor: Palette.bad) : null,
    );
  }
}

/// Large animated menu card: scales on hover/press, accent border, haptic tap.
class PressCard extends StatefulWidget {
  final Widget leading;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool soon;
  final bool vertical;
  final int delayMs;
  const PressCard({
    super.key,
    required this.leading,
    required this.title,
    this.subtitle,
    this.onTap,
    this.soon = false,
    this.vertical = false,
    this.delayMs = 0,
  });
  @override
  State<PressCard> createState() => _PressCardState();
}

class _PressCardState extends State<PressCard> {
  bool _down = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null && !widget.soon;
    final theme = Theme.of(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final texts = Column(
      crossAxisAlignment: widget.vertical ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(widget.title,
            textAlign: widget.vertical ? TextAlign.center : TextAlign.start,
            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        if (widget.subtitle != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(widget.subtitle!,
                textAlign: widget.vertical ? TextAlign.center : TextAlign.start,
                style: theme.textTheme.bodySmall?.copyWith(color: Palette.textDim)),
          ),
        if (widget.soon)
          Padding(padding: const EdgeInsets.only(top: 10), child: StatusPill(text: tr('soon'), color: Palette.warn)),
      ],
    );
    final body = widget.vertical
        ? Column(mainAxisSize: MainAxisSize.min, children: [widget.leading, const SizedBox(height: 16), texts])
        : Row(children: [
            widget.leading,
            const SizedBox(width: 16),
            Expanded(child: texts),
            if (enabled) Icon(rtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded, color: Palette.textDim),
          ]);
    return Entrance(
      delayMs: widget.delayMs,
      child: Opacity(
        opacity: enabled ? 1 : 0.55,
        child: AnimatedScale(
          scale: !enabled ? 1 : (_down ? 0.97 : (_hover ? 1.015 : 1)),
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            decoration: BoxDecoration(
              color: _hover || _down ? Palette.surfaceHi : Palette.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: enabled && (_hover || _down) ? Palette.accent : Palette.border, width: 1.2),
              boxShadow: enabled && _hover
                  ? [BoxShadow(color: Palette.accent.withAlpha(60), blurRadius: 26, offset: const Offset(0, 10))]
                  : const [],
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(24),
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: enabled
                    ? () {
                        HapticFeedback.selectionClick();
                        widget.onTap!();
                      }
                    : null,
                onHover: (v) => setState(() => _hover = v),
                onHighlightChanged: (v) => setState(() => _down = v),
                child: Padding(padding: const EdgeInsets.all(20), child: body),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tap to copy a value (address, code).
class CopyChip extends StatelessWidget {
  final String label;
  final String value;
  const CopyChip({super.key, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Palette.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          HapticFeedback.selectionClick();
          Clipboard.setData(ClipboardData(text: value));
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('copied'))));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.textDim)),
            const SizedBox(height: 2),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(value, style: const TextStyle(fontFamily: 'monospace', fontSize: 16, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.copy_rounded, size: 15, color: Palette.textDim),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// The verification number, big and grouped (123 456).
class SasView extends StatelessWidget {
  final String sas;
  const SasView(this.sas, {super.key});

  @override
  Widget build(BuildContext context) {
    final s = sas.length == 6 ? '${sas.substring(0, 3)} ${sas.substring(3)}' : sas;
    return GlassCard(
      child: Column(children: [
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Icon(Icons.verified_user_rounded, color: Palette.ok, size: 20),
          const SizedBox(width: 8),
          Text(tr('sas'), style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 8),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Text(s, style: const TextStyle(fontSize: 38, fontWeight: FontWeight.w800, letterSpacing: 5)),
        ),
        const SizedBox(height: 4),
        Text(tr('sas_hint'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.textDim)),
      ]),
    );
  }
}

/// Lock badge that pops in.
class SecureBadge extends StatelessWidget {
  const SecureBadge({super.key});
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 700),
        curve: Curves.elasticOut,
        builder: (_, v, child) => Transform.scale(scale: v.clamp(0.0, 1.3).toDouble(), child: child),
        child: Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Palette.ok,
            boxShadow: [BoxShadow(color: Palette.ok.withAlpha(90), blurRadius: 28)],
          ),
          child: const Icon(Icons.lock_rounded, color: Colors.white, size: 34),
        ),
      );
}

/// Permission row with a switch: off / waiting for approval / on.
class PermTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool on;
  final bool busy;
  final VoidCallback onTap;
  const PermTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.on,
    required this.busy,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: on ? Palette.accent.withAlpha(36) : Palette.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: on ? Palette.accent : Palette.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            IconBadge(icon, size: 44, color: on ? Palette.accent : Colors.white24),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(subtitle, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.textDim)),
              ]),
            ),
            busy
                ? const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.5))
                : Switch(value: on, onChanged: (_) => onTap()),
          ]),
        ),
      ),
      ),
    );
  }
}

/// Connecting / handshake / verify progress.
class ConnectSteps extends StatelessWidget {
  final int stage; // 0 connecting, 1 securing, 2 done
  const ConnectSteps({super.key, required this.stage});

  @override
  Widget build(BuildContext context) {
    final items = [tr('step_connect'), tr('step_secure'), tr('step_verify')];
    return GlassCard(
      child: Column(children: [
        for (var i = 0; i < items.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              SizedBox(
                width: 28,
                height: 28,
                child: i < stage
                    ? const Icon(Icons.check_circle_rounded, color: Palette.ok)
                    : (i == stage
                        ? const Padding(padding: EdgeInsets.all(4), child: CircularProgressIndicator(strokeWidth: 2.5))
                        : const Icon(Icons.circle_outlined, color: Colors.white30)),
              ),
              const SizedBox(width: 14),
              Text(items[i],
                  style: TextStyle(
                    color: i <= stage ? Colors.white : Palette.textDim,
                    fontWeight: i == stage ? FontWeight.w700 : FontWeight.w400,
                  )),
            ]),
          ),
      ]),
    );
  }
}

class NotImplementedNote extends StatelessWidget {
  const NotImplementedNote({super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(12),
        child: Text(tr('not_impl'), textAlign: TextAlign.center, style: const TextStyle(color: Palette.bad)),
      );
}

/// How to connect two devices with no router and no internet.
void showConnectHelp(BuildContext context) {
  Widget step(int n, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Palette.gradient),
            child: Text('$n', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text)),
        ]),
      );
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('help_title'), style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          step(1, tr('help_s1')),
          step(2, tr('help_s2')),
          step(3, tr('help_s3')),
          step(4, tr('help_s4')),
          const SizedBox(height: 8),
          Text(tr('help_note'), style: const TextStyle(color: Palette.textDim, fontSize: 12)),
        ]),
      ),
    ),
  );
}
