import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huse_vpn/main.dart';
import 'package:huse_vpn/vpn_bridge.dart';

const _channel = MethodChannel('com.huse.vpn/tunnel');
const _idle = {'stage': 'idle', 'connected': false};
const _starting = {'stage': 'starting', 'connected': false};
const _online = {
  'stage': 'connected',
  'connected': true,
  'virtual_ip': '10.20.30.40',
  'routes': ['10.1.0.0/16', '10.2.0.0/16'],
};
const _poll = Duration(milliseconds: 300);
final _button = find.byKey(const Key('connect-button'));

class FakeNative {
  bool allowed = true;
  int reads = 0, disconnects = 0;
  final connects = <Object?>[];
  Object reply = _starting;
  Object current = _idle;

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'status':
        reads++;
        return current;
      case 'prepare':
        return allowed;
      case 'connect':
        connects.add(call.arguments);
        current = reply;
        return current;
      case 'disconnect':
        disconnects++;
        current = _idle;
        return current;
      default:
        throw MissingPluginException();
    }
  }
}

class FakeStore extends CredentialStore {
  final actions = <String>[];
  Map<String, String> stored = {};
  Completer<void>? delay;

  @override
  Future<Map<String, String>> read() async => stored;

  @override
  Future<void> save({
    required String username,
    required String password,
  }) async {
    await delay?.future;
    stored = {'username': username, 'password': password, 'remember': 'true'};
    actions.add('save');
  }

  @override
  Future<void> clear() async {
    stored = {};
    actions.add('clear');
  }
}

