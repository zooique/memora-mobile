// 提问卡渲染测试（2026-11-28）
//
// 钉住五件事，都是真机上踩过 / 容易静默出错的：
//  1. `initState` 不得访问未初始化的 `late` 控制器——曾导致提问数据一到就抛
//     LateInitializationError，整页冻结、后退触发框架断言红屏；
//  2. 多题时卡片必须限高、题目区内部滚动，「提交回答」始终可点到
//     （否则按钮被挤出屏幕，用户无法提交）；
//  3. 有选项时也始终提供自由输入（与 PC 端同口径），缺答时提交按钮禁用；
//  4. 作答状态只在题目序列变化时重建——同序列重建组件不得清掉用户已填内容；
//  5. 换一组提问时题目区回到顶部（元素复用会带着上一次的滚动偏移）。
import 'package:flutter_test/flutter_test.dart';
// 与 lib 同一套 widget 包（本项目用 material_ui，混用 flutter/material 会缺 localizations）
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/contract/frame.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 把提问卡放在底部（与真实页面同构：卡片贴输入区，上方是正文区）。
Widget _host(
  List<PendingQuestion> questions, {
  ValueChanged<List<String>>? onSubmit,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Column(
        children: <Widget>[
          const Expanded(child: SizedBox()),
          QuestionCard(
            questions: questions,
            onSubmit: onSubmit ?? (List<String> _) {},
          ),
        ],
      ),
    ),
  );
}

/// 构造一道提问。
PendingQuestion _question(
  int index, {
  List<String> options = const <String>[],
  bool allowCustom = true,
}) {
  return PendingQuestion(
    slot: 'slot-$index',
    question: '问题 $index',
    options: options,
    allowCustom: allowCustom,
  );
}

/// 「提交回答」当前是否可点（禁用 = 仍有题未答）。
bool _submitEnabled(WidgetTester tester) {
  final FilledButton button = tester.widget<FilledButton>(
    find.widgetWithText(FilledButton, '提交回答'),
  );
  return button.onPressed != null;
}

/// 题目区自己的滚动体。
///
/// 只认 `question-scroll` 子树里的那个：每题还有 TextField 各自的 Scrollable，
/// 按类型全局找会命中多个（`Bad state: Too many elements`）；
/// `.first` 按前序遍历恒取外层那个 SingleChildScrollView。
Finder _questionScroll() {
  return find
      .descendant(
        of: find.byKey(const ValueKey<String>('question-scroll')),
        matching: find.byType(Scrollable),
      )
      .first;
}

