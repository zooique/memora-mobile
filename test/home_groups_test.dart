// 主页会话三档测试（2026-11-28）
//
// 判据来源：PC `historyMenuView.groupOfSession` 的 hosted > archived > recent 优先级；
// 手机端由 `session_groups.dart` 单点收口。这里锁住两件事：
//  1. 分区互斥且总数守恒（同一 hosted 会话即使被标留存，也不在留存区跳来跳去）；
//  2. 三 tab 互斥切视图，默认会话记录，留存档条目（含待审批角标）切过去才出现。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/contract/frame.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/home_page.dart';
import 'package:memora_mobile/src/ui/session_groups.dart';

/// 造一条会话摘要（只填分区与展示所需字段）。
SessionSummary _session(String id, {String? origin, int? pendingConfirmCount}) {
  return SessionSummary(
    sessionId: id,
    title: '会话 $id',
    updatedAt: '2026-11-28T10:00:00.000Z',
    messageCount: 0,
    origin: origin,
    lastOutcome: null,
    pendingConfirmCount: pendingConfirmCount,
  );
}

/// 主页宿主（空设置回调：本测试不进设置）。
Widget _host(BridgeConnectionController controller) {
  return MaterialApp(
    home: HomeView(controller: controller, onOpenSettings: () {}),
  );
}

void main() {
  test('分区判据：hosted > archived > recent，三组互斥且总数守恒', () {
    final SessionGrouped groups = partitionSessions(
      <SessionSummary>[
        _session('h1', origin: 'hosted'), // 同时被标留存，仍归 hosted
        _session('a1'),
        _session('r1'),
      ],
      <String>{'h1', 'a1'},
    );
    expect(groups.hosted.map((SessionSummary s) => s.sessionId), <String>[
      'h1',
    ]);
    expect(groups.archived.map((SessionSummary s) => s.sessionId), <String>[
      'a1',
    ]);
    expect(groups.recent.map((SessionSummary s) => s.sessionId), <String>[
      'r1',
    ]);
    expect(
      groups.recent.length + groups.archived.length + groups.hosted.length,
      3,
      reason: '三档互斥，条目不能丢也不能重复',
    );
  });

  testWidgets('三 tab 互斥切换：默认会话记录，切档才看到该档与角标', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    controller.sessions = <SessionSummary>[
      _session('r1'),
      _session('a1', pendingConfirmCount: 2),
      _session('h1', origin: 'hosted'),
    ];
    controller.archivedIds = <String>{'a1'};
    await tester.pumpWidget(_host(controller));

    // 默认档 = 会话记录：只看到 r1，留存档与助手档的条目都不出现。
    expect(find.text('会话记录 1'), findsOneWidget);
    expect(find.text('留存区 1'), findsOneWidget);
    expect(find.text('宝派发的 1'), findsOneWidget);
    expect(find.text('会话 r1'), findsOneWidget);
    expect(find.text('会话 a1'), findsNothing);
    expect(find.text('会话 h1'), findsNothing);

    // 切到留存区：只看到 a1 及其待审批角标；其他两档条目不出现。
    await tester.tap(find.text('留存区 1'));
    await tester.pump();
    expect(find.text('会话 a1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('会话 r1'), findsNothing);
    expect(find.text('会话 h1'), findsNothing);

    // 切到助手档：只看到 hosted 条目；留存条目退出。
    await tester.tap(find.text('宝派发的 1'));
    await tester.pump();
    expect(find.text('会话 h1'), findsOneWidget);
    expect(find.text('会话 a1'), findsNothing);
  });
}
