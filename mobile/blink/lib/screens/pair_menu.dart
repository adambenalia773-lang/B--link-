import 'package:flutter/material.dart';
import '../strings.dart';
import 'mode_select.dart';
import 'receive_screen.dart';
import 'send_screen.dart';
import 'widgets.dart';

/// The two choices shown after picking a pairing type: send or receive.
class PairMenuScreen extends StatelessWidget {
  final PairKind kind;
  const PairMenuScreen({super.key, required this.kind});

  String get _title => switch (kind) {
        PairKind.phonePhone => tr('phone_phone'),
        PairKind.phonePc => tr('phone_pc'),
        PairKind.pcPhone => tr('pc_phone'),
        PairKind.pcPc => tr('pc_pc'),
      };

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: _title,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        PressCard(
          leading: const IconBadge(Icons.screen_share_rounded),
          title: tr('send_screen'),
          subtitle: tr('send_sub'),
          delayMs: 60,
          onTap: () => Navigator.of(context).push(slideRoute(SendScreen(kind: kind))),
        ),
        const SizedBox(height: 16),
        PressCard(
          leading: const IconBadge(Icons.cast_connected_rounded),
          title: tr('recv_screen'),
          subtitle: tr('recv_sub'),
          delayMs: 160,
          onTap: () => Navigator.of(context).push(slideRoute(ReceiveScreen(kind: kind))),
        ),
      ]),
    );
  }
}
