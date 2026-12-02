// 新会话标题落定测试（2026-11-28）
//
// 真源：内核 SessionNamer 在首轮后异步写 autoName，桥没有标题推送帧；
// 手机只重拉宿主 session_list_ok，标题真源始终是宿主列表。本文件钉三件事：
// ① 落定即停（不无限轮询）；② 额度用尽必停（有界）；③ 未登记的会话零调度（不带伤）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/contract/frame.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';
import 'package:memora_mobile/src/ui/session_naming_probe.dart';

/// 一张最小列表应答（只有一条会话）。
SessionListOkFrame _list(String sid, String title) {
  return SessionListOkFrame(
    sessions: <SessionSummary>[
      SessionSummary(
        sessionId: sid,
        title: title,
        updatedAt: '2026-11-28T15:00:00.000Z',
        messageCount: 1,
        origin: 'user',
        lastOutcome: null,
      ),
    ],
    archivedIds: const <String>[],
    assistantSid: null,
  );
}

/// 三次等长时刻表（测试里由 tester.pump 推进，不引入额外依赖）。
List<Duration> get _fastSchedule => const <Duration>[
  Duration(seconds: 1),
  Duration(seconds: 1),
  Duration(seconds: 1),
];

void main() {
  testWidgets('标题脱离占位即停：列表原样落地，不再多拉一次', (WidgetTester tester) async {
    int reads = 0;
    final List<String> landed = <String>[];
    final SessionNamingProbe probe = SessionNamingProbe(
      readList: () async {
        reads += 1;
        return _list('s1', reads < 2 ? '新会话 15:00' : '整理周报');
      },
      onList: (SessionListOkFrame list) =>
          landed.add(list.sessions.first.title),
      delays: _fastSchedule,
    );

    probe.track('s1', '新会话 15:00');
    probe.start('s1');
    await tester.pump(const Duration(seconds: 1));
    expect(reads, 1);
    expect(landed, <String>['新会话 15:00']);

    await tester.pump(const Duration(seconds: 1));
    expect(reads, 2);
    expect(landed, <String>['新会话 15:00', '整理周报']);

    // 落定后再推进多个时刻表窗口：不产生第三次读取
    await tester.pump(const Duration(seconds: 10));
    expect(reads, 2);
    probe.dispose();
  });

  testWidgets('三次仍是占位必停：额度用尽不无限轮询', (WidgetTester tester) async {
    int reads = 0;
    final SessionNamingProbe probe = SessionNamingProbe(
      readList: () async {
        reads += 1;
        return _list('s1', '新会话 15:00');
      },
      onList: (SessionListOkFrame list) {},
      delays: _fastSchedule,
    );

    probe.track('s1', '新会话 15:00');
    probe.start('s1');
    for (int i = 0; i < 3; i += 1) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(reads, 3);
    await tester.pump(const Duration(seconds: 30));
    expect(reads, 3);
    probe.dispose();
  });

  testWidgets('未登记的会话零调度；撤销后不再读取', (WidgetTester tester) async {
    int reads = 0;
    final SessionNamingProbe probe = SessionNamingProbe(
      readList: () async {
        reads += 1;
        return _list('s1', '整理周报');
      },
      onList: (SessionListOkFrame list) {},
      delays: const <Duration>[Duration(seconds: 1)],
    );

    // 普通会话发消息不走探针（只跟踪本端新建）
    probe.start('not-tracked');
    await tester.pump(const Duration(seconds: 5));
    expect(reads, 0);

    probe.track('s1', '新会话 15:00');
    probe.start('s1');
    probe.cancel('s1');
    await tester.pump(const Duration(seconds: 5));
    expect(reads, 0);
    probe.dispose();
  });

  testWidgets('详情页标题跟随宿主列表：不返回也自动更新', (WidgetTester tester) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    controller.sessions = <SessionSummary>[
      SessionSummary(
        sessionId: 's1',
        title: '新会话 15:00',
        updatedAt: '2026-11-28T15:00:00.000Z',
        messageCount: 1,
        origin: 'user',
        lastOutcome: null,
      ),
    ];
    controller.activeView = SessionView(
      sid: 's1',
      phase: 'idle',
      rounds: <Map<String, Object?>>[],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SessionDetailPage(
          controller: controller,
          sid: 's1',
          title: '新会话 15:00',
        ),
      ),
    );
    expect(find.text('新会话 15:00'), findsWidgets);

    // 模拟宿主列表落定后的新标题（探针把整张列表交给控制器）
    controller.sessions = <SessionSummary>[
      SessionSummary(
        sessionId: 's1',
        title: '整理周报',
        updatedAt: '2026-11-28T15:01:00.000Z',
        messageCount: 1,
        origin: 'user',
        lastOutcome: null,
      ),
    ];
    controller.notifyListeners();
    await tester.pump();
    expect(find.text('整理周报'), findsWidgets);
    controller.dispose();
  });
}
