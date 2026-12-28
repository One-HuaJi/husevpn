import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi' as ffi;
import 'dart:math' show max;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

/// Public, platform-neutral tunnel state used by the UI.
enum VpnStatus { disconnected, connecting, connected, failed }

class VpnSnapshot {
  const VpnSnapshot({
    required this.status,
    this.virtualIp = '',
    this.routeCount = 0,
    this.connectedSince,
    this.errorCode,
    this.errorMessage,
    this.event,
  });

  final VpnStatus status;
  final String virtualIp;
  final int routeCount;
  final DateTime? connectedSince;
  final String? errorCode;
  final String? errorMessage;
  final String? event;

  bool get hasValidIp {
    final ip = InternetAddress.tryParse(virtualIp);
    if (ip == null || ip.type != InternetAddressType.IPv4 || ip.isLoopback) {
      return false;
    }
    final first = ip.rawAddress.first;
    return first > 0 && first < 224;
  }

  factory VpnSnapshot.failure(String code, [String? detail]) => VpnSnapshot(
    status: VpnStatus.failed,
    errorCode: code,
    errorMessage: _failureReason(code, detail ?? ''),
  );

  factory VpnSnapshot.fromError(Object error) {
    if (error is PlatformException) {
      return VpnSnapshot.failure(error.code, error.message);
    }
    return VpnSnapshot.failure('ffi_error');
  }

  factory VpnSnapshot.fromMap(dynamic value) {
    if (value is! Map) return VpnSnapshot.failure('ffi_status');
    final stage = '${value['stage'] ?? ''}'.toLowerCase();
    final error = value['error'] ?? value['error_code'] ?? value['errorCode'];
    if (stage == 'error' ||
        stage == 'failed' ||
        (stage.endsWith('_error') && stage != 'heartbeat_error') ||
        (stage.isEmpty && error != null)) {
      return VpnSnapshot.failure(
        stage.isEmpty ? 'error' : stage,
        '${error ?? ''} ${value['message'] ?? ''}',
      );
    }
    const pending = {
      'starting',
      'authenticating',
      'connecting',
      'awaiting_tun',
      'sac',
      'ticket',
      'session',
      'tls',
      'nc_auth',
      'adapter',
    };
    if (pending.contains(stage)) {
      return VpnSnapshot(status: VpnStatus.connecting, event: stage);
    }
    if (stage == 'connected' ||
        stage == 'heartbeat_error' ||
        (stage.isEmpty && value['connected'] == true)) {
      final routes = value['routes'];
      final count = int.tryParse(
        '${value['route_count'] ?? value['routeCount']}',
      );
      // Older Windows DLLs listed only profile routes, not the required /32s.
      final required = int.tryParse('${value['required_route_count']}') ?? 0;
      final listed = routes is List
          ? routes.length
          : int.tryParse('$routes') ?? 0;
      final result = VpnSnapshot(
        status: VpnStatus.connected,
        virtualIp: '${value['virtual_ip'] ?? value['virtualIp'] ?? ''}'.trim(),
        routeCount: count ?? max(listed, required),
        connectedSince: DateTime.tryParse('${value['connected_since']}'),
        event: stage,
      );
      if (value['connected'] == true && result.hasValidIp) return result;
      return VpnSnapshot(status: VpnStatus.connecting, event: stage);
    }
    return const VpnSnapshot(status: VpnStatus.disconnected);
  }
}

