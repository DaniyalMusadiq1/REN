import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const RenApp());

class RenApi {
  static const base = String.fromEnvironment(
    'REN_API_BASE',
    defaultValue: 'https://rnn.clarinzarcm.com/api',
  );
  String? token;
  Future<Map<String, dynamic>> call(
    String method,
    String path, {
    Map<String, dynamic>? data,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client
          .openUrl(method, Uri.parse('$base$path'))
          .timeout(const Duration(seconds: 10));
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      if (token != null) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (data != null) req.write(jsonEncode(data));
      final res = await req.close().timeout(const Duration(seconds: 12));
      final text = await res.transform(utf8.decoder).join();
      final parsed = text.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(text) as Map<String, dynamic>;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception(
          parsed['message'] ?? parsed['error'] ?? 'HTTP ${res.statusCode}',
        );
      }
      return parsed;
    } finally {
      client.close(force: true);
    }
  }
}

class RenApp extends StatelessWidget {
  const RenApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'REN Remote SIM',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff4967e8)),
      useMaterial3: true,
      scaffoldBackgroundColor: const Color(0xfff5f6fa),
    ),
    home: const Dashboard(),
  );
}

class Dashboard extends StatefulWidget {
  const Dashboard({super.key});
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  static const platform = MethodChannel('com.ren.remote/sms');
  final api = RenApi();
  final email = TextEditingController();
  final password = TextEditingController();
  final deviceName = TextEditingController(text: 'REN phone');
  final pairCode = TextEditingController();
  final to = TextEditingController();
  final body = TextEditingController();
  String mode = 'Gateway',
      status = 'Checking backend…',
      info = 'Register a device to start.';
  String? deviceId, gatewayId;
  bool busy = false;
  List<Map<String, dynamic>> messages = [];
  Timer? timer;
  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    await _health();
    try {
      final saved = await platform.invokeMapMethod<String, dynamic>(
        'getBackendConfig',
      );
      if (saved?['configured'] == true) {
        api.token = saved?['deviceToken'] as String?;
        mode = saved?['role'] == 'gateway' ? 'Gateway' : 'Remote';
        gatewayId = saved?['gatewayId'] as String?;
        if (mode == 'Gateway') {
          timer = Timer.periodic(
            const Duration(seconds: 5),
            (_) => _processQueue(),
          );
        } else if (gatewayId != null && gatewayId!.isNotEmpty) {
          timer = Timer.periodic(
            const Duration(seconds: 8),
            (_) => _loadMessages(),
          );
          await _loadMessages();
        }
        if (mounted) setState(() => info = 'Signed in on this device.');
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    timer?.cancel();
    email.dispose();
    password.dispose();
    deviceName.dispose();
    pairCode.dispose();
    to.dispose();
    body.dispose();
    super.dispose();
  }

  Future<void> _health() async {
    try {
      final x = await api.call('GET', '/health');
      if (mounted) {
        setState(
          () => status = x['ok'] == true
              ? 'Backend online'
              : 'Backend unavailable',
        );
      }
    } catch (_) {
      if (mounted) setState(() => status = 'Backend unavailable');
    }
  }

  Future<void> _register() async {
    await _run(() async {
      final role = mode == 'Gateway' ? 'gateway' : 'remote';
      final d = await api.call(
        'POST',
        '/v1/register',
        data: {
          'email': email.text.trim(),
          'password': password.text,
          'deviceName': deviceName.text.trim(),
          'role': role,
        },
      );
      api.token = d['accessToken'];
      deviceId = d['deviceId'];
      await platform.invokeMethod('configureBackend', {
        'baseUrl': RenApi.base,
        'deviceToken': api.token,
        'role': role,
      });
      if (role == 'gateway') {
        await _permissions();
        final p = await api.call('POST', '/v1/pairings');
        setState(
          () => info =
              'Gateway registered. Pair code: ${p['code']} (expires in 5 minutes).',
        );
        timer?.cancel();
        timer = Timer.periodic(
          const Duration(seconds: 5),
          (_) => _processQueue(),
        );
      } else {
        setState(
          () => info =
              'Remote device registered. Enter the gateway pairing code below.',
        );
      }
    });
  }

  Future<void> _permissions() async {
    final res = await platform.invokeMethod<String>('requestSmsPermission');
    setState(() => info = res ?? 'Permission flow completed.');
  }

  Future<void> _pair() async {
    await _run(() async {
      final x = await api.call(
        'POST',
        '/v1/pairings/claim',
        data: {'code': pairCode.text.trim()},
      );
      gatewayId = x['gatewayId'];
      await platform.invokeMethod('configureBackend', {
        'baseUrl': RenApi.base,
        'deviceToken': api.token,
        'role': 'remote',
        'gatewayId': gatewayId,
      });
      setState(() => info = 'Paired to gateway. SMS permission authorized.');
      await _loadMessages();
      timer?.cancel();
      timer = Timer.periodic(
        const Duration(seconds: 8),
        (_) => _loadMessages(),
      );
    });
  }

  Future<void> _loadMessages() async {
    if (api.token == null || gatewayId == null) return;
    try {
      final x = await api.call('GET', '/v1/sms/messages?gatewayId=$gatewayId');
      if (mounted) {
        setState(
          () => messages = List<Map<String, dynamic>>.from(x['messages'] ?? []),
        );
      }
    } catch (e) {
      if (mounted) setState(() => status = 'Gateway/API unavailable');
    }
  }

  Future<void> _processQueue() async {
    try {
      final x = await platform.invokeMethod<Map>('processQueuedSms');
      if (x?['processed'] == true && mounted) {
        setState(() => info = 'Outgoing SMS ${x?['status']}');
      }
    } catch (_) {}
  }

  Future<void> _send() async {
    await _run(() async {
      if (gatewayId == null) throw Exception('Pair with a gateway first');
      await api.call(
        'POST',
        '/v1/sms/requests',
        data: {'gatewayId': gatewayId, 'to': to.text.trim(), 'body': body.text},
      );
      body.clear();
      setState(() => info = 'SMS request queued for gateway.');
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => info = 'Error: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('REN · Remote SIM'),
      actions: [
        IconButton(onPressed: _health, icon: const Icon(Icons.refresh)),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Card(
          color: const Color(0xff17244d),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mode == 'Gateway' ? 'SIM Gateway' : 'Remote Phone',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(status, style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 12),
                DropdownButton<String>(
                  value: mode,
                  dropdownColor: const Color(0xff17244d),
                  style: const TextStyle(color: Colors.white),
                  items: const [
                    DropdownMenuItem(
                      value: 'Gateway',
                      child: Text('SIM Gateway'),
                    ),
                    DropdownMenuItem(
                      value: 'Remote',
                      child: Text('Remote Phone'),
                    ),
                  ],
                  onChanged: (v) => setState(() => mode = v!),
                ),
              ],
            ),
          ),
        ),
        TextField(
          controller: email,
          decoration: const InputDecoration(
            labelText: 'REN email',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: password,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Password (12+ characters)',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: deviceName,
          decoration: const InputDecoration(
            labelText: 'Device name',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        FilledButton(
          onPressed: busy ? null : _register,
          child: Text(
            busy ? 'Please wait…' : 'Register this ${mode.toLowerCase()}',
          ),
        ),
        if (mode == 'Remote') ...[
          const SizedBox(height: 10),
          TextField(
            controller: pairCode,
            decoration: const InputDecoration(
              labelText: 'Gateway pairing code',
              border: OutlineInputBorder(),
            ),
          ),
          FilledButton.tonal(
            onPressed: busy ? null : _pair,
            child: const Text('Pair with gateway'),
          ),
        ],
        const SizedBox(height: 12),
        Text(info),
        if (mode == 'Gateway')
          FilledButton.tonal(
            onPressed: _processQueue,
            child: const Text('Check queued SMS requests'),
          ),
        if (mode == 'Remote') ...[
          const SizedBox(height: 14),
          TextField(
            controller: to,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Recipient number',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: body,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Message',
              border: OutlineInputBorder(),
            ),
          ),
          FilledButton.icon(
            onPressed: busy ? null : _send,
            icon: const Icon(Icons.send),
            label: const Text('Send through gateway'),
          ),
          const SizedBox(height: 10),
          Text(
            'Inbox (${messages.length})',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          ...messages.map(
            (m) => Card(
              child: ListTile(
                title: Text('${m['from_number'] ?? 'Unknown'}'),
                subtitle: Text('${m['body'] ?? ''}\n${m['received_at'] ?? ''}'),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        const Text(
          'SMS sync requires this app to remain available on the gateway. Carrier delivery receipts and background recovery vary by Android version and device.',
          style: TextStyle(fontSize: 12, color: Colors.blueGrey),
        ),
      ],
    ),
  );
}
