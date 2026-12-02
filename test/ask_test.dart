/// ask（中途提问 / 作答）链路的契约测试（2026-11-28）
///
/// 契约真源：
///   - 下行：宿主 `protocol.ts.PendingQuestionDto`，随 `TurnState.waiting.questions` 到达；
///   - 上行：宿主 `remoteBridge.parseCommand` 的 `answer` 分支 → `readAnswers`，
///     只认载荷键 `answers`（字符串数组），且**位次即语义**（不 trim / 不过滤 / 不重排）。
///
/// 本测试只锁手机侧可离线验证的三件事：
///   1. 快照 / 状态增量能把 `state.questions` 解析出来；缺失 = 空表，不是错误
///   2. 单条坏数据被跳过，不拖垮整帧（否则用户既看不到内容也答不了题）
///   3. `answer` 上行帧的键名与形状与宿主解析口径一致
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  group('questions 解析（下行）', () {
    test('快照逐字段解析 slot / askCallId / question / options / allowCustom', () {
      final WireFrame frame = parseFrame(
        '{"t":"evt","ch":"events","kind":"snapshot","sid":"s1","seq":0,"p":{'
        '"state":{"phase":"waiting","questions":['
        '{"slot":"q1","askCallId":"call-1","question":"用哪个框架？","options":["Flutter","RN"],"allowCustom":true},'
        '{"slot":"q2","question":"要几页？"}'
        ']},'
        '"pendingQueue":[],"rounds":[]}}',
      );
      final SnapshotFrame snapshot = frame as SnapshotFrame;
      expect(snapshot.questions.length, 2);
      expect(snapshot.questions.first.slot, 'q1');
      expect(snapshot.questions.first.askCallId, 'call-1');
      expect(snapshot.questions.first.question, '用哪个框架？');
      expect(snapshot.questions.first.options, <String>['Flutter', 'RN']);
      expect(snapshot.questions.first.allowCustom, isTrue);
      // 缺省字段按「无选项 / 不允许自定义」处理，不猜 true
      expect(snapshot.questions[1].options, isEmpty);
      expect(snapshot.questions[1].allowCustom, isFalse);
      expect(snapshot.questions[1].askCallId, isNull);
    });

    test('无 questions 键 = 空表（绝大多数相位如此，不是契约违规）', () {
      final WireFrame frame = parseFrame(
        '{"t":"evt","ch":"events","kind":"snapshot","sid":"s1","seq":0,"p":{'
        '"state":{"phase":"running"},"pendingQueue":[],"rounds":[]}}',
      );
      expect((frame as SnapshotFrame).questions, isEmpty);
    });

    test('单条坏数据跳过，其余照常解析（不拖垮整帧）', () {
      final WireFrame frame = parseFrame(
        '{"t":"evt","ch":"events","kind":"snapshot","sid":"s1","seq":0,"p":{'
        '"state":{"phase":"waiting","questions":['
        '{"slot":"q1"},'
        '"not-an-object",'
        '{"slot":"q2","question":"第二个问题"}'
        ']},'
        '"pendingQueue":[],"rounds":[]}}',
      );
      final SnapshotFrame snapshot = frame as SnapshotFrame;
      // 第一条缺 question、第二条根本不是对象 ⇒ 都跳过，只剩 q2
      expect(snapshot.questions.length, 1);
      expect(snapshot.questions.single.slot, 'q2');
    });

    test('状态增量同样携带 questions（相位转入 waiting 时增量可独立成卡）', () {
      final WireFrame frame = parseFrame(
        '{"t":"evt","ch":"events","kind":"delta","sid":"s1","seq":3,"p":{"kind":"status",'
        '"state":{"phase":"waiting","questions":[{"slot":"q1","question":"继续吗？"}]}}}',
      );
      final StatusDeltaFrame delta = frame as StatusDeltaFrame;
      expect(delta.questions.single.question, '继续吗？');
    });
  });

  group('answer 上行帧', () {
    test('载荷键为 answers、形状为字符串数组（与宿主 readAnswers 对齐）', () {
      final String json = buildAnswerCommandFrame(
        rid: 'r-1',
        sid: 's1',
        answers: <String>['Flutter', ''],
      ).toWireJson();
      expect(json, contains('"t":"cmd"'));
      expect(json, contains('"kind":"answer"'));
      // 空串是合法的「该题未答」占位，不得被过滤（过滤会导致位次错位）
      expect(json, contains('"p":{"answers":["Flutter",""]}'));
    });

    test('rid / sid 空串 fail-fast（宿主会判坏帧断连）', () {
      expect(
        () => buildAnswerCommandFrame(
          rid: '',
          sid: 's1',
          answers: const <String>[],
        ),
        throwsArgumentError,
      );
      expect(
        () => buildAnswerCommandFrame(
          rid: 'r-1',
          sid: '',
          answers: const <String>[],
        ),
        throwsArgumentError,
      );
    });
  });
}