// Translate known reasons only. Native errors and CLI output may contain secrets.
String _failureReason(String code, String detail) {
  final reason = detail.toLowerCase();
  final rejection = RegExp(
    r'(sac login rejected|authentication-source enumeration|rejected session setup with status)[ (]+(0x[0-9a-f]{8})\b',
  ).firstMatch(reason);
  if (rejection != null) {
    final cause = switch (rejection[1]) {
      'sac login rejected' => '校园账号认证被拒绝，请检查账号和密码',
      'authentication-source enumeration' => '无法获取校园认证方式',
      _ => '校园网拒绝建立会话',
    };
    return '$cause（${rejection[2]}）';
  }
  if (reason.contains('sac login rejected')) return '校园账号认证被拒绝，请检查账号和密码';
  if (reason.contains('缺少与当前设备匹配') || reason.contains('接口不匹配')) {
    return 'VPN 组件与当前设备不匹配，请检查安装版本';
  }
  if (reason.contains('原生认证启动失败')) return '无法启动校园网认证，请重新启动应用';
  if (reason.contains('隧道启动失败')) return '无法启动 VPN 隧道，请检查系统权限';
  if (code == 'certificate_error' ||
      reason.contains('certificate') ||
      reason.contains('spki')) {
    return '校园网安全证书验证失败';
  }
  if (code == 'network_error' ||
      reason.contains('network i/o') ||
      reason.contains('no physical ipv4')) {
    return '网络不可用，请检查网络连接';
  }
  if (reason.contains('找不到 wintun.dll')) return '缺少 Wintun 网络组件';
  if (reason.contains('invalid virtual ipv4')) return '校园网分配的虚拟 IP 无效';
  if (reason.contains('无法读取网络配置或建立 vpn')) return '无法建立 VPN，请检查系统授权';
  if (RegExp('timeout|timed out|超时').hasMatch(reason)) {
    return switch (code) {
      'sac_error' => '校园账号认证超时，请检查网络后重试',
      'tls_error' => '建立安全连接超时，请重试',
      'nc_error' => '获取校园网络配置超时，请重试',
      _ => '连接超时，请检查网络后重试',
    };
  }
  if (RegExp(
    '密码错误|密码不正确|invalid credentials|invalid password',
  ).hasMatch(reason)) {
    return '校园账号或密码错误';
  }
  return switch (code) {
    'permission_required' => '需要允许 VPN 连接权限',
    'permission_pending' => '正在等待系统 VPN 授权',
    'permission_unavailable' => '无法打开系统 VPN 授权页面',
    'invalid_credentials' => '请输入校园账号和密码',
    'start_failed' => '已有连接或无法启动 VPN 服务',
    'sac_error' => '校园账号认证失败，请检查账号和密码',
    'session_error' => '无法建立校园网登录会话',
    'tls_error' => '无法建立安全连接，请检查网络',
    'nc_error' => '无法获取校园网络配置',
    'route_error' => '无法配置校园网路由，请检查网络',
    'tun_error' || 'adapter_error' => '无法创建虚拟网卡，请检查系统权限',
    'ffi_error' => 'VPN 组件运行失败，请检查安装是否完整',
    'ffi_status' => '无法读取 VPN 状态',
    'dll_missing' => '缺少 Windows VPN 组件，请重新安装',
    'cli_missing' => '未找到 huse-vpn，请检查安装是否完整',
    'cli_start' => '无法启动 huse-vpn，请检查执行权限',
    'tun_unavailable' => '无法打开 /dev/net/tun，请检查 TUN 设备和访问权限',
    'network_permission' => '缺少网络管理权限（CAP_NET_ADMIN）',
    'ip_missing' => '未找到 ip 命令，请安装 iproute2',
    'no_routes' => '网关未返回可用的校内路由',
    'cli_exit' => 'VPN 进程已退出，请检查网络和系统权限',
    'unsupported_platform' => '当前平台暂不支持 VPN 连接',
    'timeout' => '连接超时，请检查网络后重试',
    _ => '无法连接校园网，请检查网络后重试',
  };
}

abstract class VpnBridge {
  const VpnBridge();

  Future<void> prepare();
  Future<VpnSnapshot> connect({
    required String username,
    required String password,
  });
  Future<void> disconnect();
  Future<VpnSnapshot> status();

  factory VpnBridge.platform() {
    if (Platform.isAndroid) return const AndroidVpnBridge();
    if (Platform.isWindows) return WindowsVpnBridge();
    if (Platform.isLinux) return LinuxVpnBridge();
    return const UnsupportedVpnBridge();
  }
}

class AndroidVpnBridge extends VpnBridge {
  const AndroidVpnBridge();
  static const _channel = MethodChannel('com.huse.vpn/tunnel');

  @override
  Future<void> prepare() async {
    if (await _channel.invokeMethod<bool>('prepare') != true) {
      throw PlatformException(
        code: 'permission_required',
        message: '需要允许 VPN 连接权限',
      );
    }
  }

  @override
  Future<VpnSnapshot> connect({
    required String username,
    required String password,
  }) async {
    final result = await _channel.invokeMethod<dynamic>('connect', {
      'username': username,
      'password': password,
    });
    return VpnSnapshot.fromMap(result);
  }

  @override
  Future<void> disconnect() async => _channel.invokeMethod<void>('disconnect');

  @override
  Future<VpnSnapshot> status() async {
    final result = await _channel.invokeMethod<dynamic>('status');
    return VpnSnapshot.fromMap(result);
  }
}

typedef _ConnectNative =
    ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _ConnectDart =
    int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _DisconnectNative = ffi.Int32 Function();
