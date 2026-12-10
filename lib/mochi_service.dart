import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mochi_models.dart';
import 'protocol.dart';

export 'mochi_models.dart';

class MochiService extends ChangeNotifier {
  String id = '', name = '';
  String? error, activity;
  double progress = 0;
  bool started = false;
  String saveDirectory = '';
  String localIp = '', wifiName = '';
  InternetAddress? _directedBroadcast;
  DateTime? _lastWifiLookup;
  static final _multicastAddress = InternetAddress('239.255.42.99');
  static const _platform = MethodChannel('dev.mochi/transfer');

  final Map<String, Peer> _peers = {};
  final Set<String> favorites = {};
  final List<String> manualHosts = [];
  final List<Outgoing> outbox = [];
  final List<IncomingRequest> inbox = [];
  final Set<String> _offering = {}, _receiving = {}, _sending = {}, _probing = {};
  final Set<Socket> _connections = {};
  final Map<String, DateTime> _attempts = {}, _peerFailures = {}, _lastProbed = {};
  RawDatagramSocket? _discovery;
  ServerSocket? _server;
  StreamSubscription<RawSocketEvent>? _subscription;
  Timer? _timer;
  SharedPreferences? _prefs;
  Future<void> _saving = Future<void>.value();
  Future<void> _savingPeers = Future<void>.value();
  int _ticks = 0;
  Future<void> Function(IncomingRequest)? onRequest;
  Future<void> Function(IncomingRequest)? onWithdrawn;
  Future<void> Function(IncomingRequest)? onReceived;

  List<IncomingRequest> get requests => inbox.where((item) => item.status == 'pending').toList();
  Peer? findPeer(String peerId) => _peers[peerId];

