import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'vpn_bridge.dart';

void main() => runApp(const HuseVpnApp());

class HuseVpnApp extends StatelessWidget {
  const HuseVpnApp({super.key, this.bridge});
  final VpnBridge? bridge;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF0F766E);
    return MaterialApp(
      title: '湘科院小助手',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.light),
        scaffoldBackgroundColor: const Color(0xFFF8FAF9),
        inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
        cardTheme: const CardThemeData(margin: EdgeInsets.zero, elevation: 0),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
        inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
      ),
      home: VpnHomePage(bridge: bridge ?? VpnBridge.platform()),
    );
  }
}

class CredentialStore {
  const CredentialStore([this._storage = const FlutterSecureStorage()]);
  final FlutterSecureStorage _storage;
  static const gatewayKey = 'gateway';
  static const usernameKey = 'username';
  static const passwordKey = 'password';
  static const rememberKey = 'remember';

  Future<Map<String, String>> read() async {
    try {
      final values = await Future.wait([
        _storage.read(key: gatewayKey),
        _storage.read(key: usernameKey),
        _storage.read(key: passwordKey),
        _storage.read(key: rememberKey),
      ]);
      return {
        if (values[0]?.isNotEmpty == true) gatewayKey: values[0]!,
        if (values[1]?.isNotEmpty == true) usernameKey: values[1]!,
        if (values[2]?.isNotEmpty == true) passwordKey: values[2]!,
        rememberKey: values[3] ?? 'false',
      };
    } catch (_) {
      return const {};
    }
  }

  Future<void> save({required String gateway, required String username, required String password}) async {
    try {
      await _storage.write(key: gatewayKey, value: gateway.trim());
      await _storage.write(key: usernameKey, value: username.trim());
      await _storage.write(key: passwordKey, value: password);
      await _storage.write(key: rememberKey, value: 'true');
    } catch (_) {}
  }

  Future<void> clear() async {
    try {
      await Future.wait([
        _storage.delete(key: gatewayKey),
        _storage.delete(key: usernameKey),
        _storage.delete(key: passwordKey),
        _storage.delete(key: rememberKey),
      ]);
    } catch (_) {}
  }
}

class VpnHomePage extends StatefulWidget {
  const VpnHomePage({super.key, required this.bridge, this.credentials = const CredentialStore()});
  final VpnBridge bridge;
  final CredentialStore credentials;

  @override
  State<VpnHomePage> createState() => _VpnHomePageState();
}