typedef _DisconnectDart = int Function();
typedef _StatusNative = ffi.Pointer<ffi.Char> Function();
typedef _StatusDart = ffi.Pointer<ffi.Char> Function();
typedef _FreeNative = ffi.Void Function(ffi.Pointer<ffi.Char>);
typedef _FreeDart = void Function(ffi.Pointer<ffi.Char>);

class WindowsVpnBridge extends VpnBridge {
  // ignore: prefer_initializing_formals
  WindowsVpnBridge({ffi.DynamicLibrary? library}) : _library = library;

  ffi.DynamicLibrary? _library;
  _ConnectDart? _connect;
  _DisconnectDart? _disconnect;
  _StatusDart? _status;
  _FreeDart? _free;
  String? _loadError;

  bool get isAvailable => _loadError == null && _connect != null;

  void _load() {
    if (_connect != null || _loadError != null) return;
    try {
      _library ??= ffi.DynamicLibrary.open('huse_vpn_ffi.dll');
      _connect = _library!.lookupFunction<_ConnectNative, _ConnectDart>(
        'huse_vpn_connect',
      );
      _disconnect = _library!
          .lookupFunction<_DisconnectNative, _DisconnectDart>(
            'huse_vpn_disconnect',
          );
      _status = _library!.lookupFunction<_StatusNative, _StatusDart>(
        'huse_vpn_status_json',
      );
      _free = _library!.lookupFunction<_FreeNative, _FreeDart>(
        'huse_vpn_free_string',
      );
    } catch (error) {
      _loadError = 'dll_missing';
    }
  }

  @override
  Future<void> prepare() async => _load();

  @override
  Future<VpnSnapshot> connect({
    required String username,
    required String password,
  }) async {
    _load();
    if (!isAvailable) {
      return VpnSnapshot.failure('dll_missing');
    }
    final user = username.toNativeUtf8();
    final pass = password.toNativeUtf8();
    final source = 'SAM-all'.toNativeUtf8();
    try {
      final code = _connect!(user, pass, source);
      if (code != 0) {
        return VpnSnapshot.failure('ffi_error');
      }
      return const VpnSnapshot(status: VpnStatus.connecting, event: 'starting');
    } finally {
      calloc.free(user);
      calloc.free(pass);
      calloc.free(source);
    }
  }

  @override
  Future<void> disconnect() async {
    _load();
    _disconnect?.call();
  }

  @override
  Future<VpnSnapshot> status() async {
    _load();
    if (!isAvailable || _status == null || _free == null) {
      return VpnSnapshot.failure('dll_missing');
    }
    final pointer = _status!();
    if (pointer.address == 0) {
      return VpnSnapshot.failure('ffi_status');
    }
    try {
      final json = pointer.cast<Utf8>().toDartString();
      final decoded = jsonDecode(json);
      return VpnSnapshot.fromMap(decoded);
    } catch (_) {
      return VpnSnapshot.failure('ffi_status');
    } finally {
      _free!(pointer);
    }
  }
}

class LinuxVpnBridge extends VpnBridge {
  // ignore: prefer_initializing_formals
  LinuxVpnBridge({List<String>? candidates}) : _candidates = candidates;
  final List<String>? _candidates;
  Process? _process;
  String? _binary;
  static const _gateway = '222.243.204.22:6443';
  static const _interface = 'huse-vpn0';
  static const _idle = VpnSnapshot(status: VpnStatus.disconnected);
  VpnSnapshot _state = _idle;
  int? _routes;

  List<String> get _paths =>
      _candidates ??
      <String>[
        if ((Platform.environment['HUSE_VPN_CLI'] ?? '').trim().isNotEmpty)
          Platform.environment['HUSE_VPN_CLI']!,
        '${File(Platform.resolvedExecutable).parent.path}/huse-vpn',
        '/usr/local/bin/huse-vpn',
      ];

  Future<String?> _findBinary() async {
    if (_binary != null) return _binary;
    for (final path in _paths) {
      if (await File(path).exists()) {
        _binary = path;
        return path;
      }
    }
    return null;
  }

  @override
  Future<void> prepare() async => _findBinary();

  @override
  Future<VpnSnapshot> connect({
    required String username,
    required String password,
  }) async {
    final binary = await _findBinary();
    if (binary == null) {
      return VpnSnapshot.failure('cli_missing');
    }
    if (_process != null) return status();
    try {
      final process = await Process.start(
        binary,
        <String>[
          '--gateway',
          _gateway,
          '--user',
          username,
          '--iface',
          _interface,
        ],
        environment: <String, String>{'HUSE_VPN_PASSWORD': password},
        runInShell: false,
      );
      _process = process;
      _routes = null;
      _state = const VpnSnapshot(
        status: VpnStatus.connecting,
        event: 'cli_starting',
      );
      unawaited(_watch(process));
      return _state;
    } catch (_) {
      return VpnSnapshot.failure('cli_start');
    }
  }

