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
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFF8FAF9),
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
        cardTheme: const CardThemeData(margin: EdgeInsets.zero, elevation: 0),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ),
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
      ),
      home: VpnHomePage(bridge: bridge ?? VpnBridge.platform()),
    );
  }
}

class CredentialStore {
  const CredentialStore([this._storage = const FlutterSecureStorage()]);
  final FlutterSecureStorage _storage;
  static const usernameKey = 'username';
  static const passwordKey = 'password';
  static const rememberKey = 'remember';

  Future<Map<String, String>> read() async {
    // Delete the obsolete setting on upgrade; never read or write its value.
    try {
      await _storage.delete(key: 'gateway');
    } catch (_) {}
    if (await _storage.read(key: rememberKey) != 'true') return const {};
    return {
      usernameKey: await _storage.read(key: usernameKey) ?? '',
      passwordKey: await _storage.read(key: passwordKey) ?? '',
      rememberKey: 'true',
    };
  }

  Future<void> save({
    required String username,
    required String password,
  }) async {
    await _storage.write(key: usernameKey, value: username);
    await _storage.write(key: passwordKey, value: password);
    await _storage.write(key: rememberKey, value: 'true');
  }

  Future<void> clear() async {
    await Future.wait([
      _storage.delete(key: rememberKey),
      _storage.delete(key: usernameKey),
      _storage.delete(key: passwordKey),
    ]);
  }
}

class VpnHomePage extends StatefulWidget {
  const VpnHomePage({
    super.key,
    required this.bridge,
    this.credentials = const CredentialStore(),
  });
  final VpnBridge bridge;
  final CredentialStore credentials;

  @override
  State<VpnHomePage> createState() => _VpnHomePageState();
}

class _VpnHomePageState extends State<VpnHomePage> with WidgetsBindingObserver {
  static const _repository = 'https://github.com/One-HuaJi/husevpn';
  static const _idle = VpnSnapshot(status: VpnStatus.disconnected);
  static const _starting = VpnSnapshot(status: VpnStatus.connecting);
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  VpnSnapshot _snapshot = _idle;
  Timer? _poll, _deadline, _ticker;
  Duration _elapsedAtStart = Duration.zero;
  int _session = 0;
  Object? _currentRead;
  bool _busy = false;
  bool _remember = false;
  bool _obscure = true;
  bool _edited = false;
  ({String username, String password})? _submitted;
  Future<void> _storageWrites = Future.value();

