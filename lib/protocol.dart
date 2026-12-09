import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const discoveryPort = 45451;
const transferPort = 45452;
const protocolVersion = 2;
const maxHeaderBytes = 8192;
const maxTextBytes = 65536;
const maxFileBytes = 100 * 1024 * 1024 * 1024;

final _random = Random.secure();

bool isLocalAddress(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final bytes = address.rawAddress;
  final a = bytes[0], b = bytes[1];
  return a == 10 || a == 127 || (a == 172 && b >= 16 && b <= 31) ||
    (a == 192 && b == 168) || (a == 169 && b == 254) ||
    (a == 100 && b >= 64 && b <= 127);
}

String randomId() => List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

String safeName(String value) {
  var name = value.split(RegExp(r'[/\\]')).last.replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_').trim();
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty || RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])($|\.)', caseSensitive: false).hasMatch(name)) return 'plik';
  return name.substring(0, min(name.length, 180));
}

String prettySize(int size) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = size.toDouble();
  var index = 0;
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index++;
  }
  return '${value.toStringAsFixed(index == 0 ? 0 : 1)} ${units[index]}';
}

void sendJson(Socket socket, Map<String, Object?> object) => socket.add(utf8.encode('${jsonEncode(object)}\n'));

class SocketReader {
  SocketReader(Stream<List<int>> socket) : _chunks = StreamIterator<List<int>>(socket);

  final StreamIterator<List<int>> _chunks;
  List<int> _buffer = const [];
  int _position = 0;

  Future<bool> _load() async {
    while (_position >= _buffer.length) {
      if (!await _chunks.moveNext()) return false;
      _buffer = _chunks.current;
      _position = 0;
    }
    return true;
  }

  Future<String> readLine() async {
    final bytes = BytesBuilder(copy: false);
    while (await _load()) {
      final end = _buffer.indexOf(10, _position);
      final boundary = end < 0 ? _buffer.length : end;
      bytes.add(_buffer.sublist(_position, boundary));
      _position = end < 0 ? boundary : end + 1;
      if (bytes.length > maxHeaderBytes) throw const FormatException('Za długi nagłówek');
      if (end >= 0) return utf8.decode(bytes.takeBytes());
    }
    throw const FormatException('Połączenie przerwane');
  }

  Future<Map<String, dynamic>> readJson() async {
    final decoded = jsonDecode(await readLine());
    if (decoded is! Map<String, dynamic>) throw const FormatException('Niepoprawny komunikat');
    return decoded;
  }

  Future<Uint8List> readBytes(int size) async {
    final bytes = BytesBuilder(copy: false);
    var remaining = size;
    while (remaining > 0) {
      if (!await _load()) throw const FormatException('Niepełny tekst');
      final length = min(remaining, _buffer.length - _position);
      bytes.add(_buffer.sublist(_position, _position + length));
      _position += length;
      remaining -= length;
    }
    return bytes.takeBytes();
  }

  Future<void> readFile(IOSink output, int size, void Function(int) onProgress) async {
    var remaining = size;
    var buffered = 0;
    while (remaining > 0) {
      if (!await _load()) throw const FormatException('Niepełny plik');
      final length = min(remaining, _buffer.length - _position);
      output.add(_buffer.sublist(_position, _position + length));
      _position += length;
      remaining -= length;
      buffered += length;
      if (buffered >= 4 * 1024 * 1024) {
        await output.flush();
        buffered = 0;
      }
      onProgress(size - remaining);
    }
    await output.flush();
  }

  Future<void> close() => _chunks.cancel();
}
