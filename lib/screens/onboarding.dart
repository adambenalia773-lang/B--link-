import 'package:flutter/material.dart';
import '../settings.dart';
import '../strings.dart';
import '../theme.dart';
import 'mode_select.dart';
import 'widgets.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const _Hero(),
                  const SizedBox(height: 32),
                  Entrance(
                    delayMs: 150,
                    child: Text(tr('welcome'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(height: 10),
                  Entrance(
                    delayMs: 250,
                    child: Text(tr('welcome_sub'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyLarge?.copyWith(color: Palette.textDim)),
                  ),
                  const SizedBox(height: 24),
                  Entrance(
                    delayMs: 350,
                    child: Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                      _Feature(Icons.usb_off_rounded, tr('feat_nocable')),
                      _Feature(Icons.wifi_off_rounded, tr('feat_offline')),
                      _Feature(Icons.lock_rounded, tr('feat_encrypted')),
                    ]),
                  ),
                  const SizedBox(height: 40),
                  Entrance(
                    delayMs: 450,
                    child: PrimaryButton(
                      label: tr('next'),
                      icon: Icons.arrow_forward_rounded,
                      onPressed: () => Navigator.of(context).push(slideRoute(const LanguageScreen())),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero();
  @override
  Widget build(BuildContext context) {
    Widget ring(double size, double alpha, double min) => Pulse(
          min: min,
          duration: const Duration(milliseconds: 2000),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(shape: BoxShape.circle, color: Palette.accent.withAlpha((alpha * 255).round())),
          ),
        );
    return SizedBox(
      width: 190,
      height: 190,
      child: Stack(alignment: Alignment.center, children: [
        ring(190, 0.10, 0.82),
        ring(144, 0.16, 0.9),
        Container(
          width: 100,
          height: 100,
          decoration: BoxDecoration(
            gradient: Palette.gradient,
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(color: Palette.accent.withAlpha(110), blurRadius: 30)],
          ),
          child: const Icon(Icons.cast_connected_rounded, size: 50, color: Colors.white),
        ),
      ]),
    );
  }
}

class _Feature extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Feature(this.icon, this.text);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Palette.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Palette.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: Palette.accent),
          const SizedBox(width: 6),
          Text(text, style: const TextStyle(fontSize: 13)),
        ]),
      );
}

class LanguageScreen extends StatelessWidget {
  const LanguageScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: appLocale,
      builder: (_, current, __) => AppPage(
        title: tr('choose_lang'),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _LangTile(code: 'ar', native: 'العربية', sub: 'Arabic', selected: current.languageCode == 'ar'),
          const SizedBox(height: 12),
          _LangTile(code: 'en', native: 'English', sub: 'الإنجليزية', selected: current.languageCode == 'en'),
          const SizedBox(height: 28),
          PrimaryButton(
            label: tr('continue'),
            icon: Icons.arrow_forward_rounded,
            onPressed: () {
              AppSettings.instance.setLanguage(current.languageCode);
              Navigator.of(context).pushReplacement(slideRoute(const ModeSelectScreen()));
            },
          ),
        ]),
      ),
    );
  }
}

class _LangTile extends StatelessWidget {
  final String code;
  final String native;
  final String sub;
  final bool selected;
  const _LangTile({required this.code, required this.native, required this.sub, required this.selected});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: selected ? Palette.accent.withAlpha(40) : Palette.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: selected ? Palette.accent : Palette.border, width: selected ? 1.6 : 1),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => appLocale.value = Locale(code),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(native, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                Text(sub, style: const TextStyle(color: Palette.textDim)),
              ]),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: selected
                  ? const Icon(Icons.check_circle_rounded, key: ValueKey('on'), color: Palette.accent)
                  : const Icon(Icons.circle_outlined, key: ValueKey('off'), color: Colors.white30),
            ),
          ]),
        ),
      ),
      ),
    );
  }
}
