// 草稿页语义测试（2026-11-28）
//
// 真机反馈引出的判据：手机「＋」选完角色后不能立刻在 PC 上落一个空会话，
// 必须先给草稿页，**首条消息发送时**才建会话（与 PC 对话面板「＋」的
// `DraftSessionController` 同语义）。本文件只钉「进入草稿页不产生任何会话事实」，
// 建会话之后的链路依赖真实宿主，归真机 / 联调验证。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 把草稿页放进最小可用宿主（MaterialApp 提供 MaterialLocalizations）。
Widget _host(BridgeConnectionController controller, {String? role}) {
  return MaterialApp(
    home: SessionDetailPage.draft(controller: controller, draftRole: role),
  );
}

void main() {
  testWidgets('进入草稿页不建会话：无视图、列表不增项、不显示加载态', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    await tester.pumpWidget(_host(controller, role: '共鸣小说家'));

    // 宿主上还没有这个会话：未订阅快照、会话列表也没多出一项
    expect(controller.activeView, isNull);
    expect(controller.sessions, isEmpty);
    // 草稿不是「正在载入」：转圈会把空白页误读成打开失败
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // 标题与角色都要可见（角色是用户刚选的输入，不是对 PC 落成值的断言）
    expect(find.text('新对话'), findsWidgets);
    expect(find.textContaining('共鸣小说家'), findsWidgets);
  });

  testWidgets('未连接时草稿页输入禁用，并说明原因', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    await tester.pumpWidget(_host(controller));

    final TextField field = tester.widget<TextField>(find.byType(TextField));
    expect(field.enabled, isFalse);
    expect(find.text('未连接 PC'), findsOneWidget);
  });
}
