// 引用快照链路测试（2026-11-30）
//
// 钉住「引用 = 文本快照」的四条边界：
//  1. 胶囊进输入区上方，**不进输入框文本**（快照与输入是两条通道）；
//  2. 单槽：再引用覆盖，✕ 清空；
//  3. 发送时逐行加 `> ` 拼成 Markdown 引用块，`\n\n` 接在用户原文前；
//  4. 「引用此回答」与「引用此气泡」只属于宝形态，工作会话不出现。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 造一轮：用户提问 + 助手回答（状态固定为已收场，避免「生成中」占位干扰）。
Map<String, Object?> _round(String id, String user, String answer) {
  return <String, Object?>{
    'id': id,
    'status': 'settled',
    'createdAt': '2026-11-30T10:00:00.000Z',
    'userMessage': <String, Object?>{'content': user},
    'assistantMessage': <String, Object?>{'content': answer},
    'processEvents': <Object?>[],
  };
}

/// 把快照塞进控制器并通知（模拟 openSession 异步落地）。
void _deliver(
  BridgeConnectionController controller,
  String sid,
  List<Map<String, Object?>> rounds,
) {
  controller.activeView = SessionView(
    sid: sid,
    phase: 'settled',
    rounds: rounds,
  );
  controller.notifyListeners();
}

/// 页面宿主（真实会话）。
Widget _host(BridgeConnectionController controller, String sid) {
  return MaterialApp(
    home: SessionDetailPage(controller: controller, sid: sid, title: '会话'),
  );
}

void main() {
  group('composeQuotedMessage（与 PC quoteDraft.consumeFor 同口径）', () {
    test('逐行加 > 前缀，块与原文之间空一行', () {
      expect(
        composeQuotedMessage('第一行\n第二行', '我的问题'),
        '> 第一行\n> 第二行\n\n我的问题',
      );
    });

    test('CRLF 先归一成 LF，避免 \\r 留在引用行尾', () {
      expect(
        composeQuotedMessage('第一行\r\n第二行', '我的问题'),
        '> 第一行\n> 第二行\n\n我的问题',
      );
    });

    test('无引用原样返回；原文为空只发引用块（不补多余空行）', () {
      expect(composeQuotedMessage('', '我的问题'), '我的问题');
      expect(composeQuotedMessage('   ', '我的问题'), '我的问题');
      expect(composeQuotedMessage('引用正文', ''), '> 引用正文');
      expect(composeQuotedMessage('引用正文', '   '), '> 引用正文');
    });
  });

  testWidgets('宝会话：引用胶囊出现 / 覆盖 / 清空，且不写进输入框', (
    WidgetTester tester,
  ) async {
    const String sid = 'assist-1';
    final BridgeConnectionController controller =
        BridgeConnectionController(store: null);
    controller.assistantSid = sid;
    await tester.pumpWidget(_host(controller, sid));
    await tester.pump();

    // 长答案用于验证摘要按 24 字截断（首行）。
    const String longAnswer = '这是一段很长的回答第一行需要被截断到二十四个字符之后省略号';
    _deliver(controller, sid, <Map<String, Object?>>[
      _round('r-1', '问题一', longAnswer),
      _round('r-2', '问题二', '第二条回答'),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 宝形态：每轮的用户气泡 footer 都有引用（与轮底「引用此回答」同判据）。
    expect(find.byTooltip('引用此气泡'), findsNWidgets(2));
    expect(find.byTooltip('复制本条'), findsNWidgets(2));
    expect(
      find.byKey(const ValueKey<String>('user-clock')),
      findsNWidgets(2),
      reason: '用户气泡 footer 的时间与轮底栏各自保留，不去重',
    );

    // 引用第一条回答。
    await tester.tap(find.byTooltip('引用此回答').first);
    await tester.pump();
    final String summaryA = '${longAnswer.substring(0, 24)}…';
    expect(find.text('引用：$summaryA'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('quote-capsule')), findsOneWidget);

    // 胶囊在输入框上方（不是塞进输入框）。
    expect(
      tester.getBottomLeft(find.byKey(const ValueKey<String>('quote-capsule'))).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(TextField)).dy),
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
      reason: '引用是快照，不得写进输入框文本（两条通道）',
    );

    // 单槽：再引用第二条 = 覆盖第一条。
    await tester.tap(find.byTooltip('引用此回答').last);
    await tester.pump();
    expect(find.text('引用：第二条回答'), findsOneWidget);
    expect(find.text('引用：$summaryA'), findsNothing);

    // ✕ 清空快照，输入框仍为空。
    await tester.tap(find.byKey(const ValueKey<String>('quote-capsule-remove')));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('quote-capsule')), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('工作会话：底栏不出「引用此回答」（只有整链复制）', (
    WidgetTester tester,
  ) async {
    const String sid = 'work-1';
    final BridgeConnectionController controller =
        BridgeConnectionController(store: null);
    // 宿主下发的宝指针是另一个会话：本页不是宝页，不得出现引用按钮。
    controller.assistantSid = 'assist-1';
    await tester.pumpWidget(_host(controller, sid));
    await tester.pump();
    _deliver(controller, sid, <Map<String, Object?>>[
      _round('r-1', '问题', '回答'),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byTooltip('引用此回答'), findsNothing);
    expect(find.byTooltip('引用此气泡'), findsNothing,
        reason: '工作会话用户气泡只保留复制与时间');
    expect(find.byTooltip('复制整轮问答'), findsOneWidget);
    expect(find.byTooltip('复制本条'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('user-clock')), findsOneWidget);
  });
}
