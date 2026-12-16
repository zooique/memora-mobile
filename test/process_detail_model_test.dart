// 过程展示模型测试（2026-11-29）
//
// 只钉「会看错 / 会造假」的判据，与宿主 processFlowModel / toolCardBody 同口径：
//  1. blocked 是「拦下」不算失败；delegate 四态只有 failed 算失败；
//  2. 摘要兜底不拿工具结果数冒充全部事件（只有 narrate 时不能说 0 条）；
//  3. 长文本参数只报字数，命令 / 原始参数按上限截断。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/src/ui/process_detail_model.dart';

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
  group('summarizeProcess', () {
    test('没有思考 / 工具时如实报事件总条数，不报 0 条', () {
      final ProcessSummary summary = summarizeProcess(<Object?>[
        ev('narrate', 1, <String, Object?>{'content': '我先看看'}),
      ]);
      expect(summary.text, '1 条过程记录');
    });

    test('思考按 step 去重计数（同 step 多碎片算一段）', () {
      final ProcessSummary summary = summarizeProcess(<Object?>[
        ev('thought', 1, <String, Object?>{'content': 'a', 'stepIndex': 0}),
        ev('thought', 2, <String, Object?>{'content': 'b', 'stepIndex': 0}),
        ev('thought', 3, <String, Object?>{'content': 'c', 'stepIndex': 1}),
      ]);
      expect(summary.text, '思考 2 段');
    });

    test('进行中的工具进摘要（最后一个未配对 tool_start）', () {
      final ProcessSummary summary = summarizeProcess(<Object?>[
        ev('tool_start', 1, <String, Object?>{
          'toolCallId': 'c1',
          'name': 'read_file',
        }),
      ]);
      expect(summary.text, contains('正在执行 read_file'));
    });

    test('blocked 计为拦下，不计失败', () {
      final ProcessSummary summary = summarizeProcess(<Object?>[
        ev('tool_start', 1, <String, Object?>{
          'toolCallId': 'c1',
          'name': 'run_command',
        }),
        ev('tool_result', 2, <String, Object?>{
          'toolCallId': 'c1',
          'ok': false,
          'blocked': true,
        }),
      ]);
      expect(summary.text, contains('1 拦下'));
      expect(summary.text, isNot(contains('失败')));
    });

    test('delegate 四态：incomplete 不算失败，failed 算失败', () {
      final ProcessSummary incomplete = summarizeProcess(<Object?>[
        ev('tool_start', 1, <String, Object?>{
          'toolCallId': 'c1',
          'name': 'delegate_task',
        }),
        ev('tool_result', 2, <String, Object?>{
          'toolCallId': 'c1',
          'ok': false,
          'delegate': <String, Object?>{'terminal': 'incomplete'},
        }),
      ]);
      expect(incomplete.text, isNot(contains('失败')));

      final ProcessSummary failed = summarizeProcess(<Object?>[
        ev('tool_start', 1, <String, Object?>{
          'toolCallId': 'c1',
          'name': 'delegate_task',
        }),
        ev('tool_result', 2, <String, Object?>{
          'toolCallId': 'c1',
          'ok': false,
          'delegate': <String, Object?>{'terminal': 'failed'},
        }),
      ]);
      expect(failed.text, contains('1 失败'));
    });
  });

  group('degradedWebSearchCount', () {
    test('只认 web_search_result 证据的 degraded=true，不把零命中当失败', () {
      expect(degradedWebSearchCount(null), 0);
      expect(
        degradedWebSearchCount(<Object?>[
          <String, Object?>{
            'type': 'web_search_result',
            'payload': <String, Object?>{'count': 0, 'titles': <Object?>[]},
          },
          <String, Object?>{
            'type': 'web_search_result',
            'payload': <String, Object?>{
              'count': 0,
              'titles': <Object?>[],
              'degraded': true,
            },
          },
          <String, Object?>{
            'type': 'output_truncated',
            'payload': <String, Object?>{'degraded': true},
          },
          'bad-item',
        ]),
        1,
      );
    });
  });

  group('buildToolArgsView', () {
    test('run_command 命令原文单独留出，参数表不重复 command', () {
      final ToolArgsView view = buildToolArgsView(
        'run_command',
        '{"command":"npm test","workdir":"f:/x"}',
      );
      expect(view.command, 'npm test');
      expect(view.entries.length, 1);
      expect(view.entries.single.key, 'workdir');
      expect(view.raw, contains('"npm test"'));
    });

    test('长文本键只报字数，普通值超长截断', () {
      final String longNote = List<String>.filled(
        ARG_VALUE_LIMIT + 10,
        'x',
      ).join();
      final ToolArgsView view = buildToolArgsView(
        'write_file',
        '{"path":"a.md","content":"abcdef","note":"$longNote"}',
      );
      final Map<String, String> byKey = <String, String>{
        for (final MapEntry<String, String> entry in view.entries)
          entry.key: entry.value,
      };
      expect(byKey['content'], '6 字符');
      expect(byKey['note']!.length, ARG_VALUE_LIMIT + 1); // 截断 + 省略号
      expect(byKey['note']!.endsWith('…'), isTrue);
    });

    test('非 JSON 参数原样回退到原始参数', () {
      final ToolArgsView view = buildToolArgsView('custom', 'not-json');
      expect(view.entries, isEmpty);
      expect(view.raw, 'not-json');
      expect(view.rawTruncated, isFalse);
    });

    test('原始参数超限截断并标注', () {
      final String filler = List<String>.filled(RAW_ARGS_LIMIT + 1, 'y').join();
      final String raw = '{"x":"$filler"}';
      final ToolArgsView view = buildToolArgsView('custom', raw);
      expect(view.rawTruncated, isTrue);
      expect(view.raw.length, RAW_ARGS_LIMIT + 1);
    });
  });

  group('planItemViews', () {
    test('取最后快照，快照之后的 boundary 覆盖为进行中', () {
      final List<PlanItemView> items = planItemViews(<Object?>[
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
      ]);
      expect(items.length, 2);
      expect(items[0].status, 'done');
      expect(items[1].title, '写测试');
      expect(items[1].status, 'active');
    });

    test('无快照时只信最后一条 boundary（不伪造其余项完成）', () {
      final List<PlanItemView> items = planItemViews(<Object?>[
        ev('plan_item_boundary', 1, <String, Object?>{
          'planItemId': 'p1',
          'title': '第一步',
        }),
        ev('plan_item_boundary', 2, <String, Object?>{
          'planItemId': 'p2',
          'title': '第二步',
        }),
      ]);
      expect(items.length, 1);
      expect(items.single.id, 'p2');
      expect(items.single.status, 'active');
    });
  });

  group('终态文案', () {
    test('stopReason 三档', () {
      expect(stopReasonText('user', 'x'), '用户停止');
      expect(stopReasonText('timeout', 'x'), '超时');
      expect(stopReasonText('interrupted', 'x'), '中断');
      expect(stopReasonText(null, '原文'), '原文');
    });

    test('error category 粗分', () {
      expect(errorMessageText('connection', '断了'), '连接错误：断了');
      expect(errorMessageText('timeout', '慢'), '超时：慢');
      expect(errorMessageText(null, '坏了'), '错误：坏了');
    });
  });
}
