import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import '../strings.dart';
import '../theme.dart';
import 'pair_menu.dart';
import 'settings_screen.dart';
import 'widgets.dart';

enum PairKind { phonePhone, phonePc, pcPhone, pcPc }

bool get isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

class ModeSelectScreen extends StatelessWidget {
  const ModeSelectScreen({super.key});

  void _open(BuildContext c, PairKind k) =>
      Navigator.of(c).push(slideRoute(PairMenuScreen(kind: k)));

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context); // rebuild when the language changes
    final cards = isDesktop
        // PC build: PC<->PC (coming soon) and PC<->phone only.
        ? [
            PressCard(
              vertical: true,
              leading: const DevicePairIcon(Icons.computer_rounded, Icons.computer_rounded),
              title: tr('pc_pc'),
              soon: true,
              delayMs: 80,
            ),
            PressCard(
              vertical: true,
              leading: const DevicePairIcon(Icons.computer_rounded, Icons.smartphone_rounded),
              title: tr('pc_phone'),
              onTap: () => _open(context, PairKind.pcPhone),
              delayMs: 180,
            ),
          ]
        // Phone build: phone<->phone and phone<->PC.
        : [
            PressCard(
              vertical: true,
              leading: const DevicePairIcon(Icons.smartphone_rounded, Icons.smartphone_rounded),
              title: tr('phone_phone'),
              onTap: () => _open(context, PairKind.phonePhone),
              delayMs: 80,
            ),
            PressCard(
              vertical: true,
              leading: const DevicePairIcon(Icons.smartphone_rounded, Icons.computer_rounded),
              title: tr('phone_pc'),
              onTap: () => _open(context, PairKind.phonePc),
              delayMs: 180,
            ),
          ];
    return AppPage(
      title: 'B-Link',
      actions: [
        IconButton(
          icon: const Icon(Icons.settings_rounded, size: 22),
          onPressed: () => Navigator.of(context).push(slideRoute(const SettingsScreen())),
        ),
      ],
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(tr('choose_mode'),
            style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 18),
        for (final c in cards) Padding(padding: const EdgeInsets.only(bottom: 16), child: c),
      ]),
    );
  }
}
