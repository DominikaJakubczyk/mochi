import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'mochi_service.dart';
import 'protocol.dart';

class HistoryPanel extends StatelessWidget {
  const HistoryPanel({super.key, required this.service, required this.onMessage});

  final MochiService service;
  final void Function(String) onMessage;

  static const _ink = Color(0xFF453A5E);
  static const _lavender = Color(0xFF8470D8);

  String _date(int milliseconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds);
    String two(int value) => value.toString().padLeft(2, '0');
    return date.day.toString() + '.' + two(date.month) + '.' + date.year.toString() +
      ' ' + two(date.hour) + ':' + two(date.minute);
  }

  String _outStatus(String status) => switch (status) {
    'waiting' => 'W kolejce - czeka na urządzenie',
    'notified' => 'Zgłoszono - czeka na akceptację',
    'approved' => 'Zaakceptowano - czeka na pobranie',
    'sending' => 'Wysyłanie',
    'done' => 'Wysłano',
    'rejected' => 'Odrzucono',
    'cancelled' => 'Anulowano',
    'error' => 'Wymaga ponownego wyboru pliku',
    _ => status,
  };

  String _inStatus(String status) => switch (status) {
    'pending' => 'Czeka na Twoją akceptację',
    'approved' => 'Zaakceptowano - czeka na nadawcę',
    'receiving' => 'Pobieranie',
    'received' => 'Odebrano',
    'rejected' => 'Odrzucono',
    'cancelled' => 'Nadawca anulował',
    _ => status,
  };

  Future<void> _resend(Outgoing item) async {
    try {
      await service.resend(item);
      onMessage('Ponownie dodano do kolejki');
    } catch (e) {
      if (item.kind != 'file') {
        onMessage('$e');
        return;
      }
      try {
        final file = await openFile();
        if (file == null) return;
        final peer = service.findPeer(item.peerId) ?? Peer(
          id: item.peerId, name: item.peerName, platform: 'unknown',
          host: item.host, port: item.port,
          seen: DateTime.fromMillisecondsSinceEpoch(0), manual: true,
        );
        await service.sendFiles(peer, [file]);
        onMessage('Plik dodany do kolejki');
      } catch (error) {
        onMessage('$error');
      }
    }
  }

  Future<void> _sendBack(IncomingRequest item) async {
    final peer = service.findPeer(item.senderId);
    if (peer == null) {
      onMessage('Nadawca nie jest zapisany na liście urządzeń');
      return;
    }
    try {
      await service.sendText(peer, item.text);
      onMessage('Wiadomość dodana do kolejki');
    } catch (e) {
      onMessage('$e');
    }
  }

  Widget _card({required Widget child}) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(15),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: const Color(0xFFEFE6F6)),
    ),
    child: child,
  );

  Widget _showFullText(String value) => Builder(builder: (context) => TextButton(
    onPressed: () => showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: const Text('Wiadomość'),
      content: SizedBox(width: 560, child: SingleChildScrollView(child: SelectableText(value))),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Zamknij'))],
    )),
    child: const Text('Pokaż całą wiadomość'),
  ));

  Widget _outgoing(Outgoing item) {
    final isText = item.kind == 'text';
    final active = item.status == 'waiting' || item.status == 'notified' || item.status == 'approved';
    final success = item.status == 'done';
    return _card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(isText ? Icons.chat_bubble_outline_rounded : Icons.insert_drive_file_outlined, color: _lavender, size: 22),
        const SizedBox(width: 11),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Do ' + item.peerName, style: const TextStyle(fontWeight: FontWeight.w700, color: _ink)),
          Text(_outStatus(item.status), style: TextStyle(fontSize: 12, color: success ? const Color(0xFF35865D) : const Color(0xFF81758F))),
        ])),
        const Icon(Icons.north_east_rounded, color: _lavender, size: 19),
      ]),
      const SizedBox(height: 8),
      if (isText)
        SelectableText(item.text, maxLines: 5, style: const TextStyle(color: _ink))
      else
        Text(item.filename + '  ·  ' + prettySize(item.size), maxLines: 2, overflow: TextOverflow.ellipsis),
      if (isText && item.text.length > 240) _showFullText(item.text),
      if (item.lastError.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 5), child: Text(item.lastError, style: const TextStyle(color: Colors.redAccent, fontSize: 12))),
      const SizedBox(height: 8),
      Text(_date(item.created), style: const TextStyle(color: Colors.black45, fontSize: 11)),
      Wrap(alignment: WrapAlignment.end, spacing: 4, children: [
        if (isText)
          TextButton.icon(onPressed: () async {
            await Clipboard.setData(ClipboardData(text: item.text));
            onMessage('Skopiowano całą wiadomość');
          }, icon: const Icon(Icons.copy_rounded, size: 17), label: const Text('Kopiuj całość')),
        if (active || item.status == 'error')
          TextButton(onPressed: () => service.cancel(item), child: const Text('Anuluj')),
        if (item.status != 'sending' && item.status != 'waiting' && item.status != 'notified' && item.status != 'approved')
          TextButton.icon(
            onPressed: () => _resend(item),
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('Wyślij ponownie'),
          ),
      ]),
    ]));
  }

  Widget _incoming(IncomingRequest item) {
    final isText = item.kind == 'text';
    return _card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(isText ? Icons.chat_bubble_outline_rounded : Icons.download_rounded, color: _lavender, size: 22),
        const SizedBox(width: 11),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Od ' + item.sender, style: const TextStyle(fontWeight: FontWeight.w700, color: _ink)),
          Text(_inStatus(item.status), style: TextStyle(fontSize: 12, color: item.status == 'received' ? const Color(0xFF35865D) : const Color(0xFF81758F))),
        ])),
        const Icon(Icons.south_west_rounded, color: _lavender, size: 19),
      ]),
      const SizedBox(height: 8),
      if (isText && item.status == 'received')
        SelectableText(item.text, maxLines: 6, style: const TextStyle(color: _ink))
      else
        Text(isText ? 'Wiadomość tekstowa' : item.filename + '  ·  ' + prettySize(item.size),
          maxLines: 2, overflow: TextOverflow.ellipsis),
      if (isText && item.status == 'received' && item.text.length > 240) _showFullText(item.text),
      if (item.savedPath.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 4), child: Text(
          item.savedPath.startsWith('content:') ? service.locationNameFor(item.saveDirectory) : item.savedPath,
          maxLines: 2, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11, color: Colors.black45),
        )),
      if (item.lastError.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 5), child: Text(item.lastError,
          style: const TextStyle(fontSize: 12, color: Colors.deepOrange))),
      const SizedBox(height: 8),
      Text(_date(item.created), style: const TextStyle(fontSize: 11, color: Colors.black45)),
      Wrap(alignment: WrapAlignment.end, spacing: 4, children: [
        if (item.status == 'approved') ...[
          TextButton(onPressed: () => service.retryReceive(item), child: const Text('Spróbuj teraz')),
          if (!isText)
            TextButton(onPressed: () async {
              try {
                await service.chooseSaveFolder(request: item);
              } catch (e) {
                onMessage('Nie można zmienić folderu: $e');
              }
            }, child: const Text('Zmień folder')),
        ],
        if (isText && item.status == 'received') ...[
          TextButton.icon(onPressed: () async {
            await Clipboard.setData(ClipboardData(text: item.text));
            onMessage('Skopiowano całą wiadomość');
          }, icon: const Icon(Icons.copy_rounded, size: 17), label: const Text('Kopiuj całość')),
          TextButton(onPressed: () => _sendBack(item), child: const Text('Wyślij ponownie')),
        ],
      ]),
    ]));
  }

  List<Widget> _rows({int? limit}) {
    final entries = <({int time, Object item})>[];
    for (final item in service.outbox) {
      entries.add((time: item.created, item: item));
    }
    for (final item in service.inbox) {
      if (item.status != 'pending') {
        entries.add((time: item.created, item: item));
      }
    }
    entries.sort((a, b) => b.time.compareTo(a.time));
    return entries.take(limit ?? entries.length).map((entry) => switch (entry.item) {
      Outgoing item => _outgoing(item),
      IncomingRequest item => _incoming(item),
      _ => const SizedBox.shrink(),
    }).toList();
  }

  void _all(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: const Color(0xFFFFF9FD),
      builder: (context) => FractionallySizedBox(heightFactor: .85,
        child: Padding(padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Historia Mochi', style: TextStyle(fontSize: 23, fontWeight: FontWeight.w800, color: _ink)),
            const SizedBox(height: 14),
            Expanded(child: AnimatedBuilder(animation: service, builder: (context, _) =>
              ListView(children: _rows()))),
          ]),
        )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = service.outbox.length + service.inbox.where((item) => item.status != 'pending').length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Expanded(child: Text('Przesyłki i wiadomości',
          style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: _ink))),
        if (count > 10)
          TextButton(onPressed: () => _all(context), child: const Text('Wszystkie')),
      ]),
      const SizedBox(height: 10),
      if (count == 0)
        _card(child: const Text('Tutaj będą zapisane wiadomości i historia transferów.',
          style: TextStyle(color: Colors.black54)))
      else
        ..._rows(limit: 10),
    ]);
  }
}
