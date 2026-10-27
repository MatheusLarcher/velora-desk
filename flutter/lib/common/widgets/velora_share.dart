import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Android: files shared to Velora from another app ("Share > Velora"). The user picks a
/// PC or phone, Velora connects to it and sends the files through the session chat, so they land in
/// the received-files folder of that device (Downloads by default).
class VeloraShare {
  static List<String> _pending = [];
  static String? _targetId;
  static bool _sheetOpen = false;

  /// Takes the files the Android side received and asks where to send them.
  static Future<void> check() async {
    if (!isAndroid) return;
    final List<dynamic>? files;
    try {
      files = await platformFFI
          .invokeMethodWithResult<List<dynamic>>('velora_take_shared_files');
    } catch (_) {
      return;
    }
    if (files == null || files.isEmpty) return;
    _pending = [..._pending, ...files.map((e) => e.toString())];
    _targetId = null;
    _askTarget();
  }

  /// Called when a session is ready; sends the files queued for that PC.
  static void onSessionReady(String peerId, FFI ffi) {
    if (_pending.isEmpty || _targetId == null) return;
    if (peerId.replaceAll(' ', '') != _targetId) return;
    if (!ffi.chatModel.canSendFile) return;
    final files = _pending;
    _pending = [];
    _targetId = null;
    showToast(files.length == 1
        ? 'Enviando 1 arquivo...'
        : 'Enviando ${files.length} arquivos...');
    for (final path in files) {
      ffi.chatModel.sendFile(path);
    }
  }

  static void _askTarget() {
    final context = globalKey.currentContext;
    if (context == null || _sheetOpen) return;
    _sheetOpen = true;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => _TargetSheet(count: _pending.length),
    ).then((id) {
      _sheetOpen = false;
      if (id is! String || id.isEmpty) {
        _pending = [];
        return;
      }
      _targetId = id.replaceAll(' ', '');
      final ctx = globalKey.currentContext;
      if (ctx != null) connect(ctx, _targetId!);
    });
  }
}

class _TargetSheet extends StatefulWidget {
  final int count;
  const _TargetSheet({required this.count});

  @override
  State<_TargetSheet> createState() => _TargetSheetState();
}

class _TargetSheetState extends State<_TargetSheet> {
  final _id = TextEditingController();

  @override
  void initState() {
    super.initState();
    bind.mainGetLastRemoteId().then((id) {
      if (mounted && _id.text.isEmpty) _id.text = id;
    });
  }

  @override
  void dispose() {
    _id.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final peers = gFFI.recentPeersModel.peers;
    return Padding(
      padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.upload_file_rounded, color: MyTheme.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                  widget.count == 1
                      ? 'Enviar 1 arquivo para outro dispositivo'
                      : 'Enviar ${widget.count} arquivos para outro dispositivo',
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w600)),
            ),
          ]),
          const SizedBox(height: 4),
          const Text(
              'O Velora conecta ao PC ou celular e o arquivo vai para a pasta Downloads dele.',
              style: TextStyle(fontSize: 12)),
          if (peers.isNotEmpty) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final p in peers)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.computer_rounded),
                      title: Text(p.alias.isNotEmpty
                          ? p.alias
                          : (p.hostname.isNotEmpty ? p.hostname : p.id)),
                      subtitle: Text(p.id),
                      onTap: () => Navigator.of(context).pop(p.id),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _id,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'Código do dispositivo', isDense: true),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              onPressed: () => Navigator.of(context).pop(_id.text.trim()),
              icon: const Icon(Icons.send_rounded, size: 18),
              label: const Text('Enviar'),
            ),
          ]),
        ],
      ),
    );
  }
}
