import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// Public, platform-neutral tunnel state used by the UI.
enum VpnStatus { disconnected, connecting, connected, failed }

class VpnSnapshot {
  const VpnSnapshot({
    required this.status,
    this.virtualIp = '',
    this.routeCount = 0,
    this.elapsed = Duration.zero,
    this.errorCode,
    this.event,
  });

  final VpnStatus status;
  final String virtualIp;
  final int routeCount;
  final Duration elapsed;
  final String? errorCode;
  final String? event;

  VpnSnapshot copyWith({
    VpnStatus? status,
    String? virtualIp,
    int? routeCount,
    Duration? elapsed,
    String? errorCode,
    String? event,
  }) => VpnSnapshot(
        status: status ?? this.status,
        virtualIp: virtualIp ?? this.virtualIp,
        routeCount: routeCount ?? this.routeCount,
        elapsed: elapsed ?? this.elapsed,
        errorCode: errorCode ?? this.errorCode,
        event: event ?? this.event,
      );
}

abstract class VpnBridge {
  const VpnBridge();

  Future<void> prepare();
  Future<VpnSnapshot> connect({
    required String gateway,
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

VpnStatus _statusFromMap(Map<dynamic, dynamic> map) {
  final stage = '${map['stage'] ?? ''}'.toLowerCase();
  final connected = map['connected'] == true || stage == 'connected';
  if (connected) return VpnStatus.connected;
  if (stage.contains('start') || stage.contains('connect') || stage == 'authenticating') {
    return VpnStatus.connecting;
  }
  if (stage.contains('error') || stage.contains('fail')) return VpnStatus.failed;
  return VpnStatus.disconnected;
}

VpnSnapshot _snapshotFromMap(dynamic value) {
  final map = value is Map ? value : <dynamic, dynamic>{};
  final ip = '${map['virtual_ip'] ?? map['virtualIp'] ?? ''}';
  final routes = int.tryParse('${map['route_count'] ?? map['routeCount'] ?? 0}') ?? 0;
  final error = map['error_code'] ?? map['errorCode'] ?? map['error'];
  return VpnSnapshot(
    status: _statusFromMap(map),
    virtualIp: ip,
    routeCount: routes,
    errorCode: error == null ? null : _safeErrorCode('$error'),
    event: map['stage']?.toString(),
  );
}

String _safeErrorCode(String input) {
  final normalized = input.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
  if (normalized.length > 32 ||
      normalized.toLowerCase().contains(RegExp(r'password|passwd|ticket|token'))) {
    return 'native_error';
  }
  return normalized.isEmpty ? 'native_error' : normalized;
}

class AndroidVpnBridge extends VpnBridge {
  const AndroidVpnBridge();
  static const _channel = MethodChannel('com.huse.vpn/tunnel');

  @override
  Future<void> prepare() async => _channel.invokeMethod<void>('prepare');

  @override
  Future<VpnSnapshot> connect({
    required String gateway,
    required String username,
    required String password,
  }) async {
    final result = await _channel.invokeMethod<dynamic>('connect', {
      'gateway': gateway,
      'username': username,
      'password': password,
    });
    return _snapshotFromMap(result);
  }

  @override
  Future<void> disconnect() async => _channel.invokeMethod<void>('disconnect');

  @override
  Future<VpnSnapshot> status() async {
    final result = await _channel.invokeMethod<dynamic>('status');
    return _snapshotFromMap(result);
  }
}

typedef _ConnectNative = ffi.Int32 Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
);
typedef _ConnectDart = int Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
);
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

  bool get isAvailable => _library != null && _connect != null;

  void _load() {
    if (_library != null || _loadError != null) return;
    try {
      _library = ffi.DynamicLibrary.open('huse_vpn_ffi.dll');
      _connect = _library!.lookupFunction<_ConnectNative, _ConnectDart>('huse_vpn_connect');
      _disconnect = _library!.lookupFunction<_DisconnectNative, _DisconnectDart>('huse_vpn_disconnect');
      _status = _library!.lookupFunction<_StatusNative, _StatusDart>('huse_vpn_status_json');
      _free = _library!.lookupFunction<_FreeNative, _FreeDart>('huse_vpn_free_string');
    } catch (error) {
      _loadError = 'dll_missing';
    }
  }

