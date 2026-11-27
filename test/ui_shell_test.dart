/// App 外壳的组件测试：单主页结构 + 设置页路由 + 契约自检链路。
///
/// 为什么必须有：壳是 2026-11-27 新增、2026-11-28 由「双 tab」改成「单主页 + 路由」的面。
/// 肉眼点一次不算验证；把导航结构与自检链路固化成可重复判据，改坏就红。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/app.dart';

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
    await tester.tap(find.text('运行自检'));
    await tester.pumpAndSettle();

    expect(find.textContaining('契约层 OK'), findsOneWidget);
  });
}
