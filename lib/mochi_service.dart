import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'protocol.dart';

class Peer {
  const Peer({required this.id, required this.name, required this.platform, required this.host, required this.port, required this.seen, this.manual = false});
  final String id;
  final String name;
  final String platform;
  final String host;
  final int port;
  final DateTime seen;
  final bool manual;
}

class IncomingRequest {
  IncomingRequest({required this.sender, required this.kind, required this.filename, required this.size, required this.text});
  final String sender;
  final String kind;
  final String filename;
  final int size;
  final String text;
  final Completer<bool> decision = Completer<bool>();
}

class TransferEvent {
  TransferEvent(this.message, this.success) : at = DateTime.now();
  final String message;
  final bool success;
  final DateTime at;
}

class MochiService extends ChangeNotifier {
  String id = '';
  String name = '';
  String? error;
  String? activity;
  double progress = 0;
  bool started = false;

  final Map<String, Peer> _peers = {};
  final Set<String> favorites = {};
  final List<IncomingRequest> requests = [];
  final List<TransferEvent> events = [];
  final List<String> manualHosts = [];
  RawDatagramSocket? _discovery;
  ServerSocket? _server;
  StreamSubscription<RawSocketEvent>? _subscription;
  Timer? _timer;
  SharedPreferences? _prefs;
  Future<void> Function(IncomingRequest)? onRequest;

  List<Peer> get peers {
    final result = _peers.values.toList();
    result.sort((a, b) {
      final af = favorites.contains(a.id) ? 0 : 1;
      final bf = favorites.contains(b.id) ? 0 : 1;
      if (af != bf) return af.compareTo(bf);
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return result;
  }

  Future<void> start() async {
    if (started) return;
    try {
      _prefs = await SharedPreferences.getInstance();
      id = _prefs!.getString('device_id') ?? randomId();
      name = _prefs!.getString('device_name') ?? Platform.localHostname;
      favorites.addAll(_prefs!.getStringList('favorites') ?? []);
      manualHosts.addAll(_prefs!.getStringList('manual_hosts') ?? []);
      await _prefs!.setString('device_id', id);
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, transferPort);
      _server!.listen(_handleConnection, onError: (Object e) => _record('Odbieranie: $e', false));
      _discovery = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort, reuseAddress: true);
      _discovery!.broadcastEnabled = true;
      _subscription = _discovery!.listen(_onDatagram);
      _timer = Timer.periodic(const Duration(seconds: 3), (_) {
        _announce();
        final cutoff = DateTime.now().subtract(const Duration(seconds: 13));
        final count = _peers.length;
        _peers.removeWhere((_, peer) => !peer.manual && peer.seen.isBefore(cutoff));
        if (_peers.length != count) notifyListeners();
      });
      for (final host in manualHosts) {
        _peers['manual:$host'] = Peer(id: 'manual:$host', name: host, platform: 'unknown', host: host, port: transferPort, seen: DateTime.now(), manual: true);
      }
      started = true;
      error = null;
      _announce();
      notifyListeners();
    } catch (e) {
      error = '$e';
      await stop();
      notifyListeners();
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    await _subscription?.cancel();
    _discovery?.close();
    await _server?.close();
    _discovery = null;
    _server = null;
    started = false;
    notifyListeners();
  }

  void _announce({InternetAddress? to, int port = discoveryPort}) {
    final socket = _discovery;
    if (socket == null) return;
    final bytes = utf8.encode(jsonEncode({
      'app': 'mochi', 'v': protocolVersion, 'id': id,
      'name': name, 'platform': Platform.operatingSystem, 'port': transferPort,
    }));
    try {
      socket.send(bytes, to ?? InternetAddress('255.255.255.255'), port);
    } catch (e) {
      error = '$e';
      notifyListeners();
    }
  }

  void refresh() => _announce();

  void _onDatagram(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    Datagram? datagram;
    while ((datagram = _discovery?.receive()) != null) {
      final d = datagram!;
      try {
        if (d.data.length > 1024) continue;
        final value = jsonDecode(utf8.decode(d.data));
        if (value is! Map<String, dynamic> || value['app'] != 'mochi' || value['v'] != protocolVersion) continue;
        final peerId = value['id'];
        final peerName = value['name'];
        final port = value['port'];
        if (peerId is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(peerId) || peerId == id || peerName is! String || peerName.isEmpty || peerName.length > 80 || port is! int || port < 1 || port > 65535) continue;
        final host = d.address.address;
        final previous = _peers[peerId];
        _peers[peerId] = Peer(id: peerId, name: peerName, platform: value['platform'] is String ? value['platform'] as String : 'unknown', host: host, port: port, seen: DateTime.now());
        if (previous == null || previous.name != peerName || previous.host != host || previous.port != port) notifyListeners();
        if (previous == null) _announce(to: d.address, port: d.port);
      } catch (_) {}
    }
  }

  Future<void> rename(String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > 80) return;
    name = trimmed;
    await _prefs?.setString('device_name', name);
    _announce();
    notifyListeners();
  }