  List<Peer> get peers {
    final byHost = <String, Peer>{};
    int priority(Peer peer) => (peer.online ? 100 : 0) +
      (favorites.contains(peer.id) ? 30 : 0) +
      (peer.manual ? 0 : 20) + (peer.port == transferPort ? 10 : 0);
    for (final peer in _peers.values) {
      final previous = byHost[peer.host];
      if (previous == null || priority(peer) > priority(previous) ||
          (priority(peer) == priority(previous) && peer.seen.isAfter(previous.seen))) {
        byHost[peer.host] = peer;
      }
    }
    final result = byHost.values.toList();
    result.sort((a, b) {
      final af = favorites.contains(a.id) ? 0 : 1;
      final bf = favorites.contains(b.id) ? 0 : 1;
      if (af != bf) return af.compareTo(bf);
      if (a.online != b.online) return a.online ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return result;
  }

  Future<void> start() async {
    if (started) return;
    try {
      _prefs ??= await SharedPreferences.getInstance();
      id = _prefs!.getString('device_id') ?? randomId();
      final savedName = _prefs!.getString('device_name');
      if (savedName != null && savedName.trim().isNotEmpty && savedName.toLowerCase() != 'localhost') {
        name = savedName;
      } else if (Platform.isAndroid) {
        try {
          name = await const MethodChannel('dev.mochi/transfer').invokeMethod<String>('deviceName') ?? Platform.localHostname;
        } catch (_) {
          name = Platform.localHostname;
        }
      } else if (Platform.isMacOS) {
        try {
          name = await _platform.invokeMethod<String>('deviceName') ?? Platform.localHostname;
        } catch (_) {
          name = Platform.localHostname;
        }
      } else {
        name = Platform.localHostname;
      }
      await _prefs!.setString('device_id', id);
      saveDirectory = _prefs!.getString('save_directory') ?? '';
      if (Platform.isMacOS) {
        try {
          saveDirectory = await _platform.invokeMethod<String>('getSaveFolder') ?? '';
        } catch (_) {
          saveDirectory = '';
        }
      }
      favorites.clear();
      manualHosts.clear();
      _peers.clear();
      outbox.clear();
      inbox.clear();
      favorites.addAll(_prefs!.getStringList('favorites') ?? []);
      manualHosts.addAll(_prefs!.getStringList('manual_hosts') ?? []);
      _loadSaved();
      await _validateStaged();
      await _cleanStaging();
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, transferPort);
      _server!.listen(_handleConnection, onError: (Object value) {
        error = 'Nasłuchiwanie: $value';
        notifyListeners();
      });
      _discovery = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort, reuseAddress: true);
      _discovery!.broadcastEnabled = true;
      _subscription = _discovery!.listen(_onDatagram);
      try {
        for (final network in await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false)) {
          try { _discovery!.joinMulticast(_multicastAddress, network); } catch (_) {}
        }
      } catch (_) {}
      await refreshNetworkInfo();
      started = true;
      error = null;
      _ticks = 0;
      _announce();
      _timer = Timer.periodic(const Duration(seconds: 4), (_) {
        _ticks++;
        _announce();
        if (_ticks % 3 == 0) {
          refreshNetworkInfo();
          _probeKnownPeers();
          _retryQueue();
          notifyListeners();
        }
      });
      _probeKnownPeers();
      _retryQueue();
      notifyListeners();
      for (final request in requests.take(5)) {
        try {
          await onRequest?.call(request);
        } catch (_) {}
      }
    } catch (e) {
      error = '$e';
      await stop();
      notifyListeners();
    }
  }

  void _loadSaved() {
    try {
      final saved = jsonDecode(_prefs?.getString('known_peers_v2') ?? '[]') as List<dynamic>;
      for (final entry in saved) {
        final peer = Peer.fromJson(Map<String, dynamic>.from(entry as Map));
        _peers[peer.id] = peer;
      }
    } catch (_) {}
    for (final host in manualHosts) {
      _peers['manual:$host'] = Peer(id: 'manual:$host', name: host, platform: 'unknown',
        host: host, port: transferPort, seen: DateTime.fromMillisecondsSinceEpoch(0), manual: true);
    }
    try {
      final saved = jsonDecode(_prefs?.getString('outbox_v2') ?? '[]') as List<dynamic>;
      for (final entry in saved) {
        final item = Outgoing.fromJson(Map<String, dynamic>.from(entry as Map));
        if (item.status == 'sending') item.status = 'waiting';
        outbox.add(item);
      }
    } catch (_) {}
    try {
      final saved = jsonDecode(_prefs?.getString('inbox_v2') ?? '[]') as List<dynamic>;
      for (final entry in saved) {
        final item = IncomingRequest.fromJson(Map<String, dynamic>.from(entry as Map));
        if (item.status == 'receiving') item.status = 'approved';
        inbox.add(item);
      }
    } catch (_) {}
  }

  Future<void> _validateStaged() async {
    var changed = false;
    for (final item in outbox) {
      if (!item.staged || (item.status != 'waiting' &&
          item.status != 'notified' && item.status != 'approved')) continue;
      try {
        if (item.path.isNotEmpty && await File(item.path).length() == item.size) continue;
      } catch (_) {}
      item.status = 'error';
      item.lastError = 'Plik nie jest już dostępny. Wybierz go ponownie.';
      changed = true;
    }
    if (changed) await _save();
  }

  Future<void> _cleanStaging() async {
    if (!Platform.isAndroid && !Platform.isMacOS) return;
    try {
      final base = Platform.isMacOS
        ? await getApplicationSupportDirectory()
        : await getApplicationDocumentsDirectory();
      final directory = Directory(base.path + '/Mochi/outbox');
      if (await directory.exists()) {
        final active = outbox.where((item) => item.staged &&
          (item.status == 'waiting' || item.status == 'notified' ||
           item.status == 'approved' || item.status == 'sending' ||
           item.status == 'error'))
          .map((item) => item.path).toSet();
        await for (final entry in directory.list(followLinks: false)) {
          if (entry is! File || active.contains(entry.path)) continue;
          final name = entry.uri.pathSegments.last;
          if (!RegExp(r'^[a-f0-9]{32}(\.part)?$').hasMatch(name)) continue;
          try {
            await entry.delete();
          } catch (_) {}
        }
      }
      if (Platform.isAndroid) {
        final incoming = Directory(base.path + '/Mochi');
        if (await incoming.exists()) {
          await for (final entry in incoming.list(followLinks: false)) {
            if (entry is! File) continue;
            if (!RegExp(r'^\.[a-f0-9]{32}\.part$').hasMatch(entry.uri.pathSegments.last)) continue;
            try {
              await entry.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _save() {
    final outgoing = jsonEncode(outbox.map((item) => item.toJson()).toList());
    final incoming = jsonEncode(inbox.map((item) => item.toJson()).toList());
    _saving = _saving.catchError((Object _) {}).then((_) async {
      await _prefs?.setString('outbox_v2', outgoing);
      await _prefs?.setString('inbox_v2', incoming);
    });
    return _saving;
  }

  Future<void> _savePeers() {
    final saved = jsonEncode(_peers.values
      .where((peer) => !peer.manual).map((peer) => peer.toJson()).toList());
    _savingPeers = _savingPeers.catchError((Object _) {}).then((_) async {
      await _prefs?.setString('known_peers_v2', saved);
    });
    return _savingPeers;
  }

  void _trimHistory() {
    while (outbox.length > 300) {
      final index = outbox.lastIndexWhere((item) => item.status == 'done' ||
        item.status == 'cancelled' || item.status == 'rejected');
      if (index < 0) break;
      final removed = outbox.removeAt(index);
      _attempts.remove(removed.id);
      _offering.remove(removed.id);
    }
    while (inbox.length > 300) {
      final index = inbox.lastIndexWhere((item) => item.status == 'received' ||
        item.status == 'rejected' || item.status == 'cancelled');
      if (index < 0) break;
      final removed = inbox.removeAt(index);
      _attempts.remove('pull:' + removed.id);
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _subscription?.cancel();
    _subscription = null;
    _discovery?.close();
    _discovery = null;
    await _server?.close();
    _server = null;
    for (final socket in _connections.toList()) {
      socket.destroy();
    }
    _connections.clear();
    started = false;
    notifyListeners();
  }

  Future<void> refreshNetworkInfo() async {
    var ip = '';
    var ssid = wifiName;
    InternetAddress? broadcast;
    try {
      final networks = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      for (final network in networks) {
        if (network.name.startsWith('docker') || network.name.startsWith('veth') ||
            network.name.startsWith('tun') || network.name.startsWith('wg')) continue;
        for (final address in network.addresses) {
          if (isLocalAddress(address) && !address.isLoopback) {
            ip = address.address;
            break;
          }
        }
        if (ip.isNotEmpty) break;
      }
      if (Platform.isAndroid) {
        final details = await _platform.invokeMapMethod<String, String>('networkDetails');
        ip = details?['ip']?.isNotEmpty == true ? details!['ip']! : ip;
        ssid = details?['ssid'] ?? '';
        final value = details?['broadcast'] ?? '';
        broadcast = InternetAddress.tryParse(value);
      } else if (Platform.isMacOS) {
        final details = await _platform.invokeMapMethod<String, String>('networkDetails');
        ssid = details?['ssid'] ?? '';
      } else if (Platform.isLinux || Platform.isWindows) {
        final now = DateTime.now();
        if (_lastWifiLookup == null || now.difference(_lastWifiLookup!) >= const Duration(minutes: 1) || ip != localIp) {
          _lastWifiLookup = now;
          final result = Platform.isLinux
            ? await Process.run('nmcli', ['-t', '-f', 'IN-USE,SSID', 'dev', 'wifi', 'list', '--rescan', 'no']).timeout(const Duration(seconds: 2))
            : await Process.run('netsh', ['wlan', 'show', 'interfaces']).timeout(const Duration(seconds: 2));
          if (result.exitCode == 0) {
            ssid = '';
            for (final line in (result.stdout as String).split('\n')) {
              if (Platform.isLinux && line.startsWith('*:')) {
                ssid = line.substring(2).replaceAll(r'\:', ':');
                break;
              }
              if (Platform.isWindows) {
                final match = RegExp(r'^\s*SSID\s*:\s*(.+)$').firstMatch(line);
                if (match != null) {
                  ssid = match.group(1)!.trim();
                  break;
                }
              }
            }
          }
        }
      }
    } catch (_) {}
    if (ip != localIp || ssid != wifiName || broadcast?.address != _directedBroadcast?.address) {
      localIp = ip;
      wifiName = ssid;
      _directedBroadcast = broadcast;
      _announce();
      notifyListeners();
    }
  }

  void _announce({InternetAddress? to, int port = discoveryPort}) {
    final socket = _discovery;
    if (socket == null) return;
    final bytes = utf8.encode(jsonEncode({
      'app': 'mochi', 'v': protocolVersion, 'id': id,
      'name': name, 'platform': Platform.operatingSystem, 'port': transferPort,
    }));
    final destinations = to == null
      ? <InternetAddress>[InternetAddress('255.255.255.255'),
          if (_directedBroadcast != null) _directedBroadcast!, _multicastAddress]
      : <InternetAddress>[to];
    for (final destination in destinations) {
      try { socket.send(bytes, destination, port); } catch (_) {}
    }
    if (to == null && _ticks % 3 == 0) {
      for (final peer in _peers.values.take(24)) {
        final address = InternetAddress.tryParse(peer.host);
        if (address == null || !isLocalAddress(address) || address.isLoopback) continue;
        try { socket.send(bytes, address, discoveryPort); } catch (_) {}
      }
    }
  }

  void refresh() {
    refreshNetworkInfo();
    _lastProbed.clear();
    _announce();
    _probeKnownPeers();
    _retryQueue();
    notifyListeners();
  }

  void _wakePeer(String peerId) {
    _peerFailures.remove(peerId);
    for (final item in outbox) {
      if (item.peerId == peerId &&
          (item.status == 'waiting' || item.status == 'notified')) {
        _attempts.remove(item.id);
      }
    }
  }

  void _probeKnownPeers() {
    if (!started) return;
    final now = DateTime.now();
    final hosts = <String, Peer>{};
    for (final peer in _peers.values) {
      final current = hosts[peer.host];
      if (current == null || (!current.online && peer.online)) {
        hosts[peer.host] = peer;
      }
    }
    final candidates = hosts.values.toList()..sort((a, b) {
      final left = _lastProbed[a.host];
      final right = _lastProbed[b.host];
      if (left == null) return right == null ? 0 : -1;
      if (right == null) return 1;
      return left.compareTo(right);
    });
    for (final peer in candidates) {
      if (_probing.length >= 3) break;
      if (peer.online && now.difference(peer.seen).inSeconds < 9) continue;
      final last = _lastProbed[peer.host];
      final interval = peer.online ? 10 : 24;
      if (_probing.contains(peer.host) ||
          (last != null && now.difference(last).inSeconds < interval)) continue;
      _lastProbed[peer.host] = now;
      _probing.add(peer.host);
      _probePeer(peer).whenComplete(() => _probing.remove(peer.host));
    }
  }

  Future<void> _probePeer(Peer peer) async {
    Socket? socket;
    SocketReader? reader;
    try {
      socket = await Socket.connect(peer.host, peer.port, timeout: const Duration(seconds: 2));
      reader = SocketReader(socket.timeout(const Duration(seconds: 3)));
      sendJson(socket, {'v': protocolVersion, 'op': 'hello'});
      await socket.flush();
      final response = await reader.readJson();
      final peerId = response['id'];
      final peerName = response['name'];
      final peerPort = response['port'];
      if (response['v'] != protocolVersion ||
          peerId is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(peerId) || peerId == id ||
          peerName is! String || peerName.trim().isEmpty || peerName.length > 80 ||
          peerPort is! int || peerPort < 1 || peerPort > 65535) return;
      final previous = _peers[peerId];
      final wasOnline = previous?.online ?? false;
      _peers[peerId] = Peer(id: peerId, name: peerName,
        platform: response['platform'] is String ? response['platform'] as String : 'unknown',
        host: peer.host, port: peerPort, seen: DateTime.now());
      if (previous == null || !wasOnline || previous.name != peerName ||
          previous.host != peer.host || previous.port != peerPort) {
        _savePeers();
        notifyListeners();
      }
      if (!wasOnline) _wakePeer(peerId);
      _retryQueue();
    } catch (_) {
    } finally {
      socket?.destroy();
      await reader?.close();
    }
  }

  void _onDatagram(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    Datagram? datagram;
    while ((datagram = _discovery?.receive()) != null) {
      final data = datagram!;
      try {
        if (data.data.length > 1024 || !isLocalAddress(data.address)) continue;
        final json = jsonDecode(utf8.decode(data.data));
        if (json is! Map<String, dynamic> || json['app'] != 'mochi' || json['v'] != protocolVersion) continue;
        final peerId = json['id'];
        final peerName = json['name'];
        final port = json['port'];
        if (peerId is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(peerId) || peerId == id ||
            peerName is! String || peerName.trim().isEmpty || peerName.length > 80 ||
            port is! int || port < 1 || port > 65535) continue;
        final host = data.address.address;
        final previous = _peers[peerId];
        final wasOnline = previous?.online ?? false;
        _peers[peerId] = Peer(id: peerId, name: peerName,
          platform: json['platform'] is String ? json['platform'] as String : 'unknown',
          host: host, port: port, seen: DateTime.now());
        if (previous == null || previous.name != peerName ||
            previous.host != host || previous.port != port || !wasOnline) {
          _savePeers();
          notifyListeners();
        }
        if (!wasOnline) {
          _wakePeer(peerId);
          _announce(to: data.address, port: data.port);
          _retryQueue();
        }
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
    final address = InternetAddress.tryParse(host.trim());
    if (address == null || !isLocalAddress(address) || address.isLoopback || address.isMulticast) return false;
    if (!manualHosts.contains(address.address)) manualHosts.add(address.address);
    final key = 'manual:' + address.address;
    _peers[key] = Peer(id: key, name: address.address, platform: 'unknown',
      host: address.address, port: transferPort,
      seen: DateTime.fromMillisecondsSinceEpoch(0), manual: true);
    await _prefs?.setStringList('manual_hosts', manualHosts);
    _probeKnownPeers();
    _retryQueue();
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

  Future<bool> forgetPeer(Peer peer) async {
    if (peer.manual) {
      await removeManual(peer);
      return true;
    }
    if (peer.online || outbox.any((item) => item.peerId == peer.id &&
        (item.status == 'waiting' || item.status == 'notified' ||
         item.status == 'approved' || item.status == 'sending'))) return false;
    if (!_peers.containsKey(peer.id)) return false;
    _peers.remove(peer.id);
    favorites.remove(peer.id);
    _peerFailures.remove(peer.id);
    await _savePeers();
    await _prefs?.setStringList('favorites', favorites.toList());
    notifyListeners();
    return true;
  }

  String get saveLocationName => locationNameFor(saveDirectory);

  String locationNameFor(String folder) {
    if (folder.isEmpty) return 'Pobrane / Mochi';
    if (Platform.isAndroid) {
      final path = Uri.tryParse(folder)?.pathSegments.lastOrNull ?? '';
      final segment = Uri.decodeComponent(path).split(':').last;
      return segment.isEmpty ? 'Wybrany folder' : segment.replaceAll('/', ' / ');
    }
    return folder;
  }

  Future<bool> chooseSaveFolder({IncomingRequest? request}) async {
    String? selected;
    if (Platform.isMacOS) {
      selected = await _platform.invokeMethod<String>('pickSaveFolder',
        {'requestSpecific': request != null});
    } else if (Platform.isAndroid) {
      selected = await _platform.invokeMethod<String>('pickSaveFolder');
    } else {
      selected = await getDirectoryPath(confirmButtonText: 'Zapisz tutaj');
    }
    if (selected == null || selected.isEmpty) return false;
    if (request != null) {
      request.saveDirectory = selected;
      request.lastError = '';
      await _save();
    } else {
      saveDirectory = selected;
      await _prefs?.setString('save_directory', selected);
    }
    notifyListeners();
    return true;
  }

  Future<void> resetSaveFolder() async {
    if (Platform.isMacOS) await _platform.invokeMethod<void>('clearSaveFolder');
    saveDirectory = '';
    await _prefs?.remove('save_directory');
    notifyListeners();
  }

  int get _pendingCount => outbox.where((item) =>
    item.status == 'waiting' || item.status == 'notified' || item.status == 'approved' || item.status == 'sending').length;

  Future<void> sendText(Peer peer, String value) => sendTextToPeers([peer], value);

  Future<void> sendTextToPeers(List<Peer> targets, String value) async {
    final bytes = utf8.encode(value);
    if (bytes.isEmpty || bytes.length > maxTextBytes) throw const FormatException('Tekst może mieć maksymalnie 64 KB');
    if (targets.isEmpty) return;
    if (_pendingCount + targets.length > 150) throw StateError('Kolejka jest pełna');
    for (final peer in targets) {
      outbox.insert(0, Outgoing(id: randomId(), peerId: peer.id, peerName: peer.name,
        host: peer.host, port: peer.port, kind: 'text', filename: '', size: bytes.length,
        token: randomId(), created: DateTime.now().millisecondsSinceEpoch, text: value));
    }
    _trimHistory();
    await _save();
    notifyListeners();
    _retryQueue();
  }

  Future<void> sendFiles(Peer peer, List<XFile> files) => sendFilesToPeers([peer], files);

  Future<void> sendFilesToPeers(List<Peer> targets, List<XFile> files) async {
    if (targets.isEmpty || files.isEmpty) return;
    if (_pendingCount + targets.length * files.length > 150) throw StateError('Kolejka jest pełna');
    for (final file in files) {
      final size = await file.length();
      if (size > maxFileBytes) throw const FormatException('Plik jest zbyt duży');
      var path = file.path;
      var staged = false;
      if (Platform.isAndroid || Platform.isMacOS) {
        final base = Platform.isMacOS
          ? await getApplicationSupportDirectory()
          : await getApplicationDocumentsDirectory();
        final directory = Directory(base.path + '/Mochi/outbox');
        await directory.create(recursive: true);
        final key = randomId();
        final temporary = File(directory.path + '/$key.part');
        final target = File(directory.path + '/$key');
        var copied = 0;
        try {
          var cloned = false;
          if (Platform.isMacOS) {
            try {
              cloned = await _platform.invokeMethod<bool>('cloneStageFile',
                {'source': file.path, 'target': temporary.path}) ?? false;
            } catch (_) {}
          }
          if (cloned) {
            copied = await temporary.length();
          } else {
            final output = temporary.openWrite();
            try {
              await output.addStream(file.openRead().map((chunk) {
                copied += chunk.length;
                return chunk;
              }));
            } finally {
              await output.close();
            }
          }
          if (copied != size) throw StateError('Plik zmienił się podczas przygotowania przesyłki');
          await temporary.rename(target.path);
        } catch (_) {
          try {
            await temporary.delete();
          } catch (_) {}
          rethrow;
        }
        path = target.path;
        staged = true;
      }
      for (final peer in targets) {
        outbox.insert(0, Outgoing(id: randomId(), peerId: peer.id, peerName: peer.name,
          host: peer.host, port: peer.port, kind: 'file', filename: safeName(file.name),
          size: size, token: randomId(), created: DateTime.now().millisecondsSinceEpoch,
          path: path, staged: staged));
      }
      await _save();
      notifyListeners();
    }
    _trimHistory();
    _retryQueue();
  }

  Future<void> resend(Outgoing previous) async {
    final peer = _peers[previous.peerId] ?? Peer(id: previous.peerId,
      name: previous.peerName, platform: 'unknown', host: previous.host, port: previous.port,
      seen: DateTime.fromMillisecondsSinceEpoch(0), manual: true);
    if (previous.kind == 'text') {
      await sendText(peer, previous.text);
      return;
    }
    try {
      if (previous.path.isEmpty || await File(previous.path).length() != previous.size) {
        throw StateError('Plik nie jest już dostępny. Wybierz go ponownie.');
      }
    } on FileSystemException {
      throw StateError('Plik nie jest już dostępny. Wybierz go ponownie.');
    }
    await sendFiles(peer, [XFile(previous.path, name: previous.filename)]);
  }

  Future<void> cancel(Outgoing item) async {
    if (item.status == 'sending' || item.status == 'done') return;
    item.status = 'cancelled';
    await _save();
    await _clearStaged(item);
    _notifyCancel(item);
    notifyListeners();
  }

  Future<void> _clearStaged(Outgoing item) async {
    if (!item.staged || item.path.isEmpty) return;
    if (outbox.any((other) => !identical(other, item) && other.staged &&
      other.path == item.path &&
      (other.status == 'waiting' || other.status == 'notified' ||
       other.status == 'approved' || other.status == 'sending' ||
       other.status == 'error'))) return;
    try {
      final file = File(item.path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  void _retryQueue() {
    if (!started) return;
    final now = DateTime.now();
    for (final item in outbox) {
      if (_offering.length >= 3) break;
      if (item.status != 'waiting' && item.status != 'notified') continue;
      final failed = _peerFailures[item.peerId];
      if (failed != null && now.difference(failed).inSeconds < 20) continue;
      final last = _attempts[item.id];
      final delay = item.status == 'notified' ? 90 : 14;
      if (_offering.contains(item.id) || (last != null && now.difference(last).inSeconds < delay)) continue;
      final peer = _peers[item.peerId];
      if (peer != null && !peer.online && !peer.manual) continue;
      _attempts[item.id] = now;
      _offering.add(item.id);
      _offer(item, peer).whenComplete(() {
        _offering.remove(item.id);
        _retryQueue();
      });
    }
    if (_receiving.isNotEmpty) return;
    for (final item in inbox) {
      if (item.status != 'approved') continue;
      final last = _attempts['pull:' + item.id];
      if (last != null && now.difference(last).inSeconds < 14) continue;
      final peer = _peers[item.senderId];
      if (peer != null && !peer.online && !peer.manual) continue;
      if (peer != null && peer.online) {
        item.host = peer.host;
        item.port = peer.port;
      }
      _attempts['pull:' + item.id] = now;
      _receive(item);
      break;
    }
  }

  Future<void> _offer(Outgoing item, Peer? peer) async {
    Socket? socket;
    SocketReader? reader;
    try {
      socket = await Socket.connect(peer?.host ?? item.host, peer?.port ?? item.port,
        timeout: const Duration(seconds: 3));
      reader = SocketReader(socket.timeout(const Duration(seconds: 10)));
      sendJson(socket, {
        'v': protocolVersion, 'op': 'offer', 'request': item.id,
        'senderId': id, 'sender': name, 'platform': Platform.operatingSystem,
        'target': item.peerId.startsWith('manual:') ? '' : item.peerId,
        'port': transferPort, 'token': item.token, 'kind': item.kind,
        'filename': item.filename, 'size': item.size,
      });
      await socket.flush();
      final response = await reader.readJson();
      if (item.status == 'cancelled' || item.status == 'done' || item.status == 'sending') return;
      final status = response['status'];
      if (item.status == 'approved' && status == 'pending') return;
      if (status == 'rejected' || status == 'cancelled') {
        item.status = status as String;
      } else if (status == 'received') {
        item.status = 'done';
      } else if (status == 'pending') {
        item.status = 'notified';
      } else if (status == 'approved') {
        item.status = 'approved';
      } else {
        return;
      }
      _peerFailures.remove(item.peerId);
      item.lastError = '';
      await _save();
      if (item.status == 'done' || item.status == 'rejected' || item.status == 'cancelled') {
        await _clearStaged(item);
      }
      notifyListeners();
    } catch (_) {
      _peerFailures[item.peerId] = DateTime.now();
      if (item.status == 'notified') {
        item.status = 'waiting';
        await _save();
        notifyListeners();
      }
    } finally {
      socket?.destroy();
      await reader?.close();
    }
  }

  Future<void> _handleConnection(Socket socket) async {
    if (!isLocalAddress(socket.remoteAddress)) {
      socket.destroy();
      return;
    }
    if (_connections.length >= 24) {
      socket.destroy();
      return;
    }
    _connections.add(socket);
    SocketReader? reader;
    try {
      reader = SocketReader(socket.timeout(const Duration(minutes: 5)));
      final message = await reader.readJson();
      if (message['v'] != protocolVersion) throw const FormatException('Nieobsługiwana wersja protokołu');
      if (message['op'] == 'offer') {
        await _handleOffer(socket, message);
      } else if (message['op'] == 'pull') {
        await _handlePull(socket, reader, message);
      } else if (message['op'] == 'hello') {
        sendJson(socket, {'v': protocolVersion, 'id': id, 'name': name,
          'platform': Platform.operatingSystem, 'port': transferPort});
        await socket.flush();
      } else if (message['op'] == 'decision') {
        await _handleDecision(socket, message);
      } else if (message['op'] == 'cancel') {
        await _handleCancel(socket, message);
      } else {
        throw const FormatException('Niepoprawna operacja');
      }
    } catch (_) {
      try {
        sendJson(socket, {'ok': false});
        await socket.flush();
      } catch (_) {}
    } finally {
      socket.destroy();
      _connections.remove(socket);
      await reader?.close();
    }
  }

  Future<void> _handleOffer(Socket socket, Map<String, dynamic> data) async {
    final requestId = data['request'];
    final senderId = data['senderId'];
    final sender = data['sender'];
    final target = data['target'];
    final token = data['token'];
    final kind = data['kind'];
    final size = data['size'];
    final port = data['port'];
    if (requestId is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(requestId) ||
        senderId is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(senderId) ||
        senderId == id || sender is! String || sender.trim().isEmpty || sender.length > 80 ||
        target is! String || (target.isNotEmpty && target != id) ||
        token is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(token) ||
        (kind != 'file' && kind != 'text') || size is! int || size < 0 ||
        (kind == 'file' && size > maxFileBytes) ||
        (kind == 'text' && (size == 0 || size > maxTextBytes)) ||
        port is! int || port < 1 || port > 65535) {
      throw const FormatException('Niepoprawne zgłoszenie');
    }
    final filename = kind == 'file' && data['filename'] is String
      ? safeName(data['filename'] as String) : '';
    if (kind == 'file' && filename.isEmpty) throw const FormatException('Brak nazwy pliku');
    final known = _peers[senderId];
    final host = socket.remoteAddress.address;
    final wasOnline = known?.online ?? false;
    _peers[senderId] = Peer(id: senderId, name: sender,
      platform: data['platform'] is String ? data['platform'] as String : known?.platform ?? 'unknown',
      host: host, port: port, seen: DateTime.now());
    if (known == null || !wasOnline || known.name != sender ||
        known.host != host || known.port != port) {
      _savePeers();
      notifyListeners();
    }
    final existing = inbox.where((item) =>
      item.id == requestId && item.senderId == senderId).firstOrNull;
    if (existing != null) {
      if (existing.token != token || existing.size != size || existing.kind != kind) {
        sendJson(socket, {'status': 'rejected'});
        await socket.flush();
        return;
      }
      existing.host = socket.remoteAddress.address;
      existing.port = port;
      sendJson(socket, {'status': existing.status == 'receiving' ? 'approved' : existing.status});
      await socket.flush();
      if (existing.status == 'approved') _retryQueue();
      return;
    }
    if (requests.length >= 120) {
      sendJson(socket, {'status': 'rejected'});
      await socket.flush();
      return;
    }
    final request = IncomingRequest(id: requestId, senderId: senderId, sender: sender,
      host: socket.remoteAddress.address, port: port, token: token, kind: kind,
      filename: filename, size: size, created: DateTime.now().millisecondsSinceEpoch);
    inbox.insert(0, request);
    _trimHistory();
    await _save();
    notifyListeners();
    sendJson(socket, {'status': 'pending'});
    await socket.flush();
    try {
      await onRequest?.call(request);
    } catch (_) {}
  }

  Future<void> _handleDecision(Socket socket, Map<String, dynamic> data) async {
    final requestId = data['request'];
    final token = data['token'];
    final receiver = data['receiver'];
    final status = data['status'];
    final item = outbox.where((candidate) => candidate.id == requestId).firstOrNull;
    if (item == null || item.token != token ||
        (!item.peerId.startsWith('manual:') && item.peerId != receiver) ||
        (item.peerId.startsWith('manual:') && socket.remoteAddress.address != item.host) ||
        (status != 'approved' && status != 'rejected')) {
      sendJson(socket, {'ok': false});
      await socket.flush();
      return;
    }
    if (item.status == 'waiting' || item.status == 'notified' || item.status == 'approved') {
      item.status = status as String;
      await _save();
      if (status == 'rejected') await _clearStaged(item);
      notifyListeners();
    }
    sendJson(socket, {'ok': true});
    await socket.flush();
  }

  Future<void> _handleCancel(Socket socket, Map<String, dynamic> data) async {
    final requestId = data['request'];
    final token = data['token'];
    final senderId = data['senderId'];
    final item = inbox.where((candidate) =>
      candidate.id == requestId && candidate.senderId == senderId).firstOrNull;
    if (item == null || item.token != token) {
      sendJson(socket, {'ok': false});
      await socket.flush();
      return;
    }
    final withdrawn = item.status == 'pending' || item.status == 'approved';
    if (withdrawn) {
      item.status = 'cancelled';
      await _save();
      notifyListeners();
    }
    sendJson(socket, {'ok': true});
    await socket.flush();
    if (withdrawn) {
      try {
        await onWithdrawn?.call(item);
      } catch (_) {}
    }
  }

  Future<void> _notifyDecision(IncomingRequest item, String decision) async {
    Socket? socket;
    SocketReader? reader;
    try {
      socket = await Socket.connect(item.host, item.port, timeout: const Duration(seconds: 3));
      reader = SocketReader(socket.timeout(const Duration(seconds: 5)));
      sendJson(socket, {'v': protocolVersion, 'op': 'decision',
        'request': item.id, 'token': item.token, 'receiver': id, 'status': decision});
      await socket.flush();
      await reader.readJson();
    } catch (_) {
    } finally {
      socket?.destroy();
      await reader?.close();
    }
  }

  Future<void> _notifyCancel(Outgoing item) async {
    Socket? socket;
    SocketReader? reader;
    try {
      final peer = _peers[item.peerId];
      socket = await Socket.connect(peer?.host ?? item.host, peer?.port ?? item.port,
        timeout: const Duration(seconds: 3));
      reader = SocketReader(socket.timeout(const Duration(seconds: 5)));
      sendJson(socket, {'v': protocolVersion, 'op': 'cancel',
        'request': item.id, 'token': item.token, 'senderId': id});
      await socket.flush();
      await reader.readJson();
    } catch (_) {
    } finally {
      socket?.destroy();
      await reader?.close();
    }
  }

  Future<void> _handlePull(Socket socket, SocketReader reader, Map<String, dynamic> data) async {
    final requestId = data['request'];
    final token = data['token'];
    final receiver = data['receiver'];
    if (requestId is! String || token is! String || receiver is! String) {
      throw const FormatException('Niepoprawne pobieranie');
    }
    final item = outbox.where((candidate) => candidate.id == requestId).firstOrNull;
    if (item == null || item.token != token ||
        (!item.peerId.startsWith('manual:') && item.peerId != receiver) ||
        (item.peerId.startsWith('manual:') && socket.remoteAddress.address != item.host) ||
        item.status == 'cancelled' || item.status == 'rejected' || item.status == 'done' ||
        (_sending.isNotEmpty && !_sending.contains(item.id)) || !_sending.add(item.id)) {
      sendJson(socket, {'ok': false});
      await socket.flush();
      return;
    }
    try {
      if (item.kind == 'file') {
        final file = File(item.path);
        if (!await file.exists() || await file.length() != item.size) {
          item.lastError = 'Plik źródłowy został przeniesiony lub zmieniony';
          item.status = 'error';
          await _save();
          notifyListeners();
          sendJson(socket, {'ok': false});
          await socket.flush();
          return;
        }
      }
      item.status = 'sending';
      item.lastError = '';
      activity = 'Wysyłanie do ' + item.peerName + ': ' + (item.kind == 'file' ? item.filename : 'tekst');
      progress = 0;
      await _save();
      notifyListeners();
      try {
        sendJson(socket, {'ok': true, 'size': item.size, 'kind': item.kind, 'filename': item.filename});
        await socket.flush();
        if (item.kind == 'text') {
          socket.add(utf8.encode(item.text));
          await socket.flush();
        } else {
          var sent = 0;
          var lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);
          await socket.addStream(File(item.path).openRead().map((chunk) {
            sent += chunk.length;
            final now = DateTime.now();
            if (sent == item.size || now.difference(lastUpdate).inMilliseconds >= 150) {
              progress = item.size == 0 ? 1 : sent / item.size;
              lastUpdate = now;
              notifyListeners();
            }
            return chunk;
          }));
          await socket.flush();
        }
        final response = await reader.readJson();
        if (response['stored'] != true) throw StateError('Brak potwierdzenia zapisu');
        item.status = 'done';
        await _save();
        await _clearStaged(item);
      } catch (e) {
        item.status = 'waiting';
        item.lastError = '$e';
      } finally {
        activity = null;
        progress = 0;
        await _save();
        notifyListeners();
      }
    } finally {
      _sending.remove(item.id);
    }
  }

  Future<void> accept(IncomingRequest item, bool allow) async {
    if (item.status != 'pending' && item.status != 'approved') return;
    if (!allow) {
      item.status = 'rejected';
      await _save();
      notifyListeners();
      _notifyDecision(item, 'rejected');
      return;
    }
    if (Platform.isAndroid && item.kind == 'file' && item.saveDirectory.isEmpty && saveDirectory.isEmpty) {
      try {
        final granted = await const MethodChannel('dev.mochi/transfer')
            .invokeMethod<bool>('ensureDownloadPermission') ?? false;
        if (!granted) {
          item.lastError = 'Pozwól Mochi zapisywać pliki w folderze Pobrane';
          notifyListeners();
          return;
        }
      } catch (e) {
        item.lastError = 'Nie można uzyskać dostępu do folderu Pobrane: $e';
        notifyListeners();
        return;
      }
    }
    item.saveDirectory = item.saveDirectory.isNotEmpty ? item.saveDirectory : saveDirectory;
    item.status = 'approved';
    item.lastError = '';
    await _save();
    notifyListeners();
    _notifyDecision(item, 'approved');
    _receive(item);
  }

  Future<void> retryReceive(IncomingRequest item) async {
    if (item.status != 'approved') return;
    _attempts.remove('pull:' + item.id);
    await _receive(item);
  }

  Future<void> _receive(IncomingRequest item) async {
    if (!started || item.status != 'approved' || _receiving.isNotEmpty || !_receiving.add(item.id)) return;
    _attempts['pull:' + item.id] = DateTime.now();
    Socket? socket;
    SocketReader? reader;
    File? partial;
    item.status = 'receiving';
    item.lastError = '';
    activity = 'Odbieranie od ' + item.sender + ': ' + (item.kind == 'file' ? item.filename : 'tekst');
    progress = 0;
    await _save();
    notifyListeners();
    try {
      final peer = _peers[item.senderId];
      final host = peer != null && peer.online ? peer.host : item.host;
      final port = peer != null && peer.online ? peer.port : item.port;
      socket = await Socket.connect(host, port, timeout: const Duration(seconds: 4));
      reader = SocketReader(socket.timeout(const Duration(minutes: 5)));
      sendJson(socket, {
        'v': protocolVersion, 'op': 'pull', 'request': item.id,
        'token': item.token, 'receiver': id,
      });
      await socket.flush();
      final reply = await reader.readJson();
      if (reply['ok'] != true || reply['kind'] != item.kind || reply['size'] != item.size ||
          (item.kind == 'file' && reply['filename'] != item.filename)) {
        throw StateError('Nadawca nie udostępnia już tej przesyłki');
      }
      if (item.kind == 'text') {
        item.text = utf8.decode(await reader.readBytes(item.size));
        item.savedPath = '';
      } else {
        final base = Platform.isAndroid
          ? await getApplicationDocumentsDirectory()
          : (await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory());
        final folder = Platform.isAndroid
          ? Directory(base.path + '/Mochi')
          : Directory(item.saveDirectory.isEmpty ? base.path + '/Mochi' : item.saveDirectory);
        await folder.create(recursive: true);
        partial = File(folder.path + '/.' + randomId() + '.part');
        final output = partial.openWrite();
        try {
          var lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);
          await reader.readFile(output, item.size, (received) {
            final now = DateTime.now();
            if (received == item.size || now.difference(lastUpdate).inMilliseconds >= 150) {
              progress = item.size == 0 ? 1 : received / item.size;
              lastUpdate = now;
              notifyListeners();
            }
          });
        } finally {
          await output.close();
        }
        if (Platform.isAndroid) {
          final uri = await const MethodChannel('dev.mochi/transfer').invokeMethod<String>(
            'publishToDownloads', {'source': partial.path, 'name': item.filename,
              'treeUri': item.saveDirectory});
          if (uri == null || uri.isEmpty) throw StateError('Nie zapisano pliku w Pobranych');
          item.savedPath = uri;
          try {
            await partial.delete();
          } catch (_) {}
          partial = null;
        } else {
          final dot = item.filename.lastIndexOf('.');
          final stem = dot > 0 ? item.filename.substring(0, dot) : item.filename;
          final ext = dot > 0 ? item.filename.substring(dot) : '';
          var target = File(folder.path + '/' + item.filename);
          var index = 1;
          while (await target.exists()) {
            target = File(folder.path + '/' + stem + ' ($index)' + ext);
            index++;
          }
          await partial.rename(target.path);
          partial = null;
          item.savedPath = target.path;
        }
      }
      item.status = 'received';
      await _save();
      try {
        sendJson(socket, {'stored': true});
        await socket.flush();
      } catch (_) {}
      try {
        await onReceived?.call(item);
      } catch (_) {}
    } catch (e) {
      item.status = 'approved';
      item.lastError = '$e';
      await _save();
    } finally {
      if (partial != null) {
        try {
          await partial.delete();
        } catch (_) {}
      }
      socket?.destroy();
      await reader?.close();
      _receiving.remove(item.id);
      activity = null;
      progress = 0;
      notifyListeners();
      _retryQueue();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _subscription?.cancel();
    _discovery?.close();
    _server?.close();
    for (final socket in _connections) {
      socket.destroy();
    }
    _connections.clear();
    super.dispose();
  }
}
