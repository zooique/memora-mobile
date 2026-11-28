/// 用户气泡增量合并判据测试（2026-11-28）
///
/// 钉住四件「只静默错、不报错」的事：
///   1. 轮锚确立即建轮并带真 userMessage / createdAt（不等收场快照）
///   2. 同轮已有真值不覆盖（快照更新鲜 / 重发幂等）
///   3. 正文增量先到建的空壳轮，被气泡帧补齐
///   4. createdAt 缺省回落 userMessage.timestamp（不拿本机时间冒充提问时刻）
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/src/contract/frame.dart';
import 'package:memora_mobile/src/ui/user_message_merge.dart';

Map<String, Object?> userMessage(String content, String ts) =>
    <String, Object?>{
      'id': 'msg-1',
      'role': 'user',
      'content': content,
      'timestamp': ts,
    };

Map<String, Object?> envelope(String content, {String? createdAt}) =>
    <String, Object?>{
      't': 'evt',
      'ch': 'events',
      'sid': 's1',
      'seq': 3,
      'kind': 'delta',
      'p': <String, Object?>{
        'kind': 'user_message',
        'roundId': 'r1',
        'userMessage': userMessage(content, '2026-11-28T10:00:00.000Z'),
        if (createdAt != null) 'createdAt': createdAt,
      },
    };

void main() {
  test('轮锚确立即建轮：真 userMessage 与 ts 同源落位', () {
    final List<Map<String, Object?>> next = mergeUserMessage(
      rounds: const <Map<String, Object?>>[],
      roundId: 'r1',
      userMessage: userMessage('帮我写个开头', '2026-11-28T10:00:00.000Z'),
      createdAt: '2026-11-28T10:00:00.000Z',
    );
    expect(next, hasLength(1));
    expect(next[0]['id'], 'r1');
    expect(
      (next[0]['userMessage']! as Map<String, Object?>)['content'],
      '帮我写个开头',
    );
    expect(next[0]['createdAt'], '2026-11-28T10:00:00.000Z');
    expect(next[0]['status'], 'running');
  });

  test('同轮已有真值不覆盖（快照更新鲜 / 重发幂等）', () {
    final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
      <String, Object?>{
        'id': 'r1',
        'userMessage': userMessage('真值', '2026-11-28T09:00:00.000Z'),
        'createdAt': '2026-11-28T09:00:00.000Z',
      },
    ];
    final List<Map<String, Object?>> next = mergeUserMessage(
      rounds: rounds,
      roundId: 'r1',
      userMessage: userMessage('迟到增量', '2026-11-28T10:00:00.000Z'),
      createdAt: '2026-11-28T10:00:00.000Z',
    );
    expect((next[0]['userMessage']! as Map<String, Object?>)['content'], '真值');
    expect(next[0]['createdAt'], '2026-11-28T09:00:00.000Z');
    expect(identical(next[0], rounds[0]), isTrue);
  });

  test('正文增量先到建的空壳轮被补齐', () {
    final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
      <String, Object?>{
        'id': 'r1',
        'userMessage': <String, Object?>{'role': 'user', 'content': ''},
        'status': 'running',
      },
    ];
    final List<Map<String, Object?>> next = mergeUserMessage(
      rounds: rounds,
      roundId: 'r1',
      userMessage: userMessage('首条', '2026-11-28T10:00:00.000Z'),
    );
    expect((next[0]['userMessage']! as Map<String, Object?>)['content'], '首条');
    expect(next[0]['createdAt'], '2026-11-28T10:00:00.000Z');
  });

  test('createdAt 缺省回落 message.timestamp，其它轮不动', () {
    final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
      <String, Object?>{'id': 'other'},
    ];
    final List<Map<String, Object?>> next = mergeUserMessage(
      rounds: rounds,
      roundId: 'r1',
      userMessage: userMessage('首条', '2026-11-28T11:22:00.000Z'),
    );
    expect(next[1]['createdAt'], '2026-11-28T11:22:00.000Z');
    expect(identical(next[0], rounds[0]), isTrue);
  });

  test('frame.dart 解析 user_message 增量帧并回落 createdAt', () {
    final WireFrame frame = parseFrame(jsonEncode(envelope('帮我写个开头')));
    expect(frame, isA<UserMessageDeltaFrame>());
    final UserMessageDeltaFrame delta = frame as UserMessageDeltaFrame;
    expect(delta.sid, 's1');
    expect(delta.seq, 3);
    expect(delta.roundId, 'r1');
    expect((delta.userMessage['content']! as String), '帮我写个开头');
    expect(delta.createdAt, '2026-11-28T10:00:00.000Z');
  });

  test('frame.dart 对显式 createdAt 逐字保留', () {
    final UserMessageDeltaFrame delta =
        parseFrame(
              jsonEncode(envelope('首条', createdAt: '2026-11-28T12:00:00.000Z')),
            )
            as UserMessageDeltaFrame;
    expect(delta.createdAt, '2026-11-28T12:00:00.000Z');
  });

  test('坏帧（缺 content / 缺 timestamp）抛 FrameFormatException', () {
    final Map<String, Object?> bad = envelope('x');
    final Map<String, Object?> payload = (bad['p']! as Map<String, Object?>);
    payload['userMessage'] = <String, Object?>{
      'role': 'user',
      'timestamp': 't',
    };
    expect(
      () => parseFrame(jsonEncode(bad)),
      throwsA(isA<FrameFormatException>()),
    );

    final Map<String, Object?> badTs = envelope('x');
    (badTs['p']! as Map<String, Object?>)['userMessage'] = <String, Object?>{
      'role': 'user',
      'content': 'x',
    };
    expect(
      () => parseFrame(jsonEncode(badTs)),
      throwsA(isA<FrameFormatException>()),
    );
  });
}
