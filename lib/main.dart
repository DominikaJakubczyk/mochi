import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';

import 'history_panel.dart';
import 'mochi_service.dart';
import 'protocol.dart';

const lavender = Color(0xFF8470D8);
const ink = Color(0xFF453A5E);
const background = Color(0xFFFFF9FD);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MochiApp());
}

class MochiApp extends StatelessWidget {
  const MochiApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Mochi',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: lavender, surface: background),
      scaffoldBackgroundColor: background,
      fontFamily: Platform.isWindows ? 'Segoe UI' : null,
      cardTheme: const CardThemeData(color: Colors.white, elevation: 0, margin: EdgeInsets.zero),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(0, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)))),
      inputDecorationTheme: InputDecorationTheme(border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)), contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12)),
    ),
    home: const MochiHome(),
  );
}

class MochiHome extends StatefulWidget {
  const MochiHome({super.key});

  @override
  State<MochiHome> createState() => _MochiHomeState();
}

class _MochiHomeState extends State<MochiHome> {
  final service = MochiService();
  final notifications = FlutterLocalNotificationsPlugin();
  bool notificationReady = false;

  @override
  void initState() {
    super.initState();
    service.addListener(_rebuild);
    service.onRequest = _notify;
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      await notifications.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          macOS: DarwinInitializationSettings(),
          linux: LinuxInitializationSettings(defaultActionName: 'Otwórz Mochi'),
          windows: WindowsInitializationSettings(appName: 'Mochi', appUserModelId: 'Dominika.Mochi.Transfer', guid: 'b6fae2d4-8f21-4312-a1a2-fae063896bb9'),
        ),
      );
      notificationReady = true;
      if (Platform.isAndroid) {
        await notifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      } else if (Platform.isMacOS) {
        await notifications.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, badge: true, sound: true);
      }
    } catch (_) {}
    if (Platform.isAndroid) {
      try {
        final required = await const MethodChannel('dev.mochi/transfer').invokeMethod<bool>('needsLocalNetworkPermission') ?? false;
        if (required && !(await Permission.accessLocalNetwork.request()).isGranted) {
          service.error = 'Mochi potrzebuje dostępu do sieci lokalnej. Nadaj uprawnienie w ustawieniach Androida.';
          _rebuild();
          return;
        }
      } catch (e) {
        service.error = 'Nie można sprawdzić uprawnień sieci lokalnej: $e';
        _rebuild();
        return;
      }
    }
    await service.start();
  }

  Future<void> _notify(IncomingRequest request) async {
    if (!notificationReady) return;
    try {
      await notifications.show(
        id: int.parse(request.id.substring(0, 7), radix: 16),
        title: '${request.sender} chce coś wysłać',
        body: request.kind == 'file' ? '${request.filename} • ${prettySize(request.size)}' : 'Wiadomość tekstowa',
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails('incoming', 'Przychodzące przesyłki', channelDescription: 'Prośby o odebranie plików i tekstu', importance: Importance.high, priority: Priority.high),
          macOS: DarwinNotificationDetails(),
          linux: LinuxNotificationDetails(),
          windows: WindowsNotificationDetails(),
        ),
      );
    } catch (_) {}
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _message(String value) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value), behavior: SnackBarBehavior.floating));
  }

  Future<void> _chooseFiles(Peer peer) async {
    try {
      final files = await openFiles();
      if (files.isEmpty) return;
      await service.sendFiles(peer, files);
      _message('Dodano do kolejki ${files.length} plików');
    } catch (e) {
      _message('$e');
    }
  }

  Future<void> _sendText(Peer peer) async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Tekst dla ${peer.name}'),
        content: SizedBox(width: 440, child: TextField(controller: controller, autofocus: true, minLines: 3, maxLines: 9, maxLength: 16000, decoration: const InputDecoration(hintText: 'Wpisz lub wklej tekst...'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Wyślij')),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.trim().isEmpty) return;
    try {
      await service.sendText(peer, value);
      _message('Wiadomość zapisana w kolejce');
    } catch (e) {
      _message('$e');
    }
  }

  Future<void> _rename() async {
    final controller = TextEditingController(text: service.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Nazwa urządzenia'),
        content: TextField(controller: controller, autofocus: true, maxLength: 80, decoration: const InputDecoration(labelText: 'Widoczna dla innych')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Zapisz')),
        ],
      ),
    );
    controller.dispose();
    if (name != null) await service.rename(name);
  }

  Future<void> _manual() async {
    final controller = TextEditingController();
    final address = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Dodaj urządzenie ręcznie'),
        content: SizedBox(width: 360, child: TextField(controller: controller, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Adres IP', hintText: '192.168.1.20'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Dodaj')),
        ],
      ),
    );
    controller.dispose();
    if (address != null && !await service.addManual(address)) _message('Podaj poprawny adres IPv4');
  }

  Widget _panel({required Widget child}) => Container(
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(color: Colors.white.withValues(alpha: .93), borderRadius: BorderRadius.circular(24), border: Border.all(color: const Color(0xFFEFE6F6))),
    child: child,
  );

  Widget _device(Peer peer) {
    final favorite = service.favorites.contains(peer.id);
    final icon = switch (peer.platform) {
      'android' => Icons.smartphone_rounded,
      'windows' => Icons.desktop_windows_rounded,
      'macos' => Icons.laptop_mac_rounded,
      'linux' => Icons.computer_rounded,
      _ => Icons.devices_rounded,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _panel(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFFF2ECFF), borderRadius: BorderRadius.circular(16)), child: Icon(icon, size: 25, color: lavender)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(peer.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: ink), overflow: TextOverflow.ellipsis), Text(peer.host + (peer.online ? '  ·  Online' : peer.manual ? '  ·  Ręcznie dodany' : '  ·  Offline'), style: TextStyle(color: peer.online ? const Color(0xFF46986B) : Colors.black45, fontSize: 12))])),
            IconButton(tooltip: favorite ? 'Usuń z ulubionych' : 'Dodaj do ulubionych', onPressed: () => service.toggleFavorite(peer), icon: Icon(favorite ? Icons.star_rounded : Icons.star_border_rounded, color: favorite ? const Color(0xFFFFB33C) : Colors.black38)),
            if (peer.manual) IconButton(tooltip: 'Usuń urządzenie', onPressed: () => service.removeManual(peer), icon: const Icon(Icons.close_rounded, size: 20)),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: FilledButton.icon(onPressed: () => _chooseFiles(peer), icon: const Icon(Icons.file_upload_outlined, size: 19), label: const Text('Pliki'))),
            const SizedBox(width: 10),
            Expanded(child: OutlinedButton.icon(onPressed: () => _sendText(peer), icon: const Icon(Icons.content_copy_rounded, size: 18), label: const Text('Tekst'), style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))))),
          ]),
        ],
      )),
    );
  }

  Future<void> _answer(IncomingRequest request, bool accept) async {
    await service.accept(request, accept);
    if (request.status != 'pending' && notificationReady) {
      try {
        await notifications.cancel(id: int.parse(request.id.substring(0, 7), radix: 16));
      } catch (_) {}
    }
  }

  Widget _pending(IncomingRequest request) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: const Color(0xFFFFF2DF), border: Border.all(color: const Color(0xFFFFD397)), borderRadius: BorderRadius.circular(22)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${request.sender} wysyła ${request.kind == 'file' ? 'plik' : 'tekst'}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: ink)),
        const SizedBox(height: 4),
        Text(request.kind == 'file' ? '${request.filename} • ${prettySize(request.size)}' : 'Tekst • ${prettySize(request.size)}', maxLines: 3, overflow: TextOverflow.ellipsis),
        if (request.lastError.isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(request.lastError, style: const TextStyle(color: Colors.deepOrange))),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: FilledButton.icon(onPressed: () => _answer(request, true), icon: const Icon(Icons.check_rounded), label: const Text('Akceptuj'))),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton(onPressed: () => _answer(request, false), child: const Text('Odrzuć'))),
        ]),
      ]),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 750;
    final devices = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Expanded(child: Text('Urządzenia w pobliżu', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: ink))),
        IconButton(onPressed: service.refresh, tooltip: 'Odśwież', icon: const Icon(Icons.refresh_rounded)),
        IconButton(onPressed: _manual, tooltip: 'Dodaj IP', icon: const Icon(Icons.add_circle_outline_rounded)),
      ]),
      const SizedBox(height: 8),
      if (service.peers.isEmpty) _panel(child: const Padding(
        padding: EdgeInsets.symmetric(vertical: 22),
        child: Center(child: Column(children: [Icon(Icons.wifi_tethering_rounded, color: lavender, size: 38), SizedBox(height: 8), Text('Szukam innych Mochi...', style: TextStyle(fontWeight: FontWeight.w700)), SizedBox(height: 6), Text('Uruchom aplikację na urządzeniu w tej samej sieci Wi-Fi.', textAlign: TextAlign.center, style: TextStyle(color: Colors.black54))])),
      )),
      ...service.peers.map(_device),
      const Padding(padding: EdgeInsets.only(top: 5), child: Text('Urządzenie offline? Przesyłka poczeka w kolejce do uruchomienia Mochi.', style: TextStyle(color: Color(0xFF857895), fontSize: 12))),
    ]);
    final details = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (service.requests.isNotEmpty) ...[
        const Text('Do odebrania', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: ink)),
        const SizedBox(height: 12),
        ...service.requests.map(_pending),
        const SizedBox(height: 16),
      ],
      _panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Twoje Mochi', style: TextStyle(color: ink, fontWeight: FontWeight.w800, fontSize: 19)),
        const SizedBox(height: 8),
        Row(children: [const Icon(Icons.devices_rounded, color: lavender), const SizedBox(width: 10), Expanded(child: Text(service.name.isEmpty ? 'Uruchamianie...' : service.name, style: const TextStyle(fontWeight: FontWeight.w600))), IconButton(tooltip: 'Zmień nazwę', onPressed: _rename, icon: const Icon(Icons.edit_rounded, size: 20))]),
        const SizedBox(height: 8),
        Row(children: [Icon(Icons.circle, size: 10, color: service.started ? const Color(0xFF65BA88) : Colors.redAccent), const SizedBox(width: 8), Text(service.started ? 'Widoczne w sieci lokalnej' : 'Niedostępne')]),
        if (service.error != null) ...[
          Padding(padding: const EdgeInsets.only(top: 10), child: Text(service.error!, style: const TextStyle(color: Colors.red))),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: _initialize, icon: const Icon(Icons.refresh), label: const Text('Spróbuj ponownie')),
        ],
      ])),
      if (service.activity != null) ...[
        const SizedBox(height: 14),
        _panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(service.activity!, maxLines: 2, overflow: TextOverflow.ellipsis), const SizedBox(height: 12), LinearProgressIndicator(value: service.progress, borderRadius: BorderRadius.circular(8))])),
      ],
      const SizedBox(height: 22),
      HistoryPanel(service: service, onMessage: _message),
    ]);
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFFFFF0FA), Color(0xFFF6F2FF), background])),
        child: SafeArea(child: Center(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1120),
          child: ListView(padding: EdgeInsets.symmetric(horizontal: wide ? 28 : 18, vertical: 20), children: [
            Row(children: [ClipRRect(borderRadius: BorderRadius.circular(22), child: Image.asset('assets/mochi.png', width: wide ? 90 : 68, height: wide ? 90 : 68, cacheWidth: ((wide ? 90 : 68) * MediaQuery.devicePixelRatioOf(context)).round())), const SizedBox(width: 16), const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('Mochi', style: TextStyle(color: ink, fontSize: 35, fontWeight: FontWeight.w900, letterSpacing: -.7)), Text('Małe przesyłki, wielka radość ♡', style: TextStyle(color: Color(0xFF857895)))]))]),
            const SizedBox(height: 28),
            if (wide) Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(flex: 6, child: devices), const SizedBox(width: 22), Expanded(flex: 5, child: details)]) else ...[devices, const SizedBox(height: 22), details],
            const SizedBox(height: 40),
            const Center(child: Text('Mochi • Przesyłanie bez chmury • Ta sama sieć', style: TextStyle(color: Color(0xFF9C90A8), fontSize: 12))),
          ]),
        ))),
      ),
    );
  }

  @override
  void dispose() {
    service.removeListener(_rebuild);
    service.dispose();
    super.dispose();
  }
}
