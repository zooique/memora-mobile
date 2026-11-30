/// 远程契约 golden fixture 字段级断言（fixture → 手机 DTO 方向）
///
/// fixture 由主仓宿主生成器产出并镜像到 `test/fixtures/remote/`，**禁止手改**：
///   cd ../memora/hosts/memora-vscode ; npm run fixtures:gen
/// 主机侧对应断言（宿主构造 == fixture）见同仓
/// `src/extension/host/remote/__tests__/remoteFixtures.test.ts`。
///
/// 裁剪不变量由 fixture 的 `input` 自证（计数守恒 + 尾部保留），
/// 刻意**不复刻**宿主 `TRIMMED_RECENT_*` 常量——复刻常量就是第二真源。
///
/// 用法（仓库根）：dart run tool/fixture_smoke.dart
library;

import 'dart:convert';
import 'dart:io';

import 'package:memora_mobile/memora_mobile.dart';

/// 失败计数；大于 0 时进程退出码为 1。
int _failures = 0;

/// 断言一条检查项并打印结果。
void _check(String name, bool passed, [String? detail]) {
  if (passed) {
    stdout.writeln('PASS $name');
    return;
  }
  _failures++;
  stdout.writeln('FAIL $name${detail == null ? '' : ' — $detail'}');
}

/// 读 JSON 对象。
Map<String, Object?> _readJson(String path) {
  final decoded = jsonDecode(File(path).readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw StateError('$path 不是 JSON 对象');
  }
  return decoded;
}

/// 读并解析一帧。
WireFrame _parseFrame(String path) => parseFrame(File(path).readAsStringSync());

/// 读并解析一帧，要求是 snapshot。
SnapshotFrame _loadSnapshotFrame(String path) {
  final frame = _parseFrame(path);
  if (frame is! SnapshotFrame) {
    throw StateError('$path 不是 snapshot 帧');
  }
  return frame;
}

/// 读并解析一帧，要求是 append_text delta。
AppendTextDeltaFrame _loadAppendTextDeltaFrame(String path) {
  final frame = _parseFrame(path);
  if (frame is! AppendTextDeltaFrame) {
    throw StateError('$path 不是 append_text delta 帧');
  }
  return frame;
}

/// 读并解析一帧，要求是 process_event delta。
ProcessEventDeltaFrame _loadProcessEventDeltaFrame(String path) {
  final frame = _parseFrame(path);
  if (frame is! ProcessEventDeltaFrame) {
    throw StateError('$path 不是 process_event delta 帧');
  }
  return frame;
}

