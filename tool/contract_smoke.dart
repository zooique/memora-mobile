/// 契约解析冒烟：用**内联最小 JSON** 验证 DTO 解析行为。
///
/// 注意：这不是 golden fixture。契约真源在主仓方案 §6；fixture 生成器
/// 在主机侧落地后才补字段级双向断言。这里只证明「解析器对形状的反应」。
///
/// 用法（仓库根）：dart run tool/contract_smoke.dart
library;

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

void main() {
  // ① 快照帧：字段名严格按主仓方案 §6.4 的示例载荷
  const snapshotJson =
      '{"t":"evt","ch":"events","sid":"20261110-abc","seq":0,"kind":"snapshot",'
      '"p":{"rounds":[{"roundId":"r1"}],"state":"running","pendingQueue":[],"activity":{}}}';
  final snapshot = parseFrame(snapshotJson);
  _check('snapshot 解析为 SnapshotFrame', snapshot is SnapshotFrame);
  if (snapshot is SnapshotFrame) {
    _check('sid', snapshot.sid == '20261110-abc');
    _check('seq=0 表示快照', snapshot.seq == 0);
    _check('state', snapshot.state == 'running');
    _check(
      'rounds 原样保留',
      snapshot.rounds.length == 1 && snapshot.rounds.first['roundId'] == 'r1',
    );
    _check('pendingQueue 空数组', snapshot.pendingQueue.isEmpty);
  }

  // ② 错误帧
  const errJson =
      '{"t":"err","ch":"cmd","rid":"u-7","code":"stale_phase","msg":"回答已失效"}';
  final error = parseFrame(errJson);
  _check('err 解析为 ErrFrame', error is ErrFrame);
  if (error is ErrFrame) {
    _check('err.ch', error.ch == 'cmd');
    _check('err.rid', error.rid == 'u-7');
    _check('err.code 保字符串', error.code == 'stale_phase');
  }

  // ③ 未知封套透传（不是丢弃、不是抛错）
  const helloOkJson =
      '{"t":"hello_ok","ch":"ctl","serverTime":1764000000,"pcId":"pc-1",'
      '"caps":["snapshot_v1"],"limits":{"maxFrame":1048576,"credit":8}}';
  final unknown = parseFrame(helloOkJson);
  _check('未知封套 → UnknownFrame', unknown is UnknownFrame);
  if (unknown is UnknownFrame) {
    _check('保留原始 t', unknown.type == 'hello_ok');
    _check('保留原始帧', unknown.raw['pcId'] == 'pc-1');
  }

  // ④ delta 本切片不解析，按未知透传（不是误当 snapshot）
  const deltaJson =
      '{"t":"evt","ch":"events","sid":"s-1","seq":41,"kind":"delta",'
      '"p":{"kind":"append_text","text":"hi"}}';
  _check('delta 透传', parseFrame(deltaJson) is UnknownFrame);

  // ⑤ 认识的封套缺字段 = 契约违规，必须抛错（不静默降级）
  var threw = false;
  try {
    parseFrame(
      '{"t":"evt","ch":"events","seq":0,"kind":"snapshot",'
      '"p":{"state":"idle","rounds":[],"pendingQueue":[]}}',
    );
  } on FrameFormatException {
    threw = true;
  }
  _check('缺 sid 抛 FrameFormatException', threw);

  // ⑥ 非 JSON 对象
  var threwOnNonObject = false;
  try {
    parseFrame('[]');
  } on FrameFormatException {
    threwOnNonObject = true;
  }
  _check('非对象帧抛 FrameFormatException', threwOnNonObject);

  if (_failures > 0) {
    stderr.writeln('CONTRACT_SMOKE failed: $_failures');
    exitCode = 1;
    return;
  }
  stdout.writeln('CONTRACT_SMOKE ok');
}
