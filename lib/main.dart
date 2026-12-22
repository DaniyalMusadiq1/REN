import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:io';
import 'dart:convert';

void main() => runApp(const RenApp());

class RenApp extends StatelessWidget {
  const RenApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'REN Remote SIM', debugShowCheckedModeBanner: false,
    theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff4967e8), brightness: Brightness.light), useMaterial3: true, scaffoldBackgroundColor: const Color(0xfff5f6fa)),
    home: const Dashboard(),
  );
}

class Dashboard extends StatefulWidget { const Dashboard({super.key}); @override State<Dashboard> createState() => _DashboardState(); }
class _DashboardState extends State<Dashboard> {
  static const channel = MethodChannel('com.ren.remote/sms');
  static const apiBase = String.fromEnvironment('REN_API_BASE', defaultValue: 'https://rnn.clarinzarcm.com/api');
  String mode = 'Gateway'; String status = 'Checking backend…'; String smsInfo = 'SMS access has not been requested.';
  @override void initState() { super.initState(); checkBackend(); }
  Future<void> checkBackend() async {
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
      final request = await client.getUrl(Uri.parse('$apiBase/health'));
      final response = await request.close().timeout(const Duration(seconds: 8));
      final body = await response.transform(utf8.decoder).join(); client.close();
      final payload = jsonDecode(body);
      if (mounted) setState(() => status = response.statusCode == 200 && payload is Map && payload['ok'] == true ? 'Backend online · SMS gateway not connected' : 'Backend unavailable');
    } catch (_) { if (mounted) setState(() => status = 'Backend unavailable'); }
  }
  Future<void> requestSms() async {
    try { final result = await channel.invokeMethod<String>('requestSmsPermission'); setState(() => smsInfo = result ?? 'Permission flow completed.'); }
    on PlatformException catch (e) { setState(() => smsInfo = e.message ?? 'Unable to request SMS permission.'); }
    on MissingPluginException { setState(() => smsInfo = 'Native Android SMS support is unavailable on this platform.'); }
  }
  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Row(children: [Icon(Icons.cell_tower_rounded, color: Color(0xff4967e8)), SizedBox(width: 9), Text('REN')]), actions: [IconButton(onPressed: () {}, icon: const Icon(Icons.settings_outlined))]),
    body: ListView(padding: const EdgeInsets.fromLTRB(18, 10, 18, 24), children: [
      Text('Remote SIM', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 5), Text('Securely connect your devices', style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.blueGrey)),
      const SizedBox(height: 20),
      Card(color: const Color(0xff17244d), child: Padding(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [const Icon(Icons.shield_outlined, color: Colors.white70), const SizedBox(width: 8), const Text('DEVICE MODE', style: TextStyle(color: Colors.white70, letterSpacing: 1.1)), const Spacer(), DropdownButton<String>(value: mode, dropdownColor: const Color(0xff17244d), style: const TextStyle(color: Colors.white), underline: const SizedBox(), items: const [DropdownMenuItem(value: 'Gateway', child: Text('Gateway')), DropdownMenuItem(value: 'Remote', child: Text('Remote'))], onChanged: (v) => setState(() => mode = v!))]),
        const SizedBox(height: 10), Text(mode == 'Gateway' ? 'Your SIM stays on this phone' : 'Connect to an authorized gateway', style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600)),
        const SizedBox(height: 16), Row(children: [const Icon(Icons.circle, size: 10, color: Color(0xffffbd59)), const SizedBox(width: 8), Expanded(child: Text(status, style: const TextStyle(color: Colors.white70)))]),
      ]))),
      const SizedBox(height: 14),
      Row(children: [Expanded(child: _tile(Icons.sim_card_outlined, 'SIM status', 'Check on device')), const SizedBox(width: 12), Expanded(child: _tile(Icons.devices_outlined, 'Devices', 'No devices paired'))]),
      const SizedBox(height: 18),
      Card(child: Padding(padding: const EdgeInsets.all(18), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('Get started', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)), const SizedBox(height: 8), const Text('Enable SMS access on the SIM Gateway, then pair a remote phone using a secure code.'), const SizedBox(height: 12), FilledButton.icon(onPressed: requestSms, icon: const Icon(Icons.sms_outlined), label: const Text('Enable SMS access')), const SizedBox(height: 4), Text(smsInfo, style: Theme.of(context).textTheme.bodySmall)]))),
      const SizedBox(height: 10),
      Card(child: ListTile(leading: const CircleAvatar(child: Icon(Icons.mark_email_unread_outlined)), title: const Text('SMS inbox'), subtitle: const Text('Messages appear after a gateway is paired'), trailing: const Icon(Icons.chevron_right), onTap: () {})),
      Card(child: ListTile(leading: const CircleAvatar(child: Icon(Icons.call_outlined)), title: const Text('Calling'), subtitle: const Text('Carrier forwarding or compatible VoIP required'), trailing: const Icon(Icons.info_outline), onTap: () {})),
      const SizedBox(height: 12), const Text('REN cannot bypass carrier or Android restrictions. Calls require a supported carrier routing setup.', textAlign: TextAlign.center, style: TextStyle(color: Colors.blueGrey, fontSize: 12)),
    ]),
  );
  Widget _tile(IconData icon, String title, String value) => Card(child: Padding(padding: const EdgeInsets.all(15), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(icon, color: const Color(0xff4967e8)), const SizedBox(height: 12), Text(title, style: const TextStyle(fontWeight: FontWeight.w600)), const SizedBox(height: 4), Text(value, style: const TextStyle(color: Colors.blueGrey, fontSize: 12))])));
}
