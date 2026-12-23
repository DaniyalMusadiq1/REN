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
  bool gatewayOnline = false;
  List<Map<String, dynamic>> pairedDevices = [];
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
          await _refreshPairingCode();
          await _loadDevices();
          await _heartbeat();
          timer = Timer.periodic(const Duration(seconds: 5), (_) {
            _heartbeat();
            _processQueue();
            _loadDevices();
          });
        } else if (gatewayId != null && gatewayId!.isNotEmpty) {
          timer = Timer.periodic(const Duration(seconds: 8), (_) {
            _loadMessages();
            _checkGateway();
          });
          await _loadMessages();
          await _checkGateway();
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
        timer = Timer.periodic(const Duration(seconds: 5), (_) {
          _heartbeat();
          _processQueue();
          _loadDevices();
        });
        await _loadDevices();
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

  Future<void> _refreshPairingCode() async {
    if (api.token == null) return;
    final p = await api.call('POST', '/v1/pairings');
    if (mounted) setState(() => pairingCode = p['code'] as String?);
  }

  Future<void> _loadDevices() async {
    if (api.token == null || mode != 'Gateway') return;
    try {
      final x = await api.call('GET', '/v1/devices');
      if (mounted) {
        setState(
          () => pairedDevices = List<Map<String, dynamic>>.from(
            x['devices'] ?? [],
          ),
        );
      }
    } catch (_) {}
  }

  Future<void> _heartbeat() async {
    if (api.token == null || mode != 'Gateway') return;
    try {
      await api.call('POST', '/v1/gateway/heartbeat', data: {});
      if (mounted) setState(() => status = 'Gateway online');
    } catch (_) {
      if (mounted) setState(() => status = 'Backend unavailable');
    }
  }

  Future<void> _checkGateway() async {
    if (api.token == null || gatewayId == null) return;
    try {
      final x = await api.call('GET', '/v1/gateways/$gatewayId/status');
      if (mounted) setState(() => gatewayOnline = x['online'] == true);
    } catch (_) {
      if (mounted) setState(() => gatewayOnline = false);
    }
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
        title: const Text('Connect your other phone'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'On your other phone, open REN and choose Use another phone’s SIM, then scan this code.',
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
        title: const Text('Connect to your SIM phone'),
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
      if (mounted &&
          mode == 'Remote' &&
          info.startsWith('Remote device registered')) {
        await _notice(
          'One last step',
          'Now scan the QR code shown on your SIM phone.',
          true,
        );
      }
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
      title: const Text('REN'),
      actions: [
        IconButton(
          onPressed: _refresh,
          icon: const Icon(Icons.refresh),
          tooltip: 'Refresh status',
        ),
      ],
    ),
    body: api.token == null ? _setupView() : _homeView(),
  );

  Future<void> _refresh() async {
    await _health();
    if (api.token == null) return;
    if (mode == 'Gateway') {
      await _heartbeat();
      await _loadDevices();
      await _processQueue();
    } else {
      await _checkGateway();
      await _loadMessages();
    }
  }

  Widget _statusCard(
    String title,
    String detail,
    bool online,
    IconData icon,
  ) => Card(
    elevation: 0,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: online
                ? const Color(0xffe3f7ef)
                : const Color(0xfffff2df),
            child: Icon(
              icon,
              color: online ? const Color(0xff168a64) : const Color(0xffb36b00),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                Text(detail, style: const TextStyle(color: Colors.blueGrey)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: online ? const Color(0xffe3f7ef) : const Color(0xfffff2df),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              online ? 'Online' : 'Offline',
              style: TextStyle(
                color: online
                    ? const Color(0xff168a64)
                    : const Color(0xffa65e00),
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _roleChoice(
    String value,
    IconData icon,
    String title,
    String detail,
  ) => Card(
    elevation: 0,
    color: mode == value ? const Color(0xffedf1ff) : Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: BorderSide(
        color: mode == value
            ? const Color(0xff4967e8)
            : const Color(0xffe2e6f0),
        width: mode == value ? 1.5 : 1,
      ),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => setState(() => mode = value),
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: mode == value
                  ? const Color(0xffdce5ff)
                  : const Color(0xfff1f3f8),
              child: Icon(icon, color: const Color(0xff4967e8)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    detail,
                    style: const TextStyle(
                      color: Colors.blueGrey,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              mode == value ? Icons.check_circle : Icons.circle_outlined,
              color: mode == value ? const Color(0xff4967e8) : Colors.blueGrey,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _setupView() => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      Container(
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xff182657), Color(0xff3c56b8)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(24),
        ),
        child: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.cell_tower_rounded, color: Color(0xffb9c8ff), size: 30),
            SizedBox(height: 14),
            Text(
              'Your messages, together',
              style: TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.bold,
              ),
            ),
            SizedBox(height: 6),
            Text(
              'Read and send texts from your other phone.',
              style: TextStyle(color: Colors.white70),
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      _statusCard(
        'REN service',
        status,
        status == 'Backend online',
        Icons.cloud_done_outlined,
      ),
      const SizedBox(height: 14),
      const Text(
        'What would you like to do?',
        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
      ),
      const SizedBox(height: 9),
      _roleChoice(
        'Gateway',
        Icons.sim_card_rounded,
        'This phone has the SIM',
        'Receive texts here and share this SIM with your other phone.',
      ),
      const SizedBox(height: 9),
      _roleChoice(
        'Remote',
        Icons.phone_android_rounded,
        'Use another phone’s SIM',
        'Read and send texts here using the SIM in your other phone.',
      ),
      const SizedBox(height: 12),
      Text(
        mode == 'Gateway'
            ? 'You’re setting up the phone with the SIM card.'
            : 'You’re setting up the phone you want to use for texting.',
        style: const TextStyle(color: Colors.blueGrey),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: email,
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        decoration: const InputDecoration(
          labelText: 'Your email',
          prefixIcon: Icon(Icons.mail_outline),
        ),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: password,
        obscureText: true,
        decoration: const InputDecoration(
          labelText: 'Password',
          helperText: 'Use the same email and password on both phones.',
          prefixIcon: Icon(Icons.lock_outline),
        ),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: deviceName,
        decoration: const InputDecoration(
          labelText: 'Give this phone a name',
          prefixIcon: Icon(Icons.phone_android),
        ),
      ),
      const SizedBox(height: 14),
      FilledButton(
        onPressed: busy ? null : _register,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 15),
        ),
        child: busy
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : Text(mode == 'Gateway' ? 'Set up this phone' : 'Continue'),
      ),
      if (mode == 'Remote') ...[
        const SizedBox(height: 14),
        const Center(child: Text('Already have a gateway code?')),
        TextField(
          controller: pairCode,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
            labelText: 'Code from your SIM phone',
            prefixIcon: Icon(Icons.key),
          ),
        ),
        FilledButton.tonal(
          onPressed: busy ? null : _pair,
          child: const Text('Pair with code'),
        ),
        OutlinedButton.icon(
          onPressed: _scanPairingQr,
          icon: const Icon(Icons.qr_code_scanner),
          label: const Text('Scan QR code'),
        ),
      ],
      const SizedBox(height: 12),
      Text(
        info,
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.blueGrey),
      ),
    ],
  );

  Widget _homeView() => RefreshIndicator(
    onRefresh: _refresh,
    child: ListView(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
      children: [
        Text(
          mode == 'Gateway' ? 'SIM phone' : 'Messages',
          style: Theme.of(
            context,
          ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 4),
        Text(
          mode == 'Gateway'
              ? 'This phone is ready to receive and send texts.'
              : 'Texts from your SIM phone appear here.',
          style: const TextStyle(color: Colors.blueGrey),
        ),
        const SizedBox(height: 14),
        if (mode == 'Gateway') ...[
          _statusCard(
            'SIM Gateway',
            status,
            status == 'Gateway online',
            Icons.sim_card,
          ),
          Card(
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Connect your other phone',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
                  ),
                  const SizedBox(height: 5),
                  const Text(
                    'On your other phone, choose Use another phone’s SIM and scan this code.',
                    style: TextStyle(color: Colors.blueGrey),
                  ),
                  const SizedBox(height: 10),
                  if (pairingCode != null)
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        color: Colors.white,
                        child: QrImageView(
                          data: 'RENPAIR:$pairingCode',
                          size: 190,
                          backgroundColor: Colors.white,
                        ),
                      ),
                    ),
                  if (pairingCode != null)
                    Center(
                      child: SelectableText(
                        pairingCode!,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          letterSpacing: 3,
                          fontSize: 18,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _showPairingQr,
                    icon: const Icon(Icons.fullscreen),
                    label: const Text('Make QR code bigger'),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      await _run(_refreshPairingCode);
                    },
                    icon: const Icon(Icons.refresh),
                    label: const Text('Create new code'),
                  ),
                ],
              ),
            ),
          ),
          Card(
            elevation: 0,
            child: ExpansionTile(
              title: Text(
                'Other phones (${pairedDevices.length})',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              leading: const Icon(Icons.devices),
              children: pairedDevices.isEmpty
                  ? [const ListTile(title: Text('No remote phones paired yet'))]
                  : pairedDevices
                        .map(
                          (d) => ListTile(
                            leading: const Icon(Icons.phone_android),
                            title: Text('${d['name'] ?? 'Remote phone'}'),
                            subtitle: Text(
                              'Last active ${d['last_seen_at'] ?? 'unknown'}',
                            ),
                          ),
                        )
                        .toList(),
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.tonal(
            onPressed: _processQueue,
            child: const Text('Check for new messages'),
          ),
        ],
        if (mode == 'Remote') ...[
          _statusCard(
            'Your SIM phone',
            gatewayId == null
                ? 'Pair a gateway to connect'
                : gatewayOnline
                ? 'Connected and reachable'
                : 'No recent gateway heartbeat',
            gatewayOnline,
            Icons.cell_tower,
          ),
          if (gatewayId == null)
            Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    const Text('Connect to the phone that has your SIM card.'),
                    TextField(
                      controller: pairCode,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'Code from your SIM phone',
                      ),
                    ),
                    FilledButton.tonal(
                      onPressed: _pair,
                      child: const Text('Pair'),
                    ),
                    TextButton.icon(
                      onPressed: _scanPairingQr,
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Scan QR code from SIM phone'),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.all(15),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Write a message',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: to,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'To',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                    ),
                    const SizedBox(height: 9),
                    TextField(
                      controller: body,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Your message',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 9),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: busy ? null : _send,
                        icon: const Icon(Icons.send_rounded),
                        label: const Text('Send message'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Messages',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _loadMessages,
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Refresh',
                ),
              ],
            ),
            if (messages.isEmpty)
              Card(
                elevation: 0,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 26),
                  child: Column(
                    children: [
                      Icon(
                        Icons.forum_outlined,
                        size: 34,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(height: 8),
                      const Text('No messages yet'),
                      const Text(
                        'Texts to your SIM phone will appear here.',
                        style: TextStyle(color: Colors.blueGrey),
                      ),
                    ],
                  ),
                ),
              )
            else
              ..._conversationTiles(),
          ],
        ],
        const SizedBox(height: 14),
        Card(
          elevation: 0,
          color: const Color(0xffeef1f8),
          child: const Padding(
            padding: EdgeInsets.all(13),
            child: Text(
              'Keep REN open on the phone with your SIM so messages can sync and send.',
              style: TextStyle(fontSize: 12, color: Colors.blueGrey),
            ),
          ),
        ),
      ],
    ),
  );

  List<Widget> _conversationTiles() {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final message in messages) {
      final sender = '${message['from_number'] ?? 'Unknown'}';
      groups.putIfAbsent(sender, () => <Map<String, dynamic>>[]).add(message);
    }
    return groups.entries.map((entry) {
      final latest = entry.value.first;
      return Card(
        elevation: 0,
        child: ExpansionTile(
          leading: CircleAvatar(
            child: Text(entry.key.isEmpty ? '?' : entry.key[0]),
          ),
          title: Text(
            entry.key,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            '${latest['body'] ?? ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Text(
            '${entry.value.length}',
            style: const TextStyle(color: Colors.blueGrey),
          ),
          children: entry.value.reversed
              .map(
                (message) => Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(14, 4, 40, 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xffedf1ff),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${message['body'] ?? ''}'),
                        const SizedBox(height: 4),
                        Text(
                          '${message['received_at'] ?? ''}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.blueGrey,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
              .toList(),
        ),
      );
    }).toList();
  }
}
