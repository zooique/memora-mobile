// 正文长按选区回归（真机 bug：长按屏幕整屏糊一层白色遮罩）
//
// 现象：手机上长按助手正文 / Markdown 文件预览，整屏出现一层近白的灰面，点一下才消失。
// 根因：这些正文此前是 `MarkdownBody(selectable: true)`，它内部用的是 legacy
// `package:flutter/material.dart` 的 `SelectableText`；本仓 UI 全走 `material_ui`，
// legacy 选区工具栏要的 `MaterialLocalizations` 在树里不存在 ⇒ 长按即抛
// `No MaterialLocalizations found` ⇒ 选区浮层整片变成 `ErrorWidget`
// （release 底色 0xF0C0C0C0）＝ 用户看到的那层白面。
//
// 本文件钉两条：
//  1. 行为：material_ui 主题下长按 `SelectableMarkdown` 不抛异常，且弹出本仓工具栏；
//  2. 真源：`lib/` 里不许再出现 `selectable: true`（包的 legacy 选区链路）与
//     legacy `package:flutter/material.dart` 导入——两者任一回来，白遮罩就回来。
library;

import 'dart:io';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/selectable_markdown.dart';

void main() {
  testWidgets('长按可选中正文：不抛异常且弹出选区工具栏', (WidgetTester tester) async {
    // 手机竖屏视口：与真机同量级（1080×2400 @3x）。
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF4C6FFF),
          ),
          useMaterial3: true,
        ),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: SelectableMarkdown(
                data: '**加粗**正文，长按应能选中。\n\n- 列表一\n- 列表二',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byType(MarkdownBody)),
    );
    await tester.pump(const Duration(milliseconds: 600));
    // 长按成立这一刻：旧实现会在这里抛 No MaterialLocalizations found。
    expect(tester.takeException(), isNull);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // 工具栏归本仓（material_ui）所有：本地化 / 主题都随 app，不再走 legacy 链路。
    expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
  });

  test('lib 内不出现 legacy 选区链路（MarkdownBody 的 selectable / flutter/material 导入）', () {
    final List<String> offenders = <String>[];
    // 只看调用点：`MarkdownBody(... selectable ...)` 会把 legacy `flutter/material`
    // 的选区链路拉进树；本仓一律改用 `SelectableMarkdown`（material_ui 选区层）。
    final RegExp legacySelectable = RegExp(
      r'MarkdownBody\([^)]*selectable',
      dotAll: true,
    );
    final Iterable<File> sources = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'));
    for (final File file in sources) {
      final String text = file.readAsStringSync();
      final RegExpMatch? callSite = legacySelectable.firstMatch(text);
      if (callSite != null) {
        offenders.add('${file.path}: ${callSite.group(0)}');
      }
      // 直接导入 legacy material 库 = 另一条会漂回同名不同源的入口。
      if (text.contains("import 'package:flutter/material.dart'")) {
        offenders.add('${file.path}: import flutter/material');
      }
    }
    expect(offenders, isEmpty, reason: 'legacy 选区链路会把长按白遮罩带回来');
  });
}
