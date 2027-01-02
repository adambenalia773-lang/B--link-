import 'package:flutter/material.dart';
import '../settings.dart';
import '../strings.dart';
import '../theme.dart';
import 'widgets.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final AppSettings _s = AppSettings.instance;
  late final TextEditingController _name = TextEditingController(text: _s.deviceName);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _lang(String code) async {
    appLocale.value = Locale(code);
    await _s.setLanguage(code);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final trusted = _s.trusted;
    return AppPage(
      title: tr('settings'),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        GlassCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('choose_lang'), style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            Wrap(spacing: 10, children: [
              ChoiceChip(label: const Text('العربية'), selected: appLocale.value.languageCode == 'ar', onSelected: (_) => _lang('ar')),
              ChoiceChip(label: const Text('English'), selected: appLocale.value.languageCode == 'en', onSelected: (_) => _lang('en')),
            ]),
          ]),
        ),
        const SizedBox(height: 12),
        GlassCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('device_name'), style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            TextField(controller: _name, maxLength: 40),
            PrimaryButton(
              label: tr('save'),
              icon: Icons.save_rounded,
              onPressed: () async {
                await _s.setDeviceName(_name.text);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('saved'))));
              },
            ),
          ]),
        ),
        const SizedBox(height: 12),
        GlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: SwitchListTile(
            value: _s.useUdp,
            title: Text(tr('udp_title'), style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text(tr('udp_sub'), style: const TextStyle(color: Palette.textDim, fontSize: 12)),
            onChanged: (v) async {
              await _s.setUseUdp(v);
              if (mounted) setState(() {});
            },
          ),
        ),
        const SizedBox(height: 12),
        GlassCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('trusted_devices'), style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            if (trusted.isEmpty)
              Text(tr('trusted_none'), style: const TextStyle(color: Palette.textDim))
            else
              for (final d in trusted)
                Row(children: [
                  const Icon(Icons.devices_rounded, color: Palette.accent),
                  const SizedBox(width: 12),
                  Expanded(child: Text(d.name)),
                  TextButton(
                    onPressed: () async {
                      await _s.forget(d.id);
                      if (mounted) setState(() {});
                    },
                    child: Text(tr('forget'), style: const TextStyle(color: Palette.bad)),
                  ),
                ]),
          ]),
        ),
      ]),
    );
  }
}
