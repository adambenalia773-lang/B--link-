import 'package:flutter/material.dart';
import '../blp/controller.dart';
import '../strings.dart';
import '../theme.dart';
import 'widgets.dart';

/// "Do the numbers match?" Both users must confirm before screen, audio or
/// control can flow. Remembered devices are confirmed automatically by a
/// cryptographic proof.
class VerifyCard extends StatefulWidget {
  final SessionController ctl;
  const VerifyCard({super.key, required this.ctl});
  @override
  State<VerifyCard> createState() => _VerifyCardState();
}

class _VerifyCardState extends State<VerifyCard> {
  bool _remember = false;

  @override
  Widget build(BuildContext context) {
    final ctl = widget.ctl;
    return AnimatedBuilder(
      animation: Listenable.merge([ctl.localOk, ctl.verified, ctl.trustedPeer, ctl.peerName]),
      builder: (_, __) {
        final name = ctl.peerName.value;
        if (ctl.verified.value) {
          return GlassCard(
            borderColor: Palette.ok.withAlpha(130),
            child: Row(children: [
              const Icon(Icons.verified_rounded, color: Palette.ok),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${tr(ctl.trustedPeer.value ? 'trusted_ok' : 'verified_ok')}${name == null ? '' : ' · $name'}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              Directionality(textDirection: TextDirection.ltr, child: Text(ctl.sas, style: const TextStyle(color: Palette.textDim))),
            ]),
          );
        }
        return Column(mainAxisSize: MainAxisSize.min, children: [
          if (name != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(name, style: const TextStyle(fontWeight: FontWeight.w700))),
          SasView(ctl.sas),
          const SizedBox(height: 10),
          if (ctl.localOk.value)
            StatusPill(text: tr('wait_peer_confirm'), color: Palette.warn, pulsing: true)
          else ...[
            CheckboxListTile(
              value: _remember,
              onChanged: (v) => setState(() => _remember = v ?? false),
              title: Text(tr('remember_device')),
              subtitle: Text(tr('remember_sub'), style: const TextStyle(color: Palette.textDim, fontSize: 12)),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            PrimaryButton(
              label: tr('sas_match'),
              icon: Icons.check_rounded,
              onPressed: () => ctl.confirmSas(remember: _remember),
            ),
            const SizedBox(height: 8),
            PrimaryButton(label: tr('sas_mismatch'), icon: Icons.close_rounded, outlined: true, onPressed: () => ctl.reject()),
          ],
        ]);
      },
    );
  }
}