  Future<void> toggleFavorite(Peer peer) async {
    if (!favorites.add(peer.id)) favorites.remove(peer.id);
    await _prefs?.setStringList('favorites', favorites.toList());
    notifyListeners();
  }

  Future<bool> addManual(String host) async {
    final ip = InternetAddress.tryParse(host.trim());
    if (ip == null || ip.type != InternetAddressType.IPv4 || ip.isLoopback || ip.isMulticast) return false;
    if (!manualHosts.contains(ip.address)) manualHosts.add(ip.address);
    _peers['manual:${ip.address}'] = Peer(id: 'manual:${ip.address}', name: ip.address, platform: 'unknown', host: ip.address, port: transferPort, seen: DateTime.now(), manual: true);
    await _prefs?.setStringList('manual_hosts', manualHosts);
    notifyListeners();
    return true;
  }

  Future<void> removeManual(Peer peer) async {
    if (!peer.manual) return;
    manualHosts.remove(peer.host);
    _peers.remove(peer.id);
    favorites.remove(peer.id);
    await _prefs?.setStringList('manual_hosts', manualHosts);
    await _prefs?.setStringList('favorites', favorites.toList());
    notifyListeners();
  }

  Future<void> sendText(Peer peer, String value) async {
    final bytes = utf8.encode(value);
    if (bytes.isEmpty || bytes.length > maxTextBytes) throw const FormatException('Tekst może mieć maksymalnie 64 KB');
    await _send(peer, {'kind': 'text', 'size': bytes.length}, textData: bytes);
  }

  Future<void> sendFiles(Peer peer, List<XFile> files) async {
    for (final file in files) {
      final length = await file.length();
      if (length > maxFileBytes) throw const FormatException('Plik jest zbyt duży');
      await _send(peer, {'kind': 'file', 'filename': safeName(file.name), 'size': length}, file: file);
    }
  }