Future<void> _open(
  WidgetTester tester,
  FakeNative native, {
  FakeStore? store,
}) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, native.handle);
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  const bridge = AndroidVpnBridge();
  await tester.pumpWidget(
    store == null
        ? const HuseVpnApp(bridge: bridge)
        : MaterialApp(
            home: VpnHomePage(bridge: bridge, credentials: store),
          ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tapButton(WidgetTester tester) async {
  await tester.ensureVisible(_button);
  await tester.tap(_button);
  await tester.pump();
}

Future<void> _start(WidgetTester tester, {bool remember = false}) async {
  await tester.enterText(find.widgetWithText(TextFormField, '校园账号'), 'student');
  await tester.enterText(
    find.widgetWithText(TextFormField, '密码'),
    'demo-password',
  );
  if (remember) await tester.tap(find.byType(CheckboxListTile));
  await _tapButton(tester);
}

void main() {
  testWidgets(
    '桌面窄窗中连接按钮完整可见，状态展开后仍能断开',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const initial = Size(420, 560);
      const minimum = Size(380, 500);
      // Allow for the native title bar and resize borders.
      const client = Size(360, 450);
      tester.view.physicalSize = initial;
      final native = FakeNative()
        ..reply = {..._online, 'stage': 'heartbeat_error'};
      await _open(tester, native);

      for (final size in [initial, minimum, client]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(tester.getRect(_button).bottom, lessThanOrEqualTo(size.height));
        expect(_button.hitTestable(), findsOneWidget);
      }
      await tester.tap(_button);
      await tester.pumpAndSettle();
      expect(find.text('请输入密码'), findsOneWidget);
      expect(tester.getRect(_button).bottom, lessThanOrEqualTo(client.height));
      await _start(tester);
      await tester.pumpAndSettle();
      expect(find.text('网络不稳定，正在重试'), findsOneWidget);
      expect(tester.getRect(_button).bottom, lessThanOrEqualTo(client.height));

      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      await tester.ensureVisible(_button);
      await tester.pumpAndSettle();
      expect(tester.getRect(_button).bottom, lessThanOrEqualTo(client.height));
      await tester.tap(_button);
      await tester.pumpAndSettle();
      expect(native.disconnects, 1);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );

  testWidgets('首页只需校园账号和密码，空表单不能发起连接', (tester) async {
    final native = FakeNative();
    await _open(tester, native);
    expect(native.reads, 1);
    expect(find.text('湘科院小助手'), findsOneWidget);
    expect(find.text('未连接'), findsOneWidget);
    expect(find.text('一键连接'), findsOneWidget);
    expect(find.text('网关地址'), findsNothing);
    expect(find.byType(TextFormField), findsNWidgets(2));
    expect(find.textContaining('连接时长'), findsNothing);
    await _tapButton(tester);
    expect(find.text('请输入校园账号'), findsOneWidget);
    expect(find.text('请输入密码'), findsOneWidget);
    expect(native.connects, isEmpty);
  });

  testWidgets('无需网关直接连接，Android 只传账号密码，断开后停止同步', (tester) async {
    final native = FakeNative()..reply = _online;
    final store = FakeStore();
    await _open(tester, native, store: store);
    await _start(tester);
    expect(native.connects, [
      {'username': 'student', 'password': 'demo-password'},
    ]);
    expect(find.text('已连接'), findsOneWidget);
    expect(store.actions, isEmpty);
    await _tapButton(tester);
    expect(native.disconnects, 1);
    expect(find.text('未连接'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(native.reads, 1);
  });

  testWidgets('Windows 固定路由计入状态卡，兼容旧版 DLL 的空 routes', (tester) async {
    final native = FakeNative()
      ..current = {..._online, 'routes': <String>[], 'required_route_count': 4};
    await _open(tester, native);
    expect(find.text('校内路由  4 条'), findsOneWidget);

    native.current = {
      ..._online,
      'stage': 'heartbeat_error',
      'required_route_count': 4,
      'routes': [
        '172.19.0.192/32',
        '172.19.0.200/32',
        '172.20.63.226/32',
        '222.243.204.25/32',
        '10.1.0.0/16',
      ],
    };
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('校内路由  5 条'), findsOneWidget);
    await _tapButton(tester);
  });

  testWidgets('starting 每 300ms 轮询，确认 IP 后才保存、计时并切换到 3s 同步', (tester) async {
    final native = FakeNative();
    final store = FakeStore();
    await _open(tester, native, store: store);
    await _start(tester, remember: true);
    expect(find.text('连接中'), findsOneWidget);
    native.current = {..._online, 'stage': 'awaiting_tun', 'connected': false};
    await tester.pump(const Duration(milliseconds: 299));
    expect(native.reads, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(native.reads, 2);
    native.current = {..._online, 'virtual_ip': '0.0.0.0'};
    await tester.pump(_poll);
    expect(find.text('连接中'), findsOneWidget);
    expect(find.textContaining('连接时长'), findsNothing);
    expect(store.actions, isEmpty);
    native.current = _online;
    await tester.pump(_poll);
    expect(native.reads, 4);
    expect(find.text('已连接'), findsOneWidget);
    expect(find.textContaining('10.20.30.40'), findsOneWidget);
    expect(find.textContaining('2 条'), findsOneWidget);
    expect(find.textContaining('连接时长'), findsOneWidget);
    expect(store.stored['username'], 'student');
    expect(store.stored['password'], 'demo-password');
    await tester.pump(const Duration(milliseconds: 2999));
    expect(native.reads, 4);
    expect(find.textContaining('00:00:02'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(native.reads, 5);
    expect(find.textContaining('00:00:03'), findsOneWidget);
    expect(store.actions, ['save']);
    native.current = _idle;
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('未连接'), findsOneWidget);
    expect(find.textContaining('连接时长'), findsNothing);
  });

  testWidgets('prepare 返回 false 立即提示授权，不调用 connect', (tester) async {
    final native = FakeNative()..allowed = false;
    final store = FakeStore();
    await _open(tester, native, store: store);
    await _start(tester, remember: true);
    expect(find.text('需要允许 VPN 连接权限'), findsOneWidget);
    expect(native.connects, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(native.reads, 1);
    expect(store.actions, isEmpty);
  });

  testWidgets('sac_error 保留原生拒绝原因和状态码，不呈现敏感详情或保存密码', (tester) async {
    final native = FakeNative();
    final store = FakeStore();
    await _open(tester, native, store: store);
    await _start(tester, remember: true);
    native.current = {
      'stage': 'sac_error',
      'message': '连接未完成',
      'error':
          'SAC LOGIN rejected (0x020004ab) ticket:private-value password:hidden-value',
    };
    await tester.pump(_poll);
    expect(find.text('连接失败'), findsOneWidget);
    expect(find.textContaining('校园账号认证被拒绝'), findsOneWidget);
    expect(find.textContaining('0x020004ab'), findsOneWidget);
    expect(find.textContaining('private-value'), findsNothing);
    expect(find.textContaining('hidden-value'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    expect(native.reads, 2);
    expect(store.actions, isEmpty);
  });

  testWidgets('启动与恢复前台立即同步，已存在的隧道不触发保存', (tester) async {
    final native = FakeNative()..current = _online;
    final store = FakeStore();
    await _open(tester, native, store: store);
    expect(find.text('已连接'), findsOneWidget);
    final old = Completer<Object>();
    native.current = old.future;
    await tester.pump(const Duration(seconds: 3));
    native.current = _idle;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(native.reads, 3);
    old.complete(_online);
    await tester.pumpAndSettle();
    expect(find.text('未连接'), findsOneWidget);
    expect(store.actions, isEmpty);
  });

  testWidgets('记住的密码默认隐藏，可以切换显隐，不重连也能取消保存', (tester) async {
    final store = FakeStore()
      ..stored = {
        'username': 'student',
        'password': 'test-value',
        'remember': 'true',
      };
    await _open(tester, FakeNative(), store: store);
    TextField password() =>
        tester.widget<TextField>(find.byType(TextField).last);
    expect(password().controller!.text, 'test-value');
    expect(password().obscureText, isTrue);
    await tester.tap(find.byTooltip('显示密码'));
    await tester.pump();
    expect(password().obscureText, isFalse);
    await tester.tap(find.byTooltip('隐藏密码'));
    await tester.pump();
    expect(password().obscureText, isTrue);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(store.actions, ['clear']);
    expect(store.stored, isEmpty);
  });

  testWidgets('旧会话的迟到结果不能覆盖重连，销毁时停止轮询', (tester) async {
    final native = FakeNative();
    await _open(tester, native);
    await _start(tester);
    final stale = Completer<Object>();
    native.current = stale.future;
    await tester.pump(_poll);
    expect(native.reads, 2);
    await _tapButton(tester);
    await _tapButton(tester);
    expect(native.connects.length, 2);
    stale.complete(_online);
    await tester.pump();
    expect(find.text('连接中'), findsOneWidget);
    await tester.pump(_poll);
    expect(native.reads, 3);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 61));
    expect(native.reads, 3);
    expect(native.disconnects, 1);
  });

  testWidgets('建立期 60 秒超时，挂起的状态请求不能阻止清理或恢复旧连接', (tester) async {
    final native = FakeNative();
    await _open(tester, native);
    await _start(tester);
    final stalled = Completer<Object>();
    native.current = stalled.future;
    await tester.pump(const Duration(seconds: 59));
    expect(native.reads, 2);
    expect(find.text('连接中'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(native.disconnects, 1);
    stalled.complete(_online);
    await tester.pump();
    expect(find.textContaining('连接超时'), findsOneWidget);
    expect(find.text('一键连接'), findsOneWidget);
  });

  testWidgets('取消勾选主动清除，较慢的保存操作不会恢复密码', (tester) async {
    final native = FakeNative()..reply = _online;
    final store = FakeStore()..delay = Completer<void>();
    await _open(tester, native, store: store);
    await _start(tester, remember: true);
    await tester.tap(find.byType(CheckboxListTile));
    store.delay!.complete();
    await tester.pump();
    expect(store.actions, ['save', 'clear']);
    expect(store.stored, isEmpty);
    await _tapButton(tester);
  });

  testWidgets('设置显示正确 GitHub 地址，点击复制并提示', (tester) async {
    const url = 'https://github.com/One-HuaJi/husevpn';
    await _open(tester, FakeNative());
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text(url), findsOneWidget);
    await tester.tap(find.text(url));
    await tester.pumpAndSettle();
    expect(copied, url);
    expect(find.text('已复制 GitHub 地址'), findsOneWidget);
  });

  test('原生中间阶段、失败、心跳和断开状态按语义解析', () {
    for (final stage in [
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
    ]) {
      expect(
        VpnSnapshot.fromMap({'stage': stage}).status,
        VpnStatus.connecting,
        reason: stage,
      );
    }
    for (final stage in [
      'sac_error',
      'tls_error',
      'nc_error',
      'tun_error',
      'ffi_error',
      'error',
      'route_error',
      'session_error',
      'adapter_error',
    ]) {
      final result = VpnSnapshot.fromMap({..._online, 'stage': stage});
      expect(result.status, VpnStatus.failed);
      expect(result.errorCode, stage);
      expect(result.errorMessage, matches(RegExp('[一-龥]')));
    }
    expect(
      VpnSnapshot.fromMap({..._online, 'stage': 'heartbeat_error'}).status,
      VpnStatus.connected,
    );
    expect(
      VpnSnapshot.fromMap({'stage': 'disconnected'}).status,
      VpnStatus.disconnected,
    );
    expect(
      VpnSnapshot.fromMap({
        'stage': 'sac_error',
        'error': 'Gateway authentication timed out',
      }).errorMessage,
      contains('认证超时'),
    );
  });

  test('Linux CLI 根据具体原因分类，状态只保留固定错误码和安全提示', () {
    const cases = {
      'error: tunnel error: failed to open /dev/net/tun: Permission denied (os error 13)':
          ('tun_unavailable', '/dev/net/tun'),
      'error: tunnel error: ioctl(TUNSETIFF) failed for huse-vpn0: Operation not permitted (os error 1)':
          ('network_permission', 'CAP_NET_ADMIN'),
      'RTNETLINK answers: Operation not permitted': (
        'network_permission',
        'CAP_NET_ADMIN',
      ),
      'error: tunnel error: failed to run `ip route get`: No such file or directory (os error 2)':
          ('ip_missing', 'iproute2'),
      'error: tunnel error: failed to invoke `ip`: (os error 2)': (
        'ip_missing',
        'iproute2',
      ),
      'error: gateway returned no usable campus routes': ('no_routes', '校内路由'),
      'error: tunnel error: failed to query Linux uplink route for Gateway': (
        'route_error',
        '路由',
      ),
      'error: SAC login failed: Gateway operation timed out': ('timeout', '超时'),
      'error: NC channel failed: TLS error': ('tls_error', '安全连接'),
      'error: session setup failed: Gateway certificate SPKI pin mismatch': (
        'certificate_error',
        '证书',
      ),
      'error: SAC login failed: network I/O error': ('network_error', '网络不可用'),
      'error: SAC login failed: SAC LOGIN rejected': ('sac_error', '认证失败'),
      'error: session rejected: 0x00000001': ('session_error', '会话'),
      'error: NC reply failed: NC protocol error': ('nc_error', '网络配置'),
    };
    for (final entry in cases.entries) {
      final (code, hint) = entry.value;
      final line = '${entry.key} password=demo-secret ticket=private-token';
      final result = VpnSnapshot.failure(LinuxVpnBridge.classifyError(line)!);
      expect(result.errorCode, code, reason: entry.key);
      expect(result.errorMessage, contains(hint));
      expect(result.errorMessage, isNot(contains('demo-secret')));
      expect(result.errorMessage, isNot(contains('private-token')));
      expect(result.errorMessage, isNot(contains(entry.key)));
    }
  });

  test('Linux CLI 忽略进度、非致命警告、重试诊断和未知错误', () {
    for (final line in [
      '[4/4] Configuring huse-vpn0 (5 routes). Ctrl+C to disconnect.',
      'warning: split DNS unavailable: Operation not permitted',
      'warning: heartbeat failed: Gateway heartbeat timed out',
      'HUSE VPN GET_USERDATA timeout: attempt=1/3',
      'error: unknown password=demo-secret ticket=private-token',
    ]) {
      expect(LinuxVpnBridge.classifyError(line), isNull);
    }
  });

  test('只有 connected 为真且虚拟 IPv4 有效才算已连接，兼容 route_count', () {
    for (final ip in [
      '',
      null,
      '0.0.0.0',
      '127.0.0.1',
      '999.1.2.3',
      'not-an-ip',
      '255.255.255.255',
    ]) {
      expect(
        VpnSnapshot.fromMap({..._online, 'virtual_ip': ip}).status,
        VpnStatus.connecting,
      );
    }
    expect(
      VpnSnapshot.fromMap({..._online, 'connected': false}).status,
      VpnStatus.connecting,
    );
    expect(
      VpnSnapshot.fromMap({
        'connected': true,
        'virtual_ip': '10.0.0.1',
        'route_count': '12',
      }).routeCount,
      12,
    );
  });

  test('脱敏日志不会泄露密码或票据', () {
    final safe = redactForLog(
      'password=secret-password ticket:abc123 10.20.30.40',
    );
    expect(safe, isNot(contains('secret-password')));
    expect(safe, isNot(contains('abc123')));
    expect(safe, contains('[已脱敏]'));
    expect(safe, contains('10.20.30.***'));
  });
}