class _VpnHomePageState extends State<VpnHomePage> with SingleTickerProviderStateMixin {
  final _gateway = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  final _logs = <String>[];
  Timer? _timer;
  DateTime? _connectedAt;
  VpnSnapshot _snapshot = const VpnSnapshot(status: VpnStatus.disconnected);
  bool _remember = true;
  bool _busy = false;
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    _loadCredentials();
  }

  Future<void> _loadCredentials() async {
    final values = await widget.credentials.read();
    if (!mounted) return;
    setState(() {
      _gateway.text = values[CredentialStore.gatewayKey] ?? '';
      _username.text = values[CredentialStore.usernameKey] ?? '';
      _password.text = values[CredentialStore.passwordKey] ?? '';
      _remember = values[CredentialStore.rememberKey] != 'false';
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _gateway.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  String get _statusLabel => switch (_snapshot.status) {
        VpnStatus.disconnected => '未连接',
        VpnStatus.connecting => '连接中',
        VpnStatus.connected => '已连接',
        VpnStatus.failed => '连接失败',
      };

  Color _statusColor(BuildContext context) => switch (_snapshot.status) {
        VpnStatus.connected => const Color(0xFF0F766E),
        VpnStatus.connecting => const Color(0xFF14B8A6),
        VpnStatus.failed => Theme.of(context).colorScheme.error,
        VpnStatus.disconnected => Theme.of(context).colorScheme.outline,
      };

  void _addLog(String message) {
    final safe = redactForLog(message);
    if (!mounted) return;
    setState(() {
      _logs.insert(0, '${_timeNow()}  $safe');
      if (_logs.length > 40) _logs.removeLast();
    });
  }

  String _timeNow() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
  }

  Future<void> _toggleConnection() async {
    if (_busy) return;
    if (_snapshot.status == VpnStatus.connected || _snapshot.status == VpnStatus.connecting) {
      await _disconnect();
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _snapshot = const VpnSnapshot(status: VpnStatus.connecting, event: 'prepare');
    });
    _addLog('正在准备安全隧道');
    try {
      await widget.bridge.prepare();
      final result = await widget.bridge.connect(
        gateway: _gateway.text.trim(),
        username: _username.text.trim(),
        password: _password.text,
      );
      if (!mounted) return;
      setState(() {
        _snapshot = result.status == VpnStatus.disconnected
            ? result.copyWith(status: VpnStatus.connecting)
            : result;
        _connectedAt = result.status == VpnStatus.connected ? DateTime.now() : null;
        _busy = false;
      });
      _startTimerIfNeeded();
      if (_remember) {
        unawaited(widget.credentials.save(gateway: _gateway.text, username: _username.text, password: _password.text));
      }
      _addLog(result.status == VpnStatus.failed ? '连接失败 · ${result.errorCode ?? 'unknown'}' : '隧道已启动');
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _snapshot = const VpnSnapshot(status: VpnStatus.failed, errorCode: 'bridge_error');
        _busy = false;
      });
      _addLog('连接失败 · bridge_error');
    }
  }

  void _startTimerIfNeeded() {
    _timer?.cancel();
    if (_connectedAt == null) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _disconnect() async {
    setState(() => _busy = true);
    try {
      await widget.bridge.disconnect();
    } catch (_) {
      // Keep local UI state usable even if the native endpoint is unavailable.
    }
    _timer?.cancel();
    if (!mounted) return;
      setState(() {
        _busy = false;
        _connectedAt = null;
        _snapshot = const VpnSnapshot(status: VpnStatus.disconnected);
      });
      _addLog('已断开隧道');
  }

  String _durationText() {
    if (_connectedAt == null) return '00:00:00';
    final elapsed = DateTime.now().difference(_connectedAt!);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(elapsed.inHours)}:${two(elapsed.inMinutes % 60)}:${two(elapsed.inSeconds % 60)}';
  }

  Future<void> _clearCredentials() async {
    await widget.credentials.clear();
    if (!mounted) return;
    setState(() {
      _gateway.clear();
      _username.clear();
      _password.clear();
      _remember = false;
    });
    _addLog('已清除本机凭据');
  }

  void _showDiagnostics() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .58,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const Expanded(child: Text('脱敏诊断', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
                  IconButton(
                    tooltip: '复制脱敏日志',
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: _logs.join('\n')));
                      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制脱敏日志')));
                    },
                    icon: const Icon(Icons.copy_all_rounded),
                  ),
                ]),
                Text('仅包含状态、耗时与错误码，不会包含密码或票据。', style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 12),
                Expanded(
                  child: _logs.isEmpty
                      ? const Center(child: Text('暂无事件记录'))
                      : ListView.separated(
                          itemCount: _logs.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, index) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Text(_logs[index], style: const TextStyle(fontFamily: 'monospace')),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showSettings() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Align(alignment: Alignment.centerLeft, child: Text('设置', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
            const SizedBox(height: 8),
            ListTile(leading: const Icon(Icons.delete_outline), title: const Text('清除本机凭据'), onTap: () { Navigator.pop(context); _clearCredentials(); }),
            ListTile(leading: const Icon(Icons.code), title: const Text('查看 GitHub 仓库'), subtitle: const Text('github.com/huse-vpn/huse-vpn'), onTap: () => Navigator.pop(context)),
            ListTile(leading: const Icon(Icons.info_outline), title: const Text('关于湘科院小助手'), subtitle: const Text('husevpn · com.huse.vpn')),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(context);
    return Scaffold(
      appBar: AppBar(
        title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('湘科院小助手'), Text('husevpn', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w400))]),
        actions: [IconButton(tooltip: '脱敏诊断', onPressed: _showDiagnostics, icon: const Icon(Icons.receipt_long_outlined)), IconButton(tooltip: '设置', onPressed: _showSettings, icon: const Icon(Icons.tune_rounded))],
      ),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: LayoutBuilder(builder: (context, constraints) {
            final horizontal = constraints.maxWidth > 680 ? (constraints.maxWidth - 640) / 2 : 20.0;
            return ListView(
              padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 32),
              children: [
                Center(child: _StatusBadge(label: _statusLabel, color: color)),
                const SizedBox(height: 16),
                Center(child: _ConnectOrb(status: _snapshot.status, color: color, busy: _busy, onTap: _toggleConnection)),
                const SizedBox(height: 12),
                Center(child: Text(_durationText(), style: Theme.of(context).textTheme.titleMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]))),
                const SizedBox(height: 20),
                Row(children: [
                  Expanded(child: _MetricCard(icon: Icons.lan_outlined, label: '虚拟 IP', value: _snapshot.virtualIp.isEmpty ? '—' : _snapshot.virtualIp)),
                  const SizedBox(width: 12),
                  Expanded(child: _MetricCard(icon: Icons.alt_route_rounded, label: '校内路由', value: '${_snapshot.routeCount} 条')),
                ]),
                const SizedBox(height: 20),
                _AccountCard(
                  gateway: _gateway,
                  username: _username,
                  password: _password,
                  remember: _remember,
                  obscure: _obscure,
                  onRememberChanged: (value) => setState(() => _remember = value),
                  onObscureChanged: () => setState(() => _obscure = !_obscure),
                ),
              ],
            );
          }),
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color});
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: color.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      );
}