void main() {
  testWidgets('单题：有选项时仍提供自由输入，选完可提交', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(<PendingQuestion>[
        _question(1, options: <String>['A. 甲', 'B. 乙']),
      ]),
    );

    // 关键回归：initState 不再抛异常（曾整页冻结）
    expect(tester.takeException(), isNull);
    expect(find.text('PC 端在等你回答'), findsOneWidget);
    // allowCustom=true ⇒ 选项之外还有输入框（不是「只能选 A/B」的假限制）
    expect(find.byType(TextField), findsOneWidget);

    // 未作答时提交按钮禁用
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '提交回答'))
          .onPressed,
      isNull,
    );

    await tester.tap(find.text('A. 甲'));
    await tester.pump();

    // 选中选项后启用提交
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '提交回答'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('ASK-ALLOWCUSTOM-ALIGN-1：allowCustom=false + 有选项 ⇒ 只认点选（无输入框、提交不自填）', (
    WidgetTester tester,
  ) async {
    List<String>? submitted;
    await tester.pumpWidget(
      _host(
        <PendingQuestion>[
          _question(1, options: <String>['A. 甲', 'B. 乙'], allowCustom: false),
        ],
        onSubmit: (List<String> answers) => submitted = answers,
      ),
    );
    expect(tester.takeException(), isNull);
    // 与 PC 端同判据：不给输入框，也不留「能自填」的假象
    expect(find.byType(TextField), findsNothing);
    // 引导口吻，不是「只能…」的限制口吻（与 PC 端占位同口径，ASK-PLACEHOLDER-TONE-1）
    expect(find.text('点选上方选项即可作答'), findsOneWidget);
    expect(_submitEnabled(tester), isFalse);

    await tester.tap(find.text('B. 乙'));
    await tester.pump();
    expect(_submitEnabled(tester), isTrue);

    await tester.tap(find.text('提交回答'));
    await tester.pump();
    // 答案就是所选选项本身（不是输入框残留文本）
    expect(submitted, <String>['B. 乙']);
  });

  testWidgets('ASK-ALLOWCUSTOM-ALIGN-1 反向：allowCustom=false 但无选项 ⇒ 仍可自由输入', (
    WidgetTester tester,
  ) async {
    List<String>? submitted;
    await tester.pumpWidget(
      _host(
        <PendingQuestion>[_question(1, allowCustom: false)],
        onSubmit: (List<String> answers) => submitted = answers,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('点选上方选项即可作答'), findsNothing);

    await tester.enterText(find.byType(TextField), '甲方案更好');
    await tester.pump();
    expect(_submitEnabled(tester), isTrue);
    await tester.tap(find.text('提交回答'));
    await tester.pump();
    expect(submitted, <String>['甲方案更好']);
  });

  testWidgets('多题：卡片限高、题目区内部滚动、提交按钮始终可点', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(<PendingQuestion>[
        for (int index = 0; index < 8; index++) _question(index),
      ]),
    );
    expect(tester.takeException(), isNull);

    // 卡片高度不超过屏幕一半（限高生效）
    final double screenHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(
      tester.getSize(find.byType(QuestionCard)).height,
      lessThan(screenHeight * 0.5 + 2),
    );

    // 「提交回答」不能被挤出屏幕（固定在卡片底部）
    expect(find.text('提交回答').hitTestable(), findsOneWidget);

    // 最后一道题在初始视口外 ⇒ 题目区确实被限高并可滚动
    expect(find.text('问题 7').hitTestable(), findsNothing);
    await tester.scrollUntilVisible(
      find.text('问题 7'),
      100,
      scrollable: _questionScroll(),
    );
    await tester.pumpAndSettle();
    expect(find.text('问题 7').hitTestable(), findsOneWidget);
  });

  testWidgets('多题：全部作答才能提交，自由输入优先于所选选项', (WidgetTester tester) async {
    List<String>? submitted;
    await tester.pumpWidget(
      _host(<PendingQuestion>[
        _question(1, options: <String>['A. 甲', 'B. 乙']),
        _question(2),
      ], onSubmit: (List<String> answers) => submitted = answers),
    );

    // 只答第一题（选选项）：第二题空 ⇒ 仍禁用
    await tester.tap(find.text('A. 甲'));
    await tester.pump();
    expect(_submitEnabled(tester), isFalse);

    // 第二题用自由输入
    await tester.enterText(find.byType(TextField).at(1), '第二题的自由答案');
    await tester.pump();
    expect(_submitEnabled(tester), isTrue);

    // 第一题改用手填：自由输入覆盖已选选项（以用户最后写的为准，不悄悄回退到 A）
    await tester.enterText(find.byType(TextField).at(0), '第一题改用手填');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '提交回答'));
    await tester.pump();
    expect(submitted, <String>['第一题改用手填', '第二题的自由答案']);
  });

  testWidgets('题目序列变化才重建作答；同序列保留已填内容', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(<PendingQuestion>[
        _question(1, options: <String>['A. 甲']),
        _question(2),
      ]),
    );
    await tester.tap(find.text('A. 甲'));
    await tester.enterText(find.byType(TextField).at(1), '第二题');
    await tester.pump();
    expect(_submitEnabled(tester), isTrue);

    // 同 slot 序列（宿主重发同一组提问）⇒ 不得清掉用户已填内容
    await tester.pumpWidget(
      _host(<PendingQuestion>[
        _question(1, options: <String>['A. 甲']),
        _question(2),
      ]),
    );
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField).at(1)).controller?.text,
      '第二题',
    );
    expect(_submitEnabled(tester), isTrue);

    // slot 序列变了（换了一组新提问）⇒ 旧作答不得带进新题
    await tester.pumpWidget(
      _host(<PendingQuestion>[_question(11), _question(12)]),
    );
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField).at(1)).controller?.text,
      isEmpty,
    );
    expect(_submitEnabled(tester), isFalse);
  });

  testWidgets('换一组提问时题目区回到顶部', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(<PendingQuestion>[
        for (int index = 0; index < 8; index++) _question(index),
      ]),
    );
    // 先滚到最后一道题
    await tester.scrollUntilVisible(
      find.text('问题 7'),
      100,
      scrollable: _questionScroll(),
    );
    await tester.pumpAndSettle();
    expect(find.text('问题 0').hitTestable(), findsNothing);

    // 换一组题（slot 全变）：元素被复用，若不回顶会停在中间，看不到第一题
    await tester.pumpWidget(
      _host(<PendingQuestion>[
        for (int index = 0; index < 8; index++) _question(index + 10),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('问题 10').hitTestable(), findsOneWidget);
    expect(find.text('问题 17').hitTestable(), findsNothing);
  });
}
