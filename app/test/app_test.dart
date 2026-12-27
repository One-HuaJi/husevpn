import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huse_vpn/main.dart';
import 'package:huse_vpn/vpn_bridge.dart';

class FakeBridge extends VpnBridge {
  VpnStatus state = VpnStatus.disconnected;
  @override
  Future<void> prepare() async {}
  @override
  Future<VpnSnapshot> connect({required String gateway, required String username, required String password}) async {
    state = VpnStatus.connected;
    return const VpnSnapshot(status: VpnStatus.connected, virtualIp: '10.20.30.40', routeCount: 12, event: 'connected');
  }
  @override
  Future<void> disconnect() async => state = VpnStatus.disconnected;
  @override
  Future<VpnSnapshot> status() async => VpnSnapshot(status: state);
}

void main() {
  testWidgets('主连接页渲染核心信息', (tester) async {
    await tester.pumpWidget(HuseVpnApp(bridge: FakeBridge()));
    await tester.pumpAndSettle();
    expect(find.text('湘科院小助手'), findsOneWidget);
    expect(find.text('一键连接'), findsOneWidget);
    expect(find.text('未连接'), findsOneWidget);
    expect(find.text('网关地址'), findsOneWidget);
    expect(find.text('校园账号'), findsWidgets);
  });

  testWidgets('表单校验阻止空凭据连接', (tester) async {
    await tester.pumpWidget(HuseVpnApp(bridge: FakeBridge()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pump();
    expect(find.text('请输入主机:端口'), findsOneWidget);
    expect(find.text('请输入校园账号'), findsOneWidget);
    expect(find.text('请输入密码'), findsOneWidget);
  });

  testWidgets('状态可从未连接切换到已连接再断开', (tester) async {
    final bridge = FakeBridge();
    await tester.pumpWidget(HuseVpnApp(bridge: bridge));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, '网关地址'), '10.0.0.1:443');
    await tester.enterText(find.widgetWithText(TextFormField, '校园账号'), 'student');
    await tester.enterText(find.widgetWithText(TextFormField, '密码'), 'secret-password');
    await tester.ensureVisible(find.byKey(const Key('connect-button')));
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();
    expect(bridge.state, VpnStatus.connected);
    await tester.ensureVisible(find.byKey(const Key('connect-button')));
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();
    expect(bridge.state, VpnStatus.disconnected);
  });

  test('脱敏日志不会泄露密码或票据', () {
    final safe = redactForLog('password=secret-password ticket:abc123 10.20.30.40');
    expect(safe, isNot(contains('secret-password')));
    expect(safe, isNot(contains('abc123')));
    expect(safe, contains('[已脱敏]'));
    expect(safe, contains('10.20.30.***'));
  });
}


