// 会话详情页滚动行为测试（2026-11-28）
//
// 三条真机反馈落成的判据：
//  1. 打开会话（快照落地）默认拉到底部——但只拉一次，生成中的增量不得把翻历史的
//     用户拽回底部；
//  2. 用户翻离底部时，「一键到底」按钮显形；在底部时它是死键，必须隐藏；
//  3. 点按钮回到底部后按钮消失。
//
// 时序按真实桥：页面 initState 调 openSession → 无 client 先建空 view；测试随后塞入
// 带轮次的快照并 notifyListeners，模拟异步 snapshot 落地。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 造一段足够长的正文，保证单轮就能撑出可滚动的列表。
Map<String, Object?> _longRound(String id) {
  return <String, Object?>{
    'id': id,
    'status': 'settled',
    'userMessage': <String, Object?>{'content': '提问 $id'},
    'assistantMessage': <String, Object?>{
      'content': List<String>.generate(40, (int i) => '第 $i 行正文').join('\n\n'),
    },
    'processEvents': <Object?>[],
  };
}

/// 塞入快照并通知（模拟 openSession 异步落地）。
void _deliverSnapshot(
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

/// 页面宿主（真实会话，sid 固定）。
Widget _host(BridgeConnectionController controller, String sid) {
  return MaterialApp(
    home: SessionDetailPage(controller: controller, sid: sid, title: '测试会话'),
  );
}

void main() {
  testWidgets('快照落地后自动定位到底部（一次性），增量不把用户拽回', (WidgetTester tester) async {
    const String sid = 's-1';
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    await tester.pumpWidget(_host(controller, sid));
    await tester.pump();

    // 快照落地：10 轮长正文 ⇒ 列表远超一屏。
    _deliverSnapshot(
      controller,
      sid,
      List<Map<String, Object?>>.generate(10, (int i) => _longRound('r-$i')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350)); // 等 postFrame + 布局

    final ScrollController listController = tester
        .widget<ListView>(
          find.byKey(const ValueKey<String>('session-rounds-scroll')),
        )
        .controller!;
    final ScrollPosition scrollable = listController.position;
    expect(scrollable.pixels, greaterThan(0), reason: '快照落地后应瞬移到底部，而不是停在顶部');
    expect(
      scrollable.pixels,
      closeTo(scrollable.maxScrollExtent, 1.0),
      reason: '初次定位应精确落在底部',
    );

    // 用户翻回顶部：新增量到达时不应把位置拽回底部（snap 每会话只做一次）。
    scrollable.jumpTo(0);
    await tester.pump();
    controller.activeView!.rounds.add(_longRound('r-new'));
    controller.notifyListeners();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(scrollable.pixels, lessThan(200), reason: '增量不得反复强制拉回底部，否则翻历史被拽走');
  });

  test('快照只留尾部 60 轮（对齐 PC historyLoad），更早的不下发到渲染层', () {
    final List<Map<String, Object?>> all = List<Map<String, Object?>>.generate(
      65,
      (int i) => <String, Object?>{'id': 'r-$i'},
    );
    final List<Map<String, Object?>> window = recentRoundsWindow(all);
    expect(window.length, 60);
    expect(window.first['id'], 'r-5', reason: '窗口起点应是第 6 轮，前面的被丢弃');
    expect(window.last['id'], 'r-64');
    expect(all.length, 65, reason: '纯函数不改入参');

    // 未超限整段返回（仍是拷贝，不与快照共享可变引用）
    final List<Map<String, Object?>> short = recentRoundsWindow(
      all.sublist(0, 3),
    );
    expect(short.map((Map<String, Object?> r) => r['id']).toList(), <String>[
      'r-0',
      'r-1',
      'r-2',
    ]);
  });

  testWidgets('一键到底：翻离底部才显形，点击后回底并消失', (WidgetTester tester) async {
    const String sid = 's-2';
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    await tester.pumpWidget(_host(controller, sid));
    await tester.pump();
    _deliverSnapshot(
      controller,
      sid,
      List<Map<String, Object?>>.generate(10, (int i) => _longRound('r-$i')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 已经在底部：按钮是死键，不应显示。
    final Finder fab = find.byType(FloatingActionButton);
    expect(fab, findsNothing);

    // 翻到顶部：按钮显形。
    final ScrollController listController = tester
        .widget<ListView>(
          find.byKey(const ValueKey<String>('session-rounds-scroll')),
        )
        .controller!;
    final ScrollPosition scrollable = listController.position;
    scrollable.jumpTo(0);
    await tester.pump();
    expect(fab, findsOneWidget);

    // 点击 → 动画滚到底 → 按钮消失。
    await tester.tap(fab);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(
      scrollable.pixels,
      closeTo(scrollable.maxScrollExtent, 1.0),
      reason: '点按钮应滚到最底部',
    );
    expect(fab, findsNothing, reason: '回到底部后按钮应消失（不再是可点的死键）');
  });
}
