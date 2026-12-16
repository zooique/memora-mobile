/// 待发送队列**读面**契约（宿主 S1 下发 → 手机消费）。
///
/// 判据（台账 `REMOTE-QUEUE-UI-1` 判据① + 设计稿 `设计-远程排队读面与草稿同步-20261216` 判据③）：
///   - `delta.p.kind:'queue'` 解析成 [QueueDeltaFrame]，`items` **整份替换**（空数组有效）；
///   - 带 `p.queuedInputs` 的**快照照常解析**，且与 `pendingQueue` 是两个字段、两套语义
///     （前者是宿主面板排队区，后者是内核插话队列）；
///   - 快照缺该键 = **空队列**（清空就是这么表达的，不是「沿用旧值」）；
///   - 不在消费面内的未知 `p.kind` 仍落 [UnknownFrame]（兼容面不因本切片消失）。
///
/// 本文件原名 `queue_frame_tolerance_test.dart`（当时手机侧只锁「收到不崩」）。
/// 2026-12-16 手机侧开始真正消费该读面，文件名与断言随之改为「解析 + 取值」；
/// 兼容兜底判据**没有删**，改用自造的未知 kind 继续钉住。
///
/// fixture 由宿主 `npm run fixtures:gen` 产出并镜像（**禁止手改**）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  const fixtureDir = 'test/fixtures/remote';

  group('delta.p.kind=queue（整份替换）', () {
    test('解析成 QueueDeltaFrame，items 逐条取出（序即下标序）', () {
      final frame = parseFrame(
        File('$fixtureDir/delta.queue.frame.json').readAsStringSync(),
      );
      expect(frame, isA<QueueDeltaFrame>());
      final QueueDeltaFrame queue = frame as QueueDeltaFrame;
      expect(queue.sid, 'fixture-queue');
      expect(queue.seq, 21);
      expect(queue.items, hasLength(2));
      expect(queue.items[0].id, 1);
      expect(queue.items[0].text, '排队一条');
      expect(queue.items[1].text, '排队二条');
    });

    test('空 items 是有效载荷（表示「队列已清空」，不是坏帧）', () {
      final frame = parseFrame(
        jsonEncode(<String, Object?>{
          't': 'evt',
          'ch': 'events',
          'sid': 's-1',
          'seq': 22,
          'kind': 'delta',
          'p': <String, Object?>{'kind': 'queue', 'items': <Object?>[]},
        }),
      );
      expect(frame, isA<QueueDeltaFrame>());
      expect((frame as QueueDeltaFrame).items, isEmpty);
    });

    test('缺 items / items 非数组 → FrameFormatException（认识的封套不静默降级）', () {
      expect(
        () => parseFrame(
          jsonEncode(<String, Object?>{
            't': 'evt',
            'ch': 'events',
            'sid': 's-1',
            'seq': 23,
            'kind': 'delta',
            'p': <String, Object?>{'kind': 'queue'},
          }),
        ),
        throwsA(isA<FrameFormatException>()),
      );
      expect(
        () => parseFrame(
          jsonEncode(<String, Object?>{
            't': 'evt',
            'ch': 'events',
            'sid': 's-1',
            'seq': 24,
            'kind': 'delta',
            'p': <String, Object?>{'kind': 'queue', 'items': 'not-a-list'},
          }),
        ),
        throwsA(isA<FrameFormatException>()),
      );
    });

    test('单条坏数据跳过，不影响同帧其它条目', () {
      final frame = parseFrame(
        jsonEncode(<String, Object?>{
          't': 'evt',
          'ch': 'events',
          'sid': 's-1',
          'seq': 25,
          'kind': 'delta',
          'p': <String, Object?>{
            'kind': 'queue',
            'items': <Object?>[
              <String, Object?>{'id': 1, 'text': '好条目'},
              <String, Object?>{'id': 'bad', 'text': 'id 不是整数'},
              <String, Object?>{'id': 3},
            ],
          },
        }),
      );
      expect((frame as QueueDeltaFrame).items.single.text, '好条目');
    });
  });

  group('快照的 queuedInputs', () {
    test('携带时照常解析，pendingQueue 语义不变（两个字段不是同一队列）', () {
      final frame = parseFrame(
        File('$fixtureDir/snapshot.queue.frame.json').readAsStringSync(),
      );
      expect(frame, isA<SnapshotFrame>());
      final SnapshotFrame snapshot = frame as SnapshotFrame;
      // pendingQueue 仍是字符串数组（内核 interject 队列），未被 queuedInputs 顶替
      expect(snapshot.pendingQueue, <String>['interject-item']);
      expect(snapshot.sid, 'fixture-queue');
      expect(snapshot.queuedInputs, hasLength(2));
      expect(snapshot.queuedInputs[0].id, 1);
      expect(snapshot.queuedInputs[1].text, '排队二条');
    });

    test('缺该键 = 空队列（旧形状逐字节不含该键）', () {
      final raw = File(
        '$fixtureDir/snapshot.simple.frame.json',
      ).readAsStringSync();
      expect(raw.contains('queuedInputs'), isFalse);
      final frame = parseFrame(raw);
      expect(frame, isA<SnapshotFrame>());
      expect((frame as SnapshotFrame).queuedInputs, isEmpty);
    });

    test('queuedInputs 存在但非数组 → FrameFormatException（形状违规不吞）', () {
      expect(
        () => parseFrame(
          jsonEncode(<String, Object?>{
            't': 'evt',
            'ch': 'events',
            'sid': 's-1',
            'seq': 0,
            'kind': 'snapshot',
            'p': <String, Object?>{
              'state': <String, Object?>{'phase': 'idle'},
              'pendingQueue': <Object?>[],
              'rounds': <Object?>[],
              'queuedInputs': 42,
            },
          }),
        ),
        throwsA(isA<FrameFormatException>()),
      );
    });
  });

  test('消费面外的未知 delta kind 仍落 UnknownFrame（兼容兜底不因本切片消失）', () {
    final frame = parseFrame(
      jsonEncode(<String, Object?>{
        't': 'evt',
        'ch': 'events',
        'sid': 's-1',
        'seq': 26,
        'kind': 'delta',
        'p': <String, Object?>{'kind': 'future_kind'},
      }),
    );
    expect(frame, isA<UnknownFrame>());
  });
}