  @override
  Future<void> prepare() async => _load();

  @override
  Future<VpnSnapshot> connect({
    required String gateway,
    required String username,
    required String password,
  }) async {
    _load();
    if (!isAvailable) {
      return const VpnSnapshot(status: VpnStatus.failed, errorCode: 'dll_missing', event: 'Windows 组件未找到');
    }
    final user = username.toNativeUtf8();
    final pass = password.toNativeUtf8();
    final source = gateway.toNativeUtf8();
    try {
      final code = _connect!(user, pass, source);
      if (code != 0) {
        return VpnSnapshot(status: VpnStatus.failed, errorCode: 'ffi_$code', event: 'Windows 组件拒绝连接');
      }
      return const VpnSnapshot(status: VpnStatus.connecting, event: 'ffi_starting');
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
      return const VpnSnapshot(status: VpnStatus.failed, errorCode: 'dll_missing', event: 'Windows 组件未找到');
    }
    final pointer = _status!();
    if (pointer.address == 0) {
      return const VpnSnapshot(status: VpnStatus.failed, errorCode: 'ffi_status', event: '状态读取失败');
    }
    try {
      final json = pointer.cast<Utf8>().toDartString();
      final decoded = jsonDecode(json);
      return _snapshotFromMap(decoded);
    } catch (_) {
      return const VpnSnapshot(status: VpnStatus.failed, errorCode: 'ffi_status', event: '状态读取失败');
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

  List<String> get _paths => _candidates ?? <String>[
        if ((Platform.environment['HUSE_VPN_CLI'] ?? '').trim().isNotEmpty) Platform.environment['HUSE_VPN_CLI']!,
        '${Directory.current.path}${Platform.pathSeparator}huse-vpn',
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
    required String gateway,
    required String username,
    required String password,
  }) async {
    final binary = await _findBinary();
    if (binary == null) {
      return const VpnSnapshot(status: VpnStatus.failed, errorCode: 'cli_missing', event: '未找到 huse-vpn，可从发布页安装');
    }
    if (_process != null) return const VpnSnapshot(status: VpnStatus.connected, event: 'already_running');
    try {
      final process = await Process.start(
        binary,
        <String>['--gateway', gateway, '--user', username],
        environment: <String, String>{...Platform.environment, 'HUSE_VPN_PASSWORD': password},
        runInShell: false,
      );
      _process = process;
      unawaited(process.exitCode.then((code) {
        if (identical(_process, process)) _process = null;
      }));
      return const VpnSnapshot(status: VpnStatus.connected, event: 'cli_started');
    } catch (_) {
      return const VpnSnapshot(status: VpnStatus.failed, errorCode: 'cli_start', event: '无法启动 huse-vpn');
    }
  }

  @override
  Future<void> disconnect() async {
    final process = _process;
    _process = null;
    if (process != null) {
      process.kill(ProcessSignal.sigterm);
      await process.exitCode.timeout(const Duration(seconds: 2), onTimeout: () => -1);
    }
  }

  @override
  Future<VpnSnapshot> status() async => _process == null
      ? const VpnSnapshot(status: VpnStatus.disconnected)
      : const VpnSnapshot(status: VpnStatus.connected, event: 'cli_running');
}

class UnsupportedVpnBridge extends VpnBridge {
  const UnsupportedVpnBridge();
  static const _snapshot = VpnSnapshot(status: VpnStatus.failed, errorCode: 'unsupported_platform', event: '当前平台暂不支持');
  @override
  Future<void> prepare() async {}
  @override
  Future<VpnSnapshot> connect({required String gateway, required String username, required String password}) async => _snapshot;
  @override
  Future<void> disconnect() async {}
  @override
  Future<VpnSnapshot> status() async => _snapshot;
}

String redactForLog(String message) {
  var value = message.replaceAllMapped(
    RegExp(r'(password|passwd|ticket|token)[=:： ]+[^,; ]+', caseSensitive: false),
    (match) => '${match.group(1)}=[已脱敏]',
  );
  value = value.replaceAllMapped(RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}\b'), (match) {
    final ip = match.group(0)!;
    return ip.replaceRange(ip.lastIndexOf('.') + 1, ip.length, '***');
  });
  return value.length > 120 ? '${value.substring(0, 120)}…' : value;
}

