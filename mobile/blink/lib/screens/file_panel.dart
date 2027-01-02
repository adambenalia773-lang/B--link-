import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../blp/controller.dart';
import '../blp/file_transfer.dart';
import '../native/bridge.dart';
import '../strings.dart';
import '../theme.dart';

final _of = Expando<FileTransfer>();
final _allowed = Expando<bool>(); // one approval per session

/// The session's transfer object; asks on [context] before the first file.
FileTransfer filesFor(BuildContext context, SessionController ctl) {
  var ft = _of[ctl];
  if (ft == null) {
    ft = _of[ctl] = FileTransfer(ctl, defaultSaveDir());
    if (Platform.isAndroid) NativeBridge.instance.askStorage().catchError((_) {});
  }
  ft.ask = (name, size) async {
    if (_allowed[ctl] == true) return true;
    if (!context.mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: Palette.bg1,
        content: Text('${tr('f_ask')}\n$name (${_mb(size)})', textAlign: TextAlign.center),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('deny'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('allow'))),
        ],
      ),
    );
    return _allowed[ctl] = ok ?? false;
  };
  return ft;
}

String _mb(num b) => b < 1 << 20 ? '${(b / 1024).toStringAsFixed(1)} KB' : '${(b / (1 << 20)).toStringAsFixed(1)} MB';

class FilePanel extends StatelessWidget {
  const FilePanel(this.ft, {super.key});
  final FileTransfer ft;

  Future<void> _pick() async {
    final r = await FilePicker.pickFiles(allowMultiple: true); // any type
    for (final p in r?.paths ?? const <String?>[]) {
      if (p != null) ft.send(p);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([ft, ft.ctl.verified]),
        builder: (_, __) => ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(8), children: [
            FilledButton.icon(
                onPressed: ft.ctl.verified.value ? _pick : null,
                icon: const Icon(Icons.attach_file_rounded),
                label: Text(tr('f_pick'))),
            if (Platform.isWindows)
              OutlinedButton.icon(
                  onPressed: ft.ctl.verified.value
                      ? () async {
                          final dir = await FilePicker.getDirectoryPath();
                          if (dir != null) ft.sendFolder(dir);
                        }
                      : null,
                  icon: const Icon(Icons.folder_rounded),
                  label: Text(tr('f_folder'))),
            for (final t in ft.items.reversed)
              ListTile(
                leading: Icon(t.outgoing ? Icons.upload_rounded : Icons.download_rounded),
                title: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${_mb(t.done)} / ${_mb(t.size)} · ${_mb(t.speed)}/s · ${tr(t.status)}'),
                  if (t.status == 'f_active') LinearProgressIndicator(value: t.size == 0 ? 1 : t.done / t.size),
                  if (t.status == 'f_done' && !t.outgoing) Text(t.path!, textDirection: TextDirection.ltr),
                ]),
                trailing: t.open ? IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => ft.cancel(t)) : null,
              ),
          ]),
        ),
      );
}
