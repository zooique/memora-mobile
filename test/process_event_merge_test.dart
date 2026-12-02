/// 过程事件增量合并的判据测试（2026-11-28）
///
/// 钉住四件「数据正确性」的事（都是不会报错、只会静默错掉的类型）：
///   1. 事件追加到正确轮次，其它轮不受影响
///   2. 同一事件 `seq` 重复到达不翻倍（重连 / 重发幂等）
///   3. 乱序到达按事件 `seq` 排序（时间线不打乱）
///   4. 快照未到（轮不存在）先建占位轮，事件不丢
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/src/ui/process_event_merge.dart';

/// 构造一条最小过程事件（只带合并判据消费的字段）。
Map<String, Object?> event(int seq, String type) => <String, Object?>{
  'type': type,
  'seq': seq,
  'ts': '2026-11-28T00:00:0$seq.000Z',
  'payload': <String, Object?>{},
};

void main() {
  test('追加到命中轮次，其它轮原样保留', () {
    final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
      <String, Object?>{'id': 'r1', 'processEvents': <Object?>[]},
      <String, Object?>{'id': 'r2'},
    ];
    final List<Map<String, Object?>> next = mergeProcessEvent(
      rounds: rounds,
      roundId: 'r1',
      eventSeq: 1,
      event: event(1, 'thinking'),
    );
    expect((next[0]['processEvents']! as List<Object?>).length, 1);
    // 其它轮引用不变（只替换命中轮）
    expect(identical(next[1], rounds[1]), isTrue);
    // 入参不被修改（纯函数）
    expect((rounds[0]['processEvents']! as List<Object?>), isEmpty);
  });

  test('同一事件 seq 重复到达只保留一条', () {
    final List<Map<String, Object?>> first = mergeProcessEvent(
      rounds: <Map<String, Object?>>[
        <String, Object?>{'id': 'r1'},
      ],
      roundId: 'r1',
      eventSeq: 2,
      event: event(2, 'tool_start'),
    );
    final List<Map<String, Object?>> second = mergeProcessEvent(
      rounds: first,
      roundId: 'r1',
      eventSeq: 2,
      event: event(2, 'tool_start'),
    );
    expect((second[0]['processEvents']! as List<Object?>).length, 1);
  });

  test('乱序到达按事件 seq 升序排列', () {
    List<Map<String, Object?>> rounds = <Map<String, Object?>>[
      <String, Object?>{'id': 'r1'},
    ];
    for (final int seq in <int>[3, 1, 2]) {
      rounds = mergeProcessEvent(
        rounds: rounds,
        roundId: 'r1',
        eventSeq: seq,
        event: event(seq, 'narrate'),
      );
    }
    final List<Object?> events = rounds[0]['processEvents']! as List<Object?>;
    expect(
      events
          .map((Object? item) => (item! as Map<String, Object?>)['seq'])
          .toList(),
      <Object?>[1, 2, 3],
    );
  });

  test('轮不存在时建占位轮，事件不丢（后续快照会整体覆盖）', () {
    final List<Map<String, Object?>> next = mergeProcessEvent(
      rounds: <Map<String, Object?>>[],
      roundId: 'r-new',
      eventSeq: 1,
      event: event(1, 'thinking'),
    );
    expect(next.length, 1);
    expect(next.single['id'], 'r-new');
    expect(next.single['status'], 'running');
    expect((next.single['processEvents']! as List<Object?>).length, 1);
  });
}
