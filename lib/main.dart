import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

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
    for (var attempt = 0; ; attempt++) {
      try {
        return await _once(method, path, data: data);
      } on SocketException catch (_) {
        if (method != 'GET' || attempt >= 2) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      } on TimeoutException catch (_) {
        if (method != 'GET' || attempt >= 2) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
  }

  Future<Map<String, dynamic>> _once(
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
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
          borderSide: BorderSide(color: Color(0xffdce1ee)),
        ),
      ),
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
  String? pairingCode;
  bool busy = false;
  List<Map<String, dynamic>> messages = [];
  Timer? timer;
  Timer? sendTimer;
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
    sendTimer?.cancel();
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
        pairingCode = p['code'] as String?;
        setState(
          () => info =
              'Gateway registered. Pair code: ${p['code']} (expires in 5 minutes).',
        );
        timer?.cancel();
        timer = Timer.periodic(
          const Duration(seconds: 5),
          (_) => _processQueue(),
        );
        await _showPairingQr();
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

  Future<void> _showPairingQr() async {
    final code = pairingCode;
    if (code == null) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Text('Pair your remote phone'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'On Phone B, choose Remote and scan this one-time code.',
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
              ),
              child: QrImageView(
                data: 'RENPAIR:$code',
                size: 210,
                backgroundColor: Colors.white,
              ),
            ),
            const SizedBox(height: 12),
            SelectableText(
              code,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                letterSpacing: 3,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Text(
              'Expires in 5 minutes',
              style: TextStyle(color: Colors.blueGrey),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _scanPairingQr() async {
    String? scanned;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Text('Scan gateway QR code'),
        content: SizedBox(
          width: 300,
          height: 340,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: MobileScanner(
              onDetect: (capture) {
                if (scanned != null || capture.barcodes.isEmpty) return;
                final value = capture.barcodes.first.rawValue;
                if (value != null && value.startsWith('RENPAIR:')) {
                  scanned = value.substring(8);
                  Navigator.of(dialogContext).pop();
                }
              },
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (scanned != null && mounted) {
      pairCode.text = scanned!;
      await _pair();
    }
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
        setState(
          () => info = 'SMS handed to Android. Waiting for carrier result…',
        );
      }
    } catch (_) {}
  }

  Future<void> _send() async {
    await _run(() async {
      if (gatewayId == null) throw Exception('Pair with a gateway first');
      final request = await api.call(
        'POST',
        '/v1/sms/requests',
        data: {'gatewayId': gatewayId, 'to': to.text.trim(), 'body': body.text},
      );
      body.clear();
      setState(() => info = 'Request queued. Waiting for Phone A…');
      sendTimer?.cancel();
      sendTimer = Timer.periodic(
        const Duration(seconds: 4),
        (_) => _checkRequest(request['id'] as String),
      );
    });
  }

  Future<void> _checkRequest(String id) async {
    try {
      final x = await api.call('GET', '/v1/sms/requests/$id');
      final request = x['request'] as Map<String, dynamic>;
      final state = request['status'] as String? ?? 'queued';
      if (!mounted) return;
      if (state == 'submitted' || state == 'delivered' || state == 'failed') {
        sendTimer?.cancel();
        final message = state == 'delivered'
            ? 'Delivered to recipient.'
            : state == 'submitted'
            ? 'Accepted by Android/carrier. Delivery confirmation unavailable.'
            : 'Could not send: ${request['error'] ?? 'Android SMS error'}';
        setState(() => info = message);
        await _notice(
          state == 'failed' ? 'SMS failed' : 'SMS $state',
          message,
          state != 'failed',
        );
      }
    } catch (_) {
      /* transient status polling is retried on the next timer tick */
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) await _notice('Done', info, true);
    } catch (e) {
      if (mounted) {
        setState(() => info = 'Error: $e');
        await _notice(
          'Could not complete',
          e.toString().replaceFirst('Exception: ', ''),
          false,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _notice(String title, String message, bool success) =>
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
          icon: Icon(
            success ? Icons.check_circle_outline : Icons.error_outline,
            size: 38,
            color: success
                ? const Color(0xff168a64)
                : Theme.of(context).colorScheme.error,
          ),
          title: Text(title),
          content: Text(message),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );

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
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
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
                Row(
                  children: [
                    Icon(
                      status == 'Backend online'
                          ? Icons.check_circle
                          : Icons.circle,
                      size: 15,
                      color: status == 'Backend online'
                          ? const Color(0xff6ee7b7)
                          : const Color(0xffffbd59),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        status,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const SizedBox(height: 12),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'Gateway',
                      label: Text('Gateway'),
                      icon: Icon(Icons.sim_card),
                    ),
                    ButtonSegment(
                      value: 'Remote',
                      label: Text('Remote'),
                      icon: Icon(Icons.phone_android),
                    ),
                  ],
                  selected: {mode},
                  onSelectionChanged: (v) => setState(() => mode = v.first),
                  style: const ButtonStyle(
                    foregroundColor: WidgetStatePropertyAll(Colors.white),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Device setup',
          style: Theme.of(
            context,
          ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        const Text(
          'Use the same REN account on both phones, then pair with a short lived code.',
          style: TextStyle(color: Colors.blueGrey),
        ),
        const SizedBox(height: 14),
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
          child: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Text('Register this ${mode.toLowerCase()}'),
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
          OutlinedButton.icon(
            onPressed: _scanPairingQr,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Scan gateway QR code'),
          ),
        ],
        const SizedBox(height: 12),
        Card(
          elevation: 0,
          child: Padding(
            padding: const EdgeInsets.all(13),
            child: Row(
              children: [
                Icon(
                  info.startsWith('Error:')
                      ? Icons.error_outline
                      : Icons.info_outline,
                  color: info.startsWith('Error:')
                      ? Theme.of(context).colorScheme.error
                      : Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 9),
                Expanded(child: Text(info)),
              ],
            ),
          ),
        ),
        if (mode == 'Gateway')
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (pairingCode != null)
                OutlinedButton.icon(
                  onPressed: _showPairingQr,
                  icon: const Icon(Icons.qr_code_2),
                  label: const Text('Show pairing QR code'),
                ),
              FilledButton.tonal(
                onPressed: _processQueue,
                child: const Text('Check queued SMS requests'),
              ),
            ],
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
          Row(
            children: [
              Expanded(
                child: Text(
                  'SMS inbox',
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                onPressed: _loadMessages,
                tooltip: 'Refresh inbox',
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (messages.isEmpty)
            Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 25,
                  horizontal: 18,
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.mark_email_unread_outlined,
                      size: 34,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(height: 8),
                    const Text('No messages yet'),
                    const Text(
                      'New gateway messages will appear here.',
                      style: TextStyle(color: Colors.blueGrey),
                    ),
                  ],
                ),
              ),
            )
          else
            ...messages.map(
              (m) => Card(
                child: ListTile(
                  title: Text('${m['from_number'] ?? 'Unknown'}'),
                  subtitle: Text(
                    '${m['body'] ?? ''}\n${m['received_at'] ?? ''}',
                  ),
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
