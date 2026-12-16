/// 过程时间线的渲染判据测试（2026-11-28）
///
/// 只钉三件「用户会看错」的事：
///   1. 摘要计数与宿主口径一致（思考段数 / 工具次数 / 失败数）
///   2. 默认收起，点开才出明细（手机一屏容不下全铺）
///   3. `blocked`（被拦下未执行）不算执行失败——与宿主 `processFlowModel` 同口径
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/process_timeline.dart';

/// 构造一条最小过程事件。
Map<String, Object?> ev(
  String type,
  int seq, [
  Map<String, Object?> payload = const <String, Object?>{},
]) => <String, Object?>{
  'type': type,
  'seq': seq,
  'ts': 't',
  'payload': payload,
};

void main() {
  testWidgets('摘要按宿主口径统计思考 / 工具 / 失败', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('thought', 1, <String, Object?>{'content': '想一下'}),
              ev('tool_start', 2, <String, Object?>{
                'toolCallId': 'c1',
                'name': 'read_file',
              }),
              ev('tool_result', 3, <String, Object?>{
                'toolCallId': 'c1',
                'ok': true,
              }),
              ev('tool_start', 4, <String, Object?>{
                'toolCallId': 'c2',
                'name': 'run_command',
              }),
              ev('tool_result', 5, <String, Object?>{
                'toolCallId': 'c2',
                'ok': false,
              }),
            ],
          ),
        ),
      ),
    );
    expect(find.textContaining('思考 1 段'), findsOneWidget);
    expect(find.textContaining('工具 2 次'), findsOneWidget);
    expect(find.textContaining('1 失败'), findsOneWidget);
  });

  testWidgets('默认收起不显示明细；点开后出现工具名与状态', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('tool_start', 1, <String, Object?>{
                'toolCallId': 'c1',
                'name': 'read_file',
              }),
              ev('tool_result', 2, <String, Object?>{
                'toolCallId': 'c1',
                'ok': true,
              }),
            ],
          ),
        ),
      ),
    );
    // 收起态：只有摘要，没有工具名
    expect(find.textContaining('read_file'), findsNothing);
    await tester.tap(find.textContaining('工具 1 次'));
    await tester.pump();
    expect(find.textContaining('read_file'), findsOneWidget);
    expect(find.textContaining('成功'), findsOneWidget);
  });

  testWidgets('blocked 计为「拦下」而不是失败', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('tool_start', 1, <String, Object?>{
                'toolCallId': 'c1',
                'name': 'run_command',
              }),
              ev('tool_result', 2, <String, Object?>{
                'toolCallId': 'c1',
                'ok': false,
                'blocked': true,
              }),
            ],
          ),
        ),
      ),
    );
    expect(find.textContaining('1 拦下'), findsOneWidget);
    expect(find.textContaining('失败'), findsNothing);
  });

  testWidgets('搜索失败证据在明细里明示，但不改工具成功 / 失败计数',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('tool_start', 1, <String, Object?>{
                'toolCallId': 'c1',
                'name': 'web_search',
              }),
              ev('tool_result', 2, <String, Object?>{
                'toolCallId': 'c1',
                'ok': true,
                'summary': '网络搜索暂不可用',
              }),
            ],
            degradedSearchCount: 1,
          ),
        ),
      ),
    );
    // 证据警告在展开后的过程区；摘要仍只有一次工具，不得凭空多算失败。
    expect(find.textContaining('失败'), findsNothing);
    await tester.tap(find.textContaining('工具 1 次'));
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('process-search-degraded')),
      findsOneWidget,
    );
    expect(find.textContaining('未产生搜索结果'), findsOneWidget);
    expect(find.textContaining('[成功]'), findsOneWidget);
    expect(find.textContaining('1 失败'), findsNothing);
  });

  testWidgets('只有 narrate 时如实报事件条数，不显示 0 条', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('narrate', 1, <String, Object?>{'content': '我先看看'}),
            ],
          ),
        ),
      ),
    );
    expect(find.textContaining('1 条过程记录'), findsOneWidget);
    expect(find.textContaining('0 条'), findsNothing);
  });

  testWidgets('进行中的工具进折叠摘要', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('tool_start', 1, <String, Object?>{
                'toolCallId': 'c1',
                'name': 'read_file',
              }),
            ],
          ),
        ),
      ),
    );
    expect(find.textContaining('正在执行 read_file'), findsOneWidget);
  });

  testWidgets('出错 / 中断原因进明细（不再只说「停了」）', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('error', 1, <String, Object?>{
                'message': '连接被重置',
                'category': 'connection',
              }),
              ev('aborted', 2, <String, Object?>{
                'reason': 'x',
                'stopReason': 'user',
              }),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.textContaining('2 条过程记录'));
    await tester.pump();
    expect(find.textContaining('出错'), findsOneWidget);
    expect(find.textContaining('连接错误：连接被重置'), findsOneWidget);
    expect(find.textContaining('中断'), findsOneWidget);
    expect(find.textContaining('用户停止'), findsOneWidget);
  });

  testWidgets('任务项块：终态 + 快照后 boundary 置为进行中', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('plan_snapshot', 1, <String, Object?>{
                'items': <Object?>[
                  <String, Object?>{'planItemId': 'p1', 'status': 'done'},
                  <String, Object?>{'planItemId': 'p2', 'status': 'pending'},
                ],
              }),
              ev('plan_item_boundary', 2, <String, Object?>{
                'planItemId': 'p2',
                'title': '写测试',
              }),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.textContaining('2 条过程记录'));
    await tester.pump();
    expect(find.text('任务项'), findsOneWidget);
    expect(find.text('写测试'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.text('进行中'), findsOneWidget);
  });

  testWidgets('工具行点开显示命令原文（run_command）', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('tool_start', 1, <String, Object?>{
                'toolCallId': 'c1',
                'name': 'run_command',
                'args': '{"command":"npm test"}',
              }),
              ev('tool_result', 2, <String, Object?>{
                'toolCallId': 'c1',
                'ok': true,
                'summary': '通过',
              }),
            ],
          ),
        ),
      ),
    );
    // 先展开过程时间线，再展开工具行
    await tester.tap(find.textContaining('工具 1 次'));
    await tester.pump();
    await tester.tap(find.textContaining('run_command'));
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is SelectableText && widget.data == 'npm test',
      ),
      findsOneWidget,
    );
  });

  testWidgets('长文本参数只报字符数（write_file.content）', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('tool_start', 1, <String, Object?>{
                'toolCallId': 'c1',
                'name': 'write_file',
                'args': '{"path":"a.md","content":"abcdef"}',
              }),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.textContaining('工具 1 次'));
    await tester.pump();
    await tester.tap(find.textContaining('[进行中]'));
    await tester.pump();
    expect(find.textContaining('6 字符'), findsOneWidget);
    // 不把整段内容铺到屏幕上
    expect(find.textContaining('abcdef'), findsNothing);
  });
}
