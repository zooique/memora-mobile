// 宝任务页与会话切换守卫测试（2026-11-30）
//
// 锁定三件事：
//  1. 任务页只消费 `partitionSessions().hosted`，不拉新数据、不混入其它档；
//  2. 「宝任务」入口只在当前页 sid == 宿主下发的 assistantSid 时出现；
//  3. 单槽 activeView 被别的会话占用时，详情页不渲染别人的视图；
//     关闭时按 sid 校验，返回后按本页 sid 重新订阅。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/contract/frame.dart';
import 'package:memora_mobile/src/ui/assistant_tasks_page.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 造一条会话摘要（只填分区与展示所需字段）。
SessionSummary _session(
  String id, {
  String? origin,
  int? pendingConfirmCount,
}) {
  return SessionSummary(
    sessionId: id,
    title: '任务 $id',
    updatedAt: '2026-11-30T10:00:00.000Z',
    messageCount: 0,
    origin: origin,
    lastOutcome: null,
    pendingConfirmCount: pendingConfirmCount,
  );
}

/// 任务页宿主。
Widget _tasksHost(BridgeConnectionController controller) {
  return MaterialApp(home: AssistantTasksPage(controller: controller));
}

void main() {
  testWidgets('宝任务页只列出 hosted 档，名片卡只用现有真源', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    controller.sessions = <SessionSummary>[
      _session('h1', origin: 'hosted'),
      _session('r1'),
      _session('a1'),
    ];
    controller.archivedIds = <String>{'a1'};

    await tester.pumpWidget(_tasksHost(controller));

    // 名片卡：宝的身份名 + 连接状态（默认未连接）；没有编造 No.001 / IM 连接。
    expect(find.text('Memora 宝'), findsOneWidget);
    expect(find.text('未连接'), findsOneWidget);
    // 只展示 hosted 档；会话记录与留存档不混入。
    expect(find.text('宝派发的任务 1'), findsOneWidget);
    expect(find.text('任务 h1'), findsOneWidget);
    expect(find.text('任务 r1'), findsNothing);
    expect(find.text('任务 a1'), findsNothing);
  });

  testWidgets('宝任务入口只在宝会话出现', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    controller.assistantSid = 'assist-1';

    await tester.pumpWidget(
      MaterialApp(
        home: SessionDetailPage(
          controller: controller,
          sid: 'assist-1',
          title: 'Memora 宝',
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('宝任务'), findsOneWidget);
  });

  testWidgets('工作会话页没有宝任务入口', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    controller.assistantSid = 'assist-1';

    await tester.pumpWidget(
      MaterialApp(
        home: SessionDetailPage(
          controller: controller,
          sid: 'work-1',
          title: '工作会话',
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('宝任务'), findsNothing);
  });

  testWidgets('详情页 sid 守卫：不渲染别的会话的视图', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    // 单槽 activeView 已被别的会话占用（模拟任务会话刚打开 / 尚未清空）。
    controller.activeView = SessionView(
      sid: 'other',
      phase: 'idle',
      rounds: <Map<String, Object?>>[],
    )..error = '别人的会话错误';

    await tester.pumpWidget(
      MaterialApp(
        home: SessionDetailPage(
          controller: controller,
          sid: 'mine',
          title: '我的会话',
        ),
      ),
    );

    // 本页 sid 与 activeView 不一致 ⇒ 按「未载入」渲染，绝不把别人的错误/轮次画上来。
    expect(find.text('别人的会话错误'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  test('closeSession 带 sid 校验：不误清新会话的视图', () async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );

    await controller.openSession('a');
    expect(controller.activeView?.sid, 'a');

    // 无关页面迟到关闭：不能清掉当前视图。
    controller.closeSession('b');
    expect(controller.activeView?.sid, 'a');

    // 目标 sid 匹配才清。
    controller.closeSession('a');
    expect(controller.activeView, isNull);
  });

  testWidgets('从宝任务页返回后按本页 sid 重新订阅', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    controller.assistantSid = 'assist-1';

    await tester.pumpWidget(
      MaterialApp(
        home: SessionDetailPage(
          controller: controller,
          sid: 'assist-1',
          title: 'Memora 宝',
        ),
      ),
    );
    await tester.pump();
    expect(controller.activeView?.sid, 'assist-1');

    // 模拟任务页里的详情关闭后把单槽 activeView 清空。
    controller.closeSession('assist-1');
    expect(controller.activeView, isNull);

    await tester.tap(find.byTooltip('宝任务'));
    await tester.pumpAndSettle();
    expect(find.text('宝任务'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();

    // 返回宝对话：必须重新订阅本页 sid，而不是停在空态。
    expect(controller.activeView?.sid, 'assist-1');
  });
}