class _ConnectOrb extends StatelessWidget {
  const _ConnectOrb({required this.status, required this.color, required this.busy, required this.onTap});
  final VpnStatus status;
  final Color color;
  final bool busy;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final active = status == VpnStatus.connected || status == VpnStatus.connecting;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 550),
      curve: Curves.easeOutCubic,
      width: active ? 188 : 176,
      height: active ? 188 : 176,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: .10),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: active ? .28 : .12),
            blurRadius: active ? 36 : 20,
            spreadRadius: active ? 8 : 2,
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Material(
          color: color,
          shape: const CircleBorder(),
          child: InkWell(
            key: const Key('connect-button'),
            customBorder: const CircleBorder(),
            onTap: busy ? null : onTap,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(active ? Icons.power_settings_new_rounded : Icons.vpn_key_rounded, size: 42, color: Colors.white),
                  const SizedBox(height: 8),
                  Text(active ? '断开连接' : '一键连接', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(icon, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 2),
                    Text(value, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.gateway, required this.username, required this.password, required this.remember, required this.obscure, required this.onRememberChanged, required this.onObscureChanged});
  final TextEditingController gateway;
  final TextEditingController username;
  final TextEditingController password;
  final bool remember;
  final bool obscure;
  final ValueChanged<bool> onRememberChanged;
  final VoidCallback onObscureChanged;
  @override
  Widget build(BuildContext context) => Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('校园账号', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 14),
        TextFormField(controller: gateway, decoration: const InputDecoration(labelText: '网关地址', hintText: '例如 10.0.0.1:443', prefixIcon: Icon(Icons.dns_outlined)), validator: (value) => value == null || !RegExp(r'^.+:\d{1,5}$').hasMatch(value.trim()) ? '请输入主机:端口' : null),
        const SizedBox(height: 12),
        TextFormField(controller: username, decoration: const InputDecoration(labelText: '校园账号', prefixIcon: Icon(Icons.person_outline)), validator: (value) => value == null || value.trim().isEmpty ? '请输入校园账号' : null),
        const SizedBox(height: 12),
        TextFormField(controller: password, obscureText: obscure, decoration: InputDecoration(labelText: '密码', prefixIcon: const Icon(Icons.lock_outline), suffixIcon: IconButton(onPressed: onObscureChanged, icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined))), validator: (value) => value == null || value.isEmpty ? '请输入密码' : null),
        const SizedBox(height: 4),
        Row(children: [Expanded(child: CheckboxListTile(contentPadding: EdgeInsets.zero, value: remember, onChanged: (value) => onRememberChanged(value ?? false), title: const Text('记住账号'), controlAffinity: ListTileControlAffinity.leading)), const Text('密码始终加密保存', style: TextStyle(fontSize: 12))]),
        ]),
      ),
    );
}
