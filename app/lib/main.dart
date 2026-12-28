import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'vpn_bridge.dart';

void main() => runApp(const HuseVpnApp());

const _sky = Color(0xFF62CBE9);
const _primary = Color(0xFF006B8F);
const _ink = Color(0xFF20343E);
const _secondary = Color(0xFF536973);
const _outline = Color(0xFF7D919A);
const _divider = Color(0xFFDFE8ED);
const _success = Color(0xFF087851);
const _warning = Color(0xFF915700);
const _error = Color(0xFFB72C38);
const _errorSurface = Color(0xFFFDF0F0);
const _radius = BorderRadius.all(Radius.circular(8));

class HuseVpnApp extends StatelessWidget {
  const HuseVpnApp({super.key, this.bridge});
  final VpnBridge? bridge;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '湘科院小助手',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.light,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: _sky,
          primary: _primary,
          onPrimary: Colors.white,
          surface: Colors.white,
          onSurface: _ink,
          onSurfaceVariant: _secondary,
          outline: _outline,
          outlineVariant: _divider,
          error: _error,
          errorContainer: _errorSurface,
        ),
        scaffoldBackgroundColor: const Color(0xFFF5F9FB),
        inputDecorationTheme: const InputDecorationThemeData(
          isDense: true,
          filled: true,
          fillColor: Colors.white,
          contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          border: OutlineInputBorder(borderRadius: _radius),
          enabledBorder: OutlineInputBorder(
            borderRadius: _radius,
            borderSide: BorderSide(color: _outline),
          ),
          errorStyle: TextStyle(color: _error, fontSize: 12, height: 1.2),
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
  final _passwordFocus = FocusNode();
  final _formKey = GlobalKey<FormState>();
  VpnSnapshot _snapshot = _idle;
  Timer? _poll, _deadline, _ticker;
  Duration _elapsedAtStart = Duration.zero;
  int _session = 0;
  Object? _currentRead;
  bool _busy = false;
  bool _remember = false;
  bool _obscureUsername = true;
  bool _obscurePassword = true;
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
    if (state != AppLifecycleState.resumed &&
        (!_obscureUsername || !_obscurePassword)) {
      setState(_hideCredentials);
    }
    if (state == AppLifecycleState.resumed) _sync(refresh: true);
  }

  void _hideCredentials() {
    _obscureUsername = _obscurePassword = true;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _resetSession();
    _username.dispose();
    _password.dispose();
    _passwordFocus.dispose();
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
      _hideCredentials();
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
        _hideCredentials();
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
    setState(_hideCredentials);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: Colors.white,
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

  Widget _brandBar() {
    return Row(
      children: [
        Image.asset(
          'assets/icon/app_icon.png',
          width: 28,
          height: 28,
          excludeFromSemantics: true,
        ),
        const SizedBox(width: 8),
        const Expanded(
          child: Text(
            '湘科院小助手',
            style: TextStyle(
              color: _ink,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        IconButton(
          tooltip: '设置',
          onPressed: _showSettings,
          icon: const Icon(Icons.settings_outlined, size: 20),
        ),
      ],
    );
  }

  Widget _status() {
    final (label, color) = switch (_snapshot.status) {
      VpnStatus.disconnected => ('未连接', _secondary),
      VpnStatus.connecting => (
        _snapshot.event == 'cli_starting' ? '正在启动' : '连接中',
        _primary,
      ),
      VpnStatus.connected => ('已连接', _success),
      VpnStatus.failed => ('连接失败', _error),
    };
    final connecting = _snapshot.status == VpnStatus.connecting;
    final dot = CircleAvatar(
      radius: 4,
      backgroundColor: connecting ? _sky : color,
    );
    final indicator = Row(
      key: ValueKey(label),
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        if (connecting && !MediaQuery.disableAnimationsOf(context))
          _BreathingDot(child: dot)
        else
          dot,
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ],
    );
    const numbers = TextStyle(
      color: _secondary,
      fontSize: 12,
      height: 1.4,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: 8,
          children: [
            Semantics(
              liveRegion: true,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: indicator,
              ),
            ),
            Expanded(
              child: FittedBox(
                alignment: Alignment.centerRight,
                fit: BoxFit.scaleDown,
                child: Text(
                  _connected ? '连接时长  ${_durationText()}' : '00:00:00',
                  style: numbers.copyWith(fontSize: 13),
                ),
              ),
            ),
          ],
        ),
        if (_connected) ...[
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            spacing: 8,
            children: [
              Flexible(
                flex: 5,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('虚拟 IP  ${_snapshot.virtualIp}', style: numbers),
                ),
              ),
              Flexible(
                flex: 3,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '校内路由  ${_snapshot.routeCount} 条',
                    style: numbers,
                  ),
                ),
              ),
            ],
          ),
          if (_snapshot.event == 'heartbeat_error') ...[
            const SizedBox(height: 6),
            const Text(
              '网络不稳定，正在重试',
              style: TextStyle(color: _warning, fontSize: 13),
            ),
          ],
        ],
        if (_snapshot.status == VpnStatus.failed) ...[
          const SizedBox(height: 8),
          Container(
            decoration: const BoxDecoration(
              color: _errorSurface,
              borderRadius: _radius,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              _snapshot.errorMessage ?? '请检查网络后重试',
              style: const TextStyle(color: _error, fontSize: 13),
            ),
          ),
        ],
      ],
    );
  }

  // Reserve four Chinese characters for the fixed labels, including large text.
  double get _labelWidth => MediaQuery.textScalerOf(context).scale(13) * 4 + 2;

  Widget _credentialField({required bool isPassword}) {
    final enabled = !_active && !_busy;
    final label = isPassword ? '密码' : '校园账号';
    final obscure =
        !enabled || (isPassword ? _obscurePassword : _obscureUsername);
    void toggle() => setState(() {
      if (isPassword) {
        _obscurePassword = !obscure;
      } else {
        _obscureUsername = !obscure;
      }
    });

    return TextFormField(
      key: isPassword
          ? const Key('password-field')
          : const Key('username-field'),
      controller: isPassword ? _password : _username,
      enabled: enabled,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      focusNode: isPassword ? _passwordFocus : null,
      textInputAction: isPassword ? TextInputAction.done : TextInputAction.next,
      // The keyboard's Next action should skip the account visibility button.
      onEditingComplete: isPassword ? null : _passwordFocus.requestFocus,
      onFieldSubmitted: isPassword ? (_) => _toggleConnection() : null,
      autovalidateMode: AutovalidateMode.onUserInteractionIfError,
      validator: (value) {
        final text = value ?? '';
        return (isPassword ? text : text.trim()).isEmpty ? '请输入$label' : null;
      },
      style: const TextStyle(fontSize: 15),
      decoration: InputDecoration(
        // The icon slot sits outside the outline and stays put on focus.
        icon: SizedBox(
          width: _labelWidth,
          child: Text(
            label,
            style: const TextStyle(
              color: _ink,
              fontSize: 13,
              letterSpacing: 0,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        suffixIcon: IconButton(
          tooltip: obscure ? '显示$label' : '隐藏$label',
          onPressed: enabled ? toggle : null,
          iconSize: 19,
          icon: Icon(
            obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
          ),
        ),
      ),
    );
  }

  Widget _connectButton({required bool desktop}) {
    const colors = WidgetStateProperty<Color>.fromMap({
      WidgetState.disabled: _secondary,
      WidgetState.pressed: Color(0xFF005A76),
      WidgetState.hovered: Color(0xFF00617E),
      WidgetState.focused: Color(0xFF00617E),
      WidgetState.any: _primary,
    });
    return FilledButton.icon(
      key: const Key('connect-button'),
      style: FilledButton.styleFrom(
        minimumSize: Size.fromHeight(desktop ? 44 : 48),
        visualDensity: VisualDensity.standard,
        shape: const RoundedRectangleBorder(borderRadius: _radius),
        elevation: 0,
        backgroundColor: Colors.transparent,
        disabledBackgroundColor: Colors.transparent,
        overlayColor: Colors.transparent,
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white,
        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        // Scale the painted button, not its hit target.
        backgroundBuilder: (context, states, child) {
          return AnimatedScale(
            scale: states.contains(WidgetState.pressed) ? .98 : 1,
            duration: const Duration(milliseconds: 110),
            curve: Curves.easeOut,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.resolve(states),
                borderRadius: _radius,
              ),
              child: child,
            ),
          );
        },
      ),
      onPressed: _busy ? null : _toggleConnection,
      icon: Icon(
        _active ? Icons.power_settings_new_rounded : Icons.vpn_key_rounded,
        size: 18,
      ),
      label: Text(_active ? '断开连接' : '一键连接'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final desktop =
        platform == TargetPlatform.windows || platform == TargetPlatform.linux;
    final compact = MediaQuery.sizeOf(context).height < 400;
    final inset = desktop ? 18.0 : 20.0;
    Widget section(
      Widget child, {
      required double top,
      required double bottom,
    }) {
      return Center(
        child: Container(
          constraints: BoxConstraints(maxWidth: desktop ? 420 : 520),
          padding: EdgeInsets.fromLTRB(inset, top, inset, bottom),
          child: child,
        ),
      );
    }

    final header = Column(
      children: [
        _brandBar(),
        SizedBox(height: compact ? 6 : 12),
        _status(),
      ],
    );
    final form = Form(
      key: _formKey,
      onChanged: () => _edited = true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _credentialField(isPassword: false),
          SizedBox(height: compact ? 12 : 16),
          _credentialField(isPassword: true),
          const SizedBox(height: 4),
          CheckboxListTile(
            contentPadding: EdgeInsets.only(left: _labelWidth + 5),
            minTileHeight: desktop ? 40 : 48,
            horizontalTitleGap: 2,
            activeColor: _primary,
            value: _remember,
            onChanged: (value) => _setRemember(value ?? false),
            title: const Text(
              '记住账号和密码',
              style: TextStyle(fontSize: 13, color: _secondary),
            ),
            controlAffinity: ListTileControlAffinity.leading,
          ),
          SizedBox(height: compact ? 8 : 12),
          _connectButton(desktop: desktop),
        ],
      ),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Material(
                  color: Colors.white,
                  child: section(
                    header,
                    top: compact ? 6 : 12,
                    bottom: compact ? 12 : 18,
                  ),
                ),
                const Divider(height: 1, thickness: 1, color: _divider),
                section(form, top: compact ? 18 : 24, bottom: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BreathingDot extends StatefulWidget {
  const _BreathingDot({required this.child});
  final Widget child;

  @override
  State<_BreathingDot> createState() => _BreathingDotState();
}

class _BreathingDotState extends State<_BreathingDot>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 850),
  )..repeat(reverse: true);
  late final _opacity = Tween<double>(
    begin: 1,
    end: .4,
  ).chain(CurveTween(curve: Curves.easeInOut)).animate(_controller);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _opacity, child: widget.child);
}
