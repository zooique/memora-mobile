/// App 外壳的组件测试：单主页结构 + 设置页路由 + 契约自检链路。
///
/// 为什么必须有：壳是 2026-11-27 新增、2026-11-28 由「双 tab」改成「单主页 + 路由」的面。
/// 肉眼点一次不算验证；把导航结构与自检链路固化成可重复判据，改坏就红。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/app.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';

void main() {
  testWidgets('单主页：无底部导航栏，宝入口与设置路由都在', (WidgetTester tester) async {
    await tester.pumpWidget(const MemoraMobileApp());

    // 导航形态判据：没有底部 NavigationBar（tabbar 已退役）
    expect(find.byType(NavigationBar), findsNothing);
    // 主页两个必备入口：宝卡 + 设置图标
    expect(find.text('Memora 宝'), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
  });

  testWidgets('设置页路由可达，契约自检跑通', (WidgetTester tester) async {
    await tester.pumpWidget(const MemoraMobileApp());
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    // 点「运行自检」，应以真实解析结果上屏。
    // 设置页加卡后按钮可能在 viewport 外：ListView 懒构建（屏外子项未 build），
    // 先滚动到位再点，断言本身不变。
    final Finder runSelfTest = find.text('运行自检');
    for (int i = 0; i < 10 && runSelfTest.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(runSelfTest);
    await tester.pumpAndSettle();
    await tester.tap(runSelfTest);
    await tester.pumpAndSettle();

    expect(find.textContaining('契约层 OK'), findsOneWidget);
  });

  testWidgets('已连接时状态区显示当前端点（判断走 LAN 还是公网）', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    // 直接摆出「已连接 + 有档案」这一事实：状态区只读档案真源里的 endpoint
    controller.profile = const PairingProfile(
      host: '192.168.1.9',
      port: 41234,
      serverCertDerBase64: 'AAA',
      phoneFp: 'AAAA',
      deviceName: '测试机',
      clientCertPem:
          '-----BEGIN CERTIFICATE-----\nAA\n-----END CERTIFICATE-----\n',
      clientKeyPem:
          '-----BEGIN PRIVATE KEY-----\nAA\n-----END PRIVATE KEY-----\n',
      pairedAt: 0,
    );
    controller.status = BridgeConnectionStatus.connected;

    await tester.pumpWidget(MemoraMobileApp(controller: controller));

    expect(find.text('已连接'), findsOneWidget);
    expect(find.text('192.168.1.9:41234'), findsOneWidget);
  });
}
