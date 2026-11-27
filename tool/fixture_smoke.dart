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

/// 读并解析一帧，要求是 snapshot。
SnapshotFrame _loadFrame(String path) {
  final frame = parseFrame(File(path).readAsStringSync());
  if (frame is! SnapshotFrame) {
    throw StateError('$path 不是 snapshot 帧');
  }
  return frame;
}

void main() {
  final dir =
      Platform.environment['MEMORA_REMOTE_FIXTURES'] ?? 'test/fixtures/remote';

  // ① 未裁剪用例：形状 + 三条硬约束（state 对象 / 无 attachmentUris / 队列为字符串）
  final simple = _loadFrame('$dir/snapshot.simple.frame.json');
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
  final trimmed = _loadFrame('$dir/snapshot.trimmed.frame.json');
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

  if (_failures > 0) {
    stderr.writeln('FIXTURE_SMOKE failed: $_failures');
    exitCode = 1;
    return;
  }
  stdout.writeln('FIXTURE_SMOKE ok');
}