  // Keep only an allowlisted code. Warnings and retry diagnostics aren't fatal.
  @visibleForTesting
  static String? classifyError(String line) {
    final text = line.toLowerCase();
    if (!text.startsWith('error:') &&
        !text.startsWith('rtnetlink answers:') &&
        !text.startsWith('ip:')) {
      return null;
    }
    if (text.contains('/dev/net/tun')) return 'tun_unavailable';
    if (text.contains('operation not permitted') ||
        text.contains('permission denied') ||
        text.contains('cap_net_admin') ||
        RegExp(r'\(os error (1|13)\)').hasMatch(text)) {
      return 'network_permission';
    }
    if (text.contains('tunsetiff')) return 'tun_error';
    if (RegExp(r'\bip\b').hasMatch(text) &&
        (text.contains('no such file') ||
            text.contains('not found') ||
            text.contains('(os error 2)'))) {
      return 'ip_missing';
    }
    if (text.contains('no usable campus routes')) return 'no_routes';
    if (text.contains('timed out') || text.contains('timeout')) {
      return 'timeout';
    }
    if (text.contains('certificate') || text.contains('spki')) {
      return 'certificate_error';
    }
    if (RegExp(r'\btls\b').hasMatch(text)) return 'tls_error';
    if (text.contains('network i/o')) return 'network_error';
    if (text.startsWith('error: sac login failed')) return 'sac_error';
    if (text.startsWith('error: session')) return 'session_error';
    if (text.startsWith('error: nc ')) return 'nc_error';
    if (text.contains('route') || text.contains('`ip ')) return 'route_error';
    return null;
  }

  Future<void> _watch(Process process) async {
    // The CLI writes progress to stderr. Drain both pipes, never log raw lines.
    String? failure;
    try {
      await Future.wait<void>([
        process.stdout.drain<void>(),
        process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .forEach((line) {
              if (!identical(_process, process)) return;
              final ready = RegExp(
                r'^\[4/4\] Configuring huse-vpn0 \((\d+) routes\)',
              ).firstMatch(line);
              if (ready != null) _routes = int.tryParse(ready[1]!);
              // ip may report EPERM before the CLI prints a generic exit status.
              failure ??= classifyError(line);
            }),
      ]);
    } on IOException {
      // Keep any known cause even if a pipe closes unexpectedly.
    }
    final code = await process.exitCode;
    if (!identical(_process, process)) return;
    _process = null;
    _state = code == 0 ? _idle : VpnSnapshot.failure(failure ?? 'cli_exit');
  }

  @override
  Future<void> disconnect() async {
    final process = _process;
    _process = null;
    _state = _idle;
    if (process != null) {
      process.kill(ProcessSignal.sigterm);
      await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
    }
  }

  @override
  Future<VpnSnapshot> status() async {
    final process = _process;
    final routes = _routes;
    if (process == null || routes == null) return _state;
    // [4/4] precedes the actual TUN setup. Check the live interface as well.
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    if (!identical(_process, process)) return _state;
    for (final net in interfaces) {
      if (net.name == _interface && net.addresses.isNotEmpty) {
        return VpnSnapshot.fromMap({
          'connected': true,
          'virtual_ip': net.addresses.first.address,
          'route_count': routes,
        });
      }
    }
    return _state;
  }
}

class UnsupportedVpnBridge extends VpnBridge {
  const UnsupportedVpnBridge();
  static final _snapshot = VpnSnapshot.failure('unsupported_platform');
  @override
  Future<void> prepare() async {}
  @override
  Future<VpnSnapshot> connect({
    required String username,
    required String password,
  }) async => _snapshot;
  @override
  Future<void> disconnect() async {}
  @override
  Future<VpnSnapshot> status() async => _snapshot;
}

String redactForLog(String message) {
  var value = message.replaceAllMapped(
    RegExp(
      r'(password|passwd|ticket|token)[=:： ]+[^,; ]+',
      caseSensitive: false,
    ),
    (match) => '${match.group(1)}=[已脱敏]',
  );
  value = value.replaceAllMapped(RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}\b'), (
    match,
  ) {
    final ip = match.group(0)!;
    return ip.replaceRange(ip.lastIndexOf('.') + 1, ip.length, '***');
  });
  return value.length > 120 ? '${value.substring(0, 120)}…' : value;
}
