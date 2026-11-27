/// App 壳的组件测试：双 tab 结构 + 设置页契约自检链路。
///
/// 为什么必须有：壳是 2026-11-27 新增的面，肉眼点一次不算验证；
/// 把它固化成可重复判据——改坏 tab 结构或自检链路会直接红。
/// 注意：`IndexedStack` 会把两个页面都建在树上，所以「当前显示哪页」只能读
/// `IndexedStack.index`，不能用 `find.text` 是否存在来判断。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/app.dart';

void main() {
  testWidgets('双 tab 存在且可切换', (WidgetTester tester) async {
    await tester.pumpWidget(const MemoraMobileApp());

    // 初始应停在「会话」页（index 0）。
    final IndexedStack initial =
        tester.widget<IndexedStack>(find.byType(IndexedStack));
    expect(initial.index, 0);

    // 点底部「设置」图标切页。
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    final IndexedStack switched =
        tester.widget<IndexedStack>(find.byType(IndexedStack));
    expect(switched.index, 1);
  });

  testWidgets('设置页契约自检跑通', (WidgetTester tester) async {
    await tester.pumpWidget(const MemoraMobileApp());
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    // 点「运行自检」，应以真实解析结果上屏。
    await tester.tap(find.text('运行自检'));
    await tester.pumpAndSettle();

    expect(find.textContaining('契约层 OK'), findsOneWidget);
  });
}