  bool get _connected => _snapshot.status == VpnStatus.connected;
  bool get _active => _connected || _snapshot.status == VpnStatus.connecting;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadCredentials();
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _sync(refresh: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _resetSession();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _resetSession() {
    _session++;
    _currentRead = null;
    _submitted = null;
    _stopTimers();
  }

  void _stopTimers() {
    _poll?.cancel();
    _deadline?.cancel();
    _ticker?.cancel();
    _poll = _deadline = _ticker = null;
    _elapsedAtStart = Duration.zero;
  }

  Future<void> _sync({bool refresh = false}) async {
    // A foreground refresh supersedes any read started before suspension.
    if (_currentRead != null && !refresh) return;
    final session = _session;
    final request = _currentRead = Object();
    VpnSnapshot next;
    try {
      next = await widget.bridge.status();
    } catch (error) {
      next = VpnSnapshot.fromError(error);
    }
    if (!mounted || session != _session || request != _currentRead) return;
    _currentRead = null;
    if (!_busy) _apply(next);
  }

  void _apply(VpnSnapshot next) {
    if (next.status == VpnStatus.connected && !next.hasValidIp) {
      next = _starting;
    }
    final changed = next.status != _snapshot.status;
    if (changed) _stopTimers();
    setState(() => _snapshot = next);
    if (!_active) {
      _submitted = null;
      return;
    }
    // Never restart the deadline on intermediate stages.
    if (_poll != null) return;
    final interval = _connected
        ? const Duration(seconds: 3)
        : const Duration(milliseconds: 300);
    _poll = Timer.periodic(interval, (_) => _sync());
    if (!_connected) {
      _deadline = Timer(
        const Duration(seconds: 60),
        () => _disconnect(timeout: true),
      );
      return;
    }
    final now = DateTime.now();
    final since = next.connectedSince;
    _elapsedAtStart = since != null && !since.isAfter(now)
        ? now.difference(since)
        : Duration.zero;
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
    final submitted = _submitted;
    _submitted = null;
    if (_remember && submitted != null) {
      final store = widget.credentials;
      _writeCredentials(
        () => store.save(
          username: submitted.username,
          password: submitted.password,
        ),
      );
    }
  }

  Future<void> _toggleConnection() async {
    if (_busy) return;
    if (_active) return _disconnect();
    if (!(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    _resetSession();
    final session = _session;
    final input = (username: _username.text.trim(), password: _password.text);
    _submitted = input;
    setState(() {
      _busy = true;
      _obscure = true;
      _snapshot = _starting;
    });
    VpnSnapshot next;
    try {
      await widget.bridge.prepare();
      if (!mounted || session != _session) return;
      next = await widget.bridge.connect(
        username: input.username,
        password: input.password,
      );
    } catch (error) {
      next = VpnSnapshot.fromError(error);
    }
    if (!mounted || session != _session) return;
    // Discard any status read started while the VPN permission dialog closed.
    _currentRead = null;
    _busy = false;
    _apply(next);
  }

  Future<void> _disconnect({bool timeout = false}) async {
    _resetSession();
    final session = _session;
    setState(() {
      _busy = true;
      _snapshot = timeout ? VpnSnapshot.failure('timeout') : _idle;
    });
    try {
      await widget.bridge.disconnect();
    } catch (_) {
      if (mounted && session == _session) _notify('无法确认断开，请检查系统 VPN 状态');
    }
    if (!mounted || session != _session) return;
    _currentRead = null;
    setState(() => _busy = false);
  }

  Future<void> _loadCredentials() async {
    try {
      final values = await widget.credentials.read();
      if (!mounted ||
          _edited ||
          values[CredentialStore.rememberKey] != 'true') {
        return;
      }
      setState(() {
        _username.text = values[CredentialStore.usernameKey] ?? '';
        _password.text = values[CredentialStore.passwordKey] ?? '';
        _remember = true;
      });
    } catch (_) {
      // Storage may be unavailable. Manual login still works.
    }
  }

  // A clear requested during a slow save must run after the last write.
  void _writeCredentials(Future<void> Function() action) {
    _storageWrites = _storageWrites.then((_) => action()).catchError((
      Object _,
    ) {
      if (mounted) _notify('无法更新已保存的账号和密码');
    });
  }

  void _setRemember(bool remember) {
    _edited = true;
    setState(() => _remember = remember);
    if (!remember) _writeCredentials(widget.credentials.clear);
  }

  void _notify(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _copyRepository() async {
    try {
      await Clipboard.setData(const ClipboardData(text: _repository));
      if (mounted) _notify('已复制 GitHub 地址');
    } catch (_) {
      if (mounted) _notify('复制失败，请重试');
    }
  }

  void _showSettings() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('设置', style: Theme.of(context).textTheme.titleLarge),
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: const Text('清除已保存的账号和密码'),
                onTap: () {
                  Navigator.pop(context);
                  _submitted = null;
                  _username.clear();
                  _password.clear();
                  _setRemember(false);
                },
              ),
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('复制 GitHub 地址'),
                subtitle: const Text(_repository),
                onTap: () {
                  Navigator.pop(context);
                  _copyRepository();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _durationText() {
    final elapsed = _elapsedAtStart + Duration(seconds: _ticker!.tick);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(elapsed.inHours)}:${two(elapsed.inMinutes % 60)}:${two(elapsed.inSeconds % 60)}';
  }

  Widget _statusCard(BuildContext context, {required bool compact}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (label, icon, color) = switch (_snapshot.status) {
      VpnStatus.disconnected => (
        '未连接',
        Icons.shield_outlined,
        colors.onSurfaceVariant,
      ),
      VpnStatus.connecting => (
        _snapshot.event == 'cli_starting' ? '正在启动' : '连接中',
        Icons.sync_rounded,
        colors.primary,
      ),
      VpnStatus.connected => (
        '已连接',
        Icons.verified_user_outlined,
        colors.primary,
      ),
      VpnStatus.failed => ('连接失败', Icons.error_outline, colors.error),
    };
    return Card(
      color: color.withValues(alpha: .09),
      child: Padding(
        padding: EdgeInsets.all(compact ? 12 : 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 28),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: color,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            if (_snapshot.status == VpnStatus.failed) ...[
              const SizedBox(height: 8),
              Text(
                _snapshot.errorMessage ?? '请检查网络后重试',
                style: TextStyle(color: color),
              ),
            ],
            if (_connected) ...[
              SizedBox(height: compact ? 8 : 14),
              Wrap(
                spacing: compact ? 12 : 20,
                runSpacing: compact ? 4 : 6,
                children: [
                  Text('虚拟 IP  ${_snapshot.virtualIp}'),
                  Text('校内路由  ${_snapshot.routeCount} 条'),
                  Text(
                    '连接时长  ${_durationText()}',
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              if (_snapshot.event == 'heartbeat_error')
                const Text('网络不稳定，正在重试'),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final desktop =
        platform == TargetPlatform.windows || platform == TargetPlatform.linux;
    final compact = desktop && MediaQuery.sizeOf(context).height < 500;
    return Scaffold(
      appBar: AppBar(
        title: const Text('湘科院小助手'),
        actions: [
          IconButton(
            tooltip: '设置',
            onPressed: _showSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: desktop ? Alignment.center : Alignment.topCenter,
          child: SingleChildScrollView(
            padding: desktop
                ? EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: compact ? 8 : 16,
                  )
                : const EdgeInsets.fromLTRB(20, 20, 20, 32),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: desktop ? 400 : 520),
              child: Form(
                key: _formKey,
                onChanged: () => _edited = true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _statusCard(context, compact: compact),
                    SizedBox(height: desktop ? 16 : 24),
                    TextFormField(
                      controller: _username,
                      enabled: !_active && !_busy,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: '校园账号',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                      validator: (value) =>
                          value == null || value.trim().isEmpty
                          ? '请输入校园账号'
                          : null,
                    ),
                    SizedBox(height: desktop ? 12 : 16),
                    TextFormField(
                      controller: _password,
                      enabled: !_active && !_busy,
                      obscureText: _obscure,
                      enableSuggestions: false,
                      autocorrect: false,
                      onFieldSubmitted: (_) => _toggleConnection(),
                      decoration: InputDecoration(
                        labelText: '密码',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          tooltip: _obscure ? '显示密码' : '隐藏密码',
                          onPressed: () => setState(() => _obscure = !_obscure),
                          icon: Icon(
                            _obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                      validator: (value) =>
                          value == null || value.isEmpty ? '请输入密码' : null,
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _remember,
                      onChanged: (value) => _setRemember(value ?? false),
                      title: const Text('记住账号和密码'),
                      controlAffinity: ListTileControlAffinity.leading,
                    ),
                    SizedBox(height: desktop ? 8 : 12),
                    FilledButton.icon(
                      key: const Key('connect-button'),
                      style: FilledButton.styleFrom(
                        minimumSize: Size.fromHeight(compact ? 56 : 60),
                        textStyle: Theme.of(context).textTheme.titleMedium,
                      ),
                      onPressed: _busy ? null : _toggleConnection,
                      icon: Icon(
                        _active
                            ? Icons.power_settings_new_rounded
                            : Icons.vpn_key_rounded,
                      ),
                      label: Text(_active ? '断开连接' : '一键连接'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
