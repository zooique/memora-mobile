// 本地化回归：中文机上系统文案（选区工具栏「复制 / 全选」）必须是中文
//
// 为什么钉：`MaterialApp` 不挂 `localizationsDelegates` 时，树里只有
// `DefaultMaterialLocalizations`（纯英文）——长按正文弹出的工具栏就是
// `Copy / Select all`，与全中文的 UI 不一致。
//
// 还有一条易错点：delegates 必须取 `material_ui` 自己那份
// `GlobalMaterialLocalizations`。换成 `flutter_localizations` 的旧版，产出的是
// legacy `package:flutter/material.dart` 的 `MaterialLocalizations`：与本仓
// `material_ui` 的类型同名不同源，挂上去等于没挂（长按白遮罩那条 bug 的同一个坑）。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/app.dart';

void main() {
  testWidgets('系统语言 zh-CN：选区工具栏文案走中文', (WidgetTester tester) async {
    tester.platformDispatcher.localesTestValue = const <Locale>[
      Locale('zh', 'CN'),
    ];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);

    await tester.pumpWidget(const MemoraMobileApp());
    await tester.pump();

    final BuildContext context = tester.element(find.byType(Scaffold).first);
    final MaterialLocalizations l10n = MaterialLocalizations.of(context);
    // 这两个就是真机上长按正文时工具栏上的两句文案。
    expect(l10n.copyButtonLabel, '复制');
    expect(l10n.selectAllButtonLabel, '全选');
  });

  testWidgets('根 MaterialApp 挂的是 material_ui 的代理，且 zh-CN 排第一', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MemoraMobileApp());

    final MaterialApp app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(
      app.localizationsDelegates,
      contains(GlobalMaterialLocalizations.delegate),
      reason: '缺这份代理 ⇒ 系统文案退回纯英文 DefaultMaterialLocalizations',
    );
    expect(app.supportedLocales.first, const Locale('zh', 'CN'));
  });
}