void main() {
  final dir =
      Platform.environment['MEMORA_REMOTE_FIXTURES'] ?? 'test/fixtures/remote';

  // ① 未裁剪用例：形状 + 三条硬约束（state 对象 / 无 attachmentUris / 队列为字符串）
  final simple = _loadSnapshotFrame('$dir/snapshot.simple.frame.json');
  _check('simple.sid', simple.sid == 'fixture-simple');
  _check('simple.seq=0', simple.seq == 0);
  _check('simple.phase 来自 state.phase', simple.phase == 'running');
  _check('simple.state 保留 roundId', simple.state['roundId'] == 'r1');
  _check(
    'simple.pendingQueue 字符串数组',
    simple.pendingQueue.length == 1 && simple.pendingQueue.first == 'q-item-1',
  );
  _check('simple.rounds=1', simple.rounds.length == 1);
  _check(
    'simple 剥掉 attachmentUris',
    !simple.rounds.first.containsKey('attachmentUris'),
  );
  _check('simple 保留 status', simple.rounds.first['status'] == 'running');

  // ② 裁剪用例：用 input 自证「尾部保留 + 计数守恒」，不复刻宿主常量
  final trimmed = _loadSnapshotFrame('$dir/snapshot.trimmed.frame.json');
  final input = _readJson('$dir/snapshot.trimmed.input.json');
  final inputSnapshot = input['snapshot']! as Map<String, Object?>;
  final inputRound =
      (inputSnapshot['rounds']! as List<Object?>).first as Map<String, Object?>;
  final frameRound = trimmed.rounds.first;
  final truncated = frameRound['truncated'];
  final truncatedMap = truncated is Map<String, Object?> ? truncated : null;
  final inputEvents = (inputRound['processEvents']! as List<Object?>).length;
  final inputLogs = (inputRound['assistantLog']! as List<Object?>).length;
  final frameEvents = (frameRound['processEvents']! as List<Object?>).length;
  final frameLogs = (frameRound['assistantLog']! as List<Object?>).length;

  _check('trimmed.phase', trimmed.phase == 'waiting');
  _check('trimmed.truncated 存在', truncatedMap != null);
  _check(
    'processEvents 计数守恒',
    truncatedMap != null &&
        frameEvents + (truncatedMap['processEvents']! as int) == inputEvents,
  );
  _check(
    'assistantLog 计数守恒',
    truncatedMap != null &&
        frameLogs + (truncatedMap['assistantLog']! as int) == inputLogs,
  );
  _check('processEvents 确实被裁', frameEvents < inputEvents);
  _check('assistantLog 确实被裁', frameLogs < inputLogs);
  if (frameEvents < inputEvents) {
    // 保留的是尾部：首条应是 input 的第 (被裁条数) 条
    final firstKept =
        (frameRound['processEvents']! as List<Object?>).first
            as Map<String, Object?>;
    _check(
      '保留的是尾部',
      firstKept['text'] == 'e${inputEvents - frameEvents}',
      '实际 ${firstKept['text']}',
    );
  }
  _check(
    'trimmed 剥掉 attachmentUris',
    !frameRound.containsKey('attachmentUris'),
  );

  // ③ 富 delta：用 input 自证三类字段都来自宿主样本，不复刻实现里的常量。
  final appendInput = _readJson('$dir/delta.append_text.input.json');
  final append = _loadAppendTextDeltaFrame('$dir/delta.append_text.frame.json');
  _check('append_text.sid', append.sid == appendInput['sid']);
  _check('append_text.seq', append.seq == appendInput['seq']);
  _check('append_text.roundId', append.roundId == appendInput['roundId']);
  _check('append_text.text 后缀原样', append.text == appendInput['text']);

  final processInput = _readJson('$dir/delta.process_event.input.json');
  final process = _loadProcessEventDeltaFrame('$dir/delta.process_event.frame.json');
  final inputEvent = processInput['event']! as Map<String, Object?>;
  final inputPayload = inputEvent['payload']! as Map<String, Object?>;
  final framePayload = process.event['payload'];
  _check('process_event.sid', process.sid == processInput['sid']);
  _check('process_event.seq', process.seq == processInput['seq']);
  _check('process_event.roundId', process.roundId == processInput['roundId']);
  _check('process_event.eventSeq', process.eventSeq == inputEvent['seq']);
  _check('process_event.type', process.event['type'] == inputEvent['type']);
  _check('process_event.ts', process.event['ts'] == inputEvent['ts']);
  _check(
    'process_event 变体载荷逐字保留',
    framePayload is Map<String, Object?> &&
        framePayload['toolCallId'] == inputPayload['toolCallId'] &&
        framePayload['name'] == inputPayload['name'] &&
        framePayload['args'] == inputPayload['args'],
  );

  // ④ 会话列表（含可选派发清单 / 在跑集合）：字段逐字来自宿主样本
  final listInput = _readJson('$dir/session_list.ok.input.json');
  final listFrame = _parseFrame('$dir/session_list.ok.frame.json');
  _check('session_list_ok 帧类型', listFrame is SessionListOkFrame);
  if (listFrame is SessionListOkFrame) {
    final Object? inputSessions = listInput['sessions'];
    _check(
      'session_list 会话数镜像',
      inputSessions is List<Object?> &&
          listFrame.sessions.length == inputSessions.length,
    );
    final Object? inputDispatched = listInput['dispatchedSessions'];
    _check(
      'input 含派发清单',
      inputDispatched is List<Object?> && inputDispatched.isNotEmpty,
    );
    if (inputDispatched is List<Object?>) {
      _check(
        '派发清单条数镜像',
        listFrame.dispatchedSessions.length == inputDispatched.length,
      );
      final Object? firstRaw = inputDispatched.first;
      if (firstRaw is Map<String, Object?> &&
          listFrame.dispatchedSessions.isNotEmpty) {
        final DispatchedSession first = listFrame.dispatchedSessions.first;
        _check(
          '派发清单字段逐字镜像',
          first.sid == firstRaw['sid'] &&
              first.title == firstRaw['title'] &&
              first.via == firstRaw['via'],
        );
      }
    }
    final Object? inputRunning = listInput['runningIds'];
    _check(
      'input 含在跑集合',
      inputRunning is List<Object?> && inputRunning.isNotEmpty,
    );
    if (inputRunning is List<Object?>) {
      _check(
        '在跑集合条数镜像',
        listFrame.runningIds.length == inputRunning.length,
      );
      if (inputRunning.isNotEmpty) {
        _check(
          '在跑集合首项镜像',
          listFrame.runningIds.first == inputRunning.first,
        );
      }
    }
  }

  if (_failures > 0) {
    stderr.writeln('FIXTURE_SMOKE failed: $_failures');
    exitCode = 1;
    return;
  }
  stdout.writeln('FIXTURE_SMOKE ok');
}
