class Peer {
  const Peer({required this.id, required this.name, required this.platform, required this.host, required this.port, required this.seen, this.manual = false});
  final String id, name, platform, host;
  final int port;
  final DateTime seen;
  final bool manual;

  bool get online => !manual && DateTime.now().difference(seen).inSeconds < 15;

  Map<String, Object> toJson() => {
    'id': id, 'name': name, 'platform': platform, 'host': host,
    'port': port, 'seen': seen.millisecondsSinceEpoch,
  };

  factory Peer.fromJson(Map<String, dynamic> data) => Peer(
    id: data['id'] as String, name: data['name'] as String,
    platform: data['platform'] as String, host: data['host'] as String,
    port: data['port'] as int,
    seen: DateTime.fromMillisecondsSinceEpoch(data['seen'] as int),
  );
}

class Outgoing {
  Outgoing({required this.id, required this.peerId, required this.peerName, required this.host,
    required this.port, required this.kind, required this.filename, required this.size,
    required this.token, required this.created, this.text = '', this.path = '',
    this.staged = false, this.status = 'waiting', this.lastError = ''});

  final String id, peerId, peerName, host, kind, filename, token, text, path;
  final int port, size, created;
  final bool staged;
  String status, lastError;

  Map<String, Object> toJson() => {
    'id': id, 'peerId': peerId, 'peerName': peerName, 'host': host,
    'port': port, 'kind': kind, 'filename': filename, 'size': size,
    'token': token, 'created': created, 'text': text, 'path': path,
    'staged': staged, 'status': status, 'lastError': lastError,
  };

  factory Outgoing.fromJson(Map<String, dynamic> data) => Outgoing(
    id: data['id'] as String, peerId: data['peerId'] as String,
    peerName: data['peerName'] as String, host: data['host'] as String,
    port: data['port'] as int, kind: data['kind'] as String,
    filename: data['filename'] as String, size: data['size'] as int,
    token: data['token'] as String, created: data['created'] as int,
    text: data['text'] as String? ?? '', path: data['path'] as String? ?? '',
    staged: data['staged'] == true, status: data['status'] as String? ?? 'waiting',
    lastError: data['lastError'] as String? ?? '',
  );
}

class IncomingRequest {
  IncomingRequest({required this.id, required this.senderId, required this.sender,
    required this.host, required this.port, required this.token, required this.kind,
    required this.filename, required this.size, required this.created,
    this.status = 'pending', this.text = '', this.savedPath = '', this.lastError = '', this.saveDirectory = ''});

  final String id, senderId, sender, token, kind, filename;
  String host, status, text, savedPath, lastError, saveDirectory;
  int port;
  final int size, created;

  Map<String, Object> toJson() => {
    'id': id, 'senderId': senderId, 'sender': sender, 'host': host,
    'port': port, 'token': token, 'kind': kind, 'filename': filename,
    'size': size, 'created': created, 'status': status,
    'text': text, 'savedPath': savedPath, 'lastError': lastError, 'saveDirectory': saveDirectory,
  };

  factory IncomingRequest.fromJson(Map<String, dynamic> data) => IncomingRequest(
    id: data['id'] as String, senderId: data['senderId'] as String,
    sender: data['sender'] as String, host: data['host'] as String,
    port: data['port'] as int, token: data['token'] as String,
    kind: data['kind'] as String, filename: data['filename'] as String,
    size: data['size'] as int, created: data['created'] as int,
    status: data['status'] as String? ?? 'pending',
    text: data['text'] as String? ?? '', savedPath: data['savedPath'] as String? ?? '',
    lastError: data['lastError'] as String? ?? '',
    saveDirectory: data['saveDirectory'] as String? ?? '',
  );
}