  Future<void> _send(Peer peer, Map<String, Object> meta, {XFile? file, List<int>? textData}) async {
    Socket? socket;
    SocketReader? reader;
    activity = '${file == null ? 'Tekst' : file.name} → ${peer.name}';
    progress = 0;
    notifyListeners();
    try {
      socket = await Socket.connect(peer.host, peer.port, timeout: const Duration(seconds: 7));
      socket.setOption(SocketOption.tcpNoDelay, true);
      reader = SocketReader(socket.timeout(const Duration(minutes: 5)));
      sendJson(socket, {'v': protocolVersion, 'id': id, 'name': name, ...meta});
      await socket.flush();
      final approval = await reader.readJson();
      if (approval['ok'] != true) throw StateError('Odbiorca odrzucił lub nie zaakceptował przesyłki');
      if (textData != null) {
        socket.add(textData);
        await socket.flush();
      } else if (file != null) {
        final total = await file.length();
        var sent = 0;
        var lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);
        await socket.addStream(file.openRead().map((chunk) {
          sent += chunk.length;
          final now = DateTime.now();
          if (sent == total || now.difference(lastUpdate).inMilliseconds >= 100) {
            progress = total == 0 ? 1 : sent / total;
            lastUpdate = now;
            notifyListeners();
          }
          return chunk;
        }));
        await socket.flush();
      }
      final result = await reader.readJson();
      if (result['stored'] != true) throw StateError('Odbiorca nie potwierdził odbioru');
      _record('Wysłano ${file?.name ?? 'tekst'} do ${peer.name}', true);
    } catch (e) {
      _record('Nie wysłano do ${peer.name}: $e', false);
      rethrow;
    } finally {
      socket?.destroy();
      await reader?.close();
      activity = null;
      progress = 0;
      notifyListeners();
    }
  }

  Future<void> _handleConnection(Socket socket) async {
    SocketReader? reader;
    File? partial;
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
      reader = SocketReader(socket.timeout(const Duration(minutes: 5)));
      final message = await reader.readJson();
      if (message['v'] != protocolVersion || message['name'] is! String || message['kind'] is! String || message['size'] is! int) throw const FormatException('Niepoprawna prośba');
      final kind = message['kind'] as String;
      final size = message['size'] as int;
      final sender = (message['name'] as String).trim();
      if (sender.isEmpty || sender.length > 80 || (kind != 'file' && kind != 'text') || size < 0 || (kind == 'file' && size > maxFileBytes)) throw const FormatException('Niepoprawna przesyłka');
      if (kind == 'text' && (size == 0 || size > maxTextBytes)) throw const FormatException('Niepoprawny tekst');
      final filename = kind == 'file' && message['filename'] is String ? safeName(message['filename'] as String) : '';
      if (kind == 'file' && filename.isEmpty) throw const FormatException('Brak nazwy pliku');
      if (requests.length >= 5) {
        sendJson(socket, {'ok': false});
        await socket.flush();
        return;
      }
      final request = IncomingRequest(sender: sender, kind: kind, filename: filename, size: size, text: '');
      requests.add(request);
      notifyListeners();
      try {
        await onRequest?.call(request);
        final approved = await request.decision.future.timeout(const Duration(seconds: 60), onTimeout: () => false);
        requests.remove(request);
        notifyListeners();
        sendJson(socket, {'ok': approved});
        await socket.flush();
        if (!approved) return;
        if (kind == 'text') {
          final content = utf8.decode(await reader.readBytes(size));
          await Clipboard.setData(ClipboardData(text: content));
          sendJson(socket, {'stored': true});
          await socket.flush();
          _record('Tekst od $sender skopiowany do schowka', true);
          return;
        }
        final base = Platform.isAndroid ? await getApplicationDocumentsDirectory() : (await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory());
        final folder = Directory('${base.path}${Platform.pathSeparator}Mochi');
        await folder.create(recursive: true);
        partial = File('${folder.path}${Platform.pathSeparator}.${randomId()}.part');
        final output = partial.openWrite();
        activity = '$sender → $filename';
        progress = 0;
        notifyListeners();
        try {
          var lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);
          await reader.readFile(output, size, (received) {
            final now = DateTime.now();
            if (received == size || now.difference(lastUpdate).inMilliseconds >= 100) {
              progress = size == 0 ? 1 : received / size;
              lastUpdate = now;
              notifyListeners();
            }
          });
        } finally {
          await output.close();
        }
        var finalPath = '';
        if (Platform.isAndroid) {
          try {
            final uri = await const MethodChannel('dev.mochi/transfer').invokeMethod<String>('publishToDownloads', {'source': partial.path, 'name': filename});
            if (uri != null && uri.isNotEmpty) {
              finalPath = 'Pobrane/$filename';
              await partial.delete();
              partial = null;
            }
          } catch (_) {}
        }
        if (finalPath.isEmpty) {
          final dot = filename.lastIndexOf('.');
          final stem = dot > 0 ? filename.substring(0, dot) : filename;
          final ext = dot > 0 ? filename.substring(dot) : '';
          var target = File('${folder.path}${Platform.pathSeparator}$filename');
          var index = 1;
          while (await target.exists()) {
            target = File('${folder.path}${Platform.pathSeparator}$stem ($index)$ext');
            index++;
          }
          await partial.rename(target.path);
          partial = null;
          finalPath = target.path;
        }
        sendJson(socket, {'stored': true});
        await socket.flush();
        _record('Odebrano $filename od $sender: $finalPath', true);
      } finally {
        requests.remove(request);
        notifyListeners();
      }
    } catch (e) {
      _record('Błąd odbierania: $e', false);
    } finally {
      if (partial != null) {
        try { await partial.delete(); } catch (_) {}
      }
      activity = null;
      progress = 0;
      socket.destroy();
      await reader?.close();
      notifyListeners();
    }
  }

  void accept(IncomingRequest request, bool allow) {
    if (!request.decision.isCompleted) request.decision.complete(allow);
  }

  void _record(String message, bool success) {
    events.insert(0, TransferEvent(message, success));
    if (events.length > 30) events.removeLast();
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _subscription?.cancel();
    _discovery?.close();
    _server?.close();
    super.dispose();
  }
}
