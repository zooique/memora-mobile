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
]) =>
    <String, Object?>{'type': type, 'seq': seq, 'ts': 't', 'payload': payload};

void main() {
  testWidgets('摘要按宿主口径统计思考 / 工具 / 失败', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcessTimeline(
            events: <Object?>[
              ev('thought', 1, <String, Object?>{'content': '想一下'}),
              ev('tool_start', 2, <String, Object?>{'toolCallId': 'c1', 'name': 'read_file'}),
              ev('tool_result', 3, <String, Object?>{'toolCallId': 'c1', 'ok': true}),
              ev('tool_start', 4, <String, Object?>{'toolCallId': 'c2', 'name': 'run_command'}),
              ev('tool_result', 5, <String, Object?>{'toolCallId': 'c2', 'ok': false}),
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
              ev('tool_start', 1, <String, Object?>{'toolCallId': 'c1', 'name': 'read_file'}),
              ev('tool_result', 2, <String, Object?>{'toolCallId': 'c1', 'ok': true}),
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
              ev('tool_start', 1, <String, Object?>{'toolCallId': 'c1', 'name': 'run_command'}),
              ev(
                'tool_result',
                2,
                <String, Object?>{'toolCallId': 'c1', 'ok': false, 'blocked': true},
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.textContaining('1 拦下'), findsOneWidget);
    expect(find.textContaining('失败'), findsNothing);
  });
}
