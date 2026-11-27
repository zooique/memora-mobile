/// 契约解析冒烟：用**内联最小 JSON** 验证 DTO 解析行为。
///
/// 注意：这不是 golden fixture。契约真源在宿主
/// `remoteBridge.pushSnapshot` / `protocol.ts` 与方案 §6；
/// fixture 生成器在主机侧落地后才补字段级双向断言。
/// 这里只证明「解析器对形状的反应」。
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
  // ① 快照帧：形状对齐宿主 `remoteBridge.pushSnapshot`
  //    （`state` 是 TurnState 对象、无 activity、pendingQueue 是字符串数组）
  const snapshotJson =
      '{"t":"evt","ch":"events","sid":"20261110-abc","seq":0,"kind":"snapshot",'
      '"p":{"rounds":[{"roundId":"r1"}],"state":{"phase":"running","roundId":"r1"},'
      '"pendingQueue":["q-1"]}}';
  final snapshot = parseFrame(snapshotJson);
  _check('snapshot 解析为 SnapshotFrame', snapshot is SnapshotFrame);
  if (snapshot is SnapshotFrame) {
    _check('sid', snapshot.sid == '20261110-abc');
    _check('seq=0 表示快照', snapshot.seq == 0);
    _check('phase 从 state.phase 取', snapshot.phase == 'running');
    _check('state 原对象保留', snapshot.state['roundId'] == 'r1');
    _check(
      'rounds 原样保留',
      snapshot.rounds.length == 1 && snapshot.rounds.first['roundId'] == 'r1',
    );
    _check('pendingQueue 字符串数组', snapshot.pendingQueue.length == 1 && snapshot.pendingQueue.first == 'q-1');
  }

  // ② 错误帧（宿主 `cmd` 错误不带 msg）
  const errJson = '{"t":"err","ch":"cmd","rid":"u-7","sid":"s-1","code":"stale_phase"}';
  final error = parseFrame(errJson);
  _check('err 解析为 ErrFrame', error is ErrFrame);
  if (error is ErrFrame) {
    _check('err.ch', error.ch == 'cmd');
    _check('err.rid', error.rid == 'u-7');
    _check('err.code 保字符串', error.code == 'stale_phase');
    _check('err.msg 可缺省', error.msg == null);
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

  // ④ delta：消费 §6.4.1 三类判别联合（宿主三个唯一构造点），其余 kind 透传
  const statusDeltaJson =
      '{"t":"evt","ch":"events","sid":"s-1","seq":41,"kind":"delta",'
      '"p":{"kind":"status","state":{"phase":"running","roundId":"r1"}}}';
  final statusDelta = parseFrame(statusDeltaJson);
  _check('delta(status) 解析为 StatusDeltaFrame', statusDelta is StatusDeltaFrame);
  if (statusDelta is StatusDeltaFrame) {
    _check('delta.sid', statusDelta.sid == 's-1');
    _check('delta.seq', statusDelta.seq == 41);
    _check('delta.phase 来自 state.phase', statusDelta.phase == 'running');
    _check('delta.state 原对象保留', statusDelta.state['roundId'] == 'r1');
  }

  const appendDeltaJson =
      '{"t":"evt","ch":"events","sid":"s-1","seq":42,"kind":"delta",'
      '"p":{"kind":"append_text","roundId":"r-9","text":"新增正文"}}';
  final appendDelta = parseFrame(appendDeltaJson);
  _check(
    'delta(append_text) 解析为 AppendTextDeltaFrame',
    appendDelta is AppendTextDeltaFrame,
  );
  if (appendDelta is AppendTextDeltaFrame) {
    _check('append_text.sid', appendDelta.sid == 's-1');
    _check('append_text.seq', appendDelta.seq == 42);
    _check('append_text.roundId', appendDelta.roundId == 'r-9');
    _check('append_text.text 后缀原样', appendDelta.text == '新增正文');
  }

  const processDeltaJson =
      '{"t":"evt","ch":"events","sid":"s-1","seq":43,"kind":"delta",'
      '"p":{"kind":"process_event","roundId":"r-9","event":{'
      '"type":"tool_start","seq":7,"ts":"2026-11-27T00:00:00.000Z",'
      '"payload":{"toolCallId":"call-7","name":"read_file"}}}}';
  final processDelta = parseFrame(processDeltaJson);
  _check(
    'delta(process_event) 解析为 ProcessEventDeltaFrame',
    processDelta is ProcessEventDeltaFrame,
  );
  if (processDelta is ProcessEventDeltaFrame) {
    _check('process_event.sid', processDelta.sid == 's-1');
    _check('process_event.seq 是水位', processDelta.seq == 43);
    _check('process_event.roundId', processDelta.roundId == 'r-9');
    _check('process_event.eventSeq 来自 event.seq', processDelta.eventSeq == 7);
    _check('process_event.event 原对象保留', processDelta.event['type'] == 'tool_start');
    final payload = processDelta.event['payload'];
    _check(
      'process_event 变体载荷不重塑',
      payload is Map<String, Object?> && payload['toolCallId'] == 'call-7',
    );
  }

  const retiredDeltaJson =
      '{"t":"evt","ch":"events","sid":"s-1","seq":44,"kind":"delta",'
      '"p":{"kind":"plan","roundId":"r-9"}}';
  _check('退役 delta.kind 透传（不复活）', parseFrame(retiredDeltaJson) is UnknownFrame);
  const deltaNoKind =
      '{"t":"evt","ch":"events","sid":"s-1","seq":45,"kind":"delta","p":{}}';
  _check('delta 缺 p.kind 抛错', _throwsOn(deltaNoKind));
  const appendNoRound =
      '{"t":"evt","ch":"events","sid":"s-1","seq":46,"kind":"delta",'
      '"p":{"kind":"append_text","text":"hi"}}';
  _check('append_text 缺 roundId 抛错', _throwsOn(appendNoRound));
  const appendNoText =
      '{"t":"evt","ch":"events","sid":"s-1","seq":47,"kind":"delta",'
      '"p":{"kind":"append_text","roundId":"r-9"}}';
  _check('append_text 缺 text 抛错', _throwsOn(appendNoText));
  const processNoEvent =
      '{"t":"evt","ch":"events","sid":"s-1","seq":48,"kind":"delta",'
      '"p":{"kind":"process_event","roundId":"r-9"}}';
  _check('process_event 缺 event 抛错', _throwsOn(processNoEvent));
  const processMalformedEvent =
      '{"t":"evt","ch":"events","sid":"s-1","seq":49,"kind":"delta",'
      '"p":{"kind":"process_event","roundId":"r-9","event":{"type":"tool_start"}}}';
  _check(
    'process_event 缺共有字段抛错',
    _throwsOn(processMalformedEvent),
  );

  // ④b 水位回执：resume_ok / reset_required
  const resumeOkJson =
      '{"t":"resume_ok","ch":"ctl","sid":"s-1","fromSeq":3,"headSeq":7}';
  final resumeOk = parseFrame(resumeOkJson);
  _check('resume_ok 解析为 ResumeOkFrame', resumeOk is ResumeOkFrame);
  if (resumeOk is ResumeOkFrame) {
    _check('resume_ok.fromSeq', resumeOk.fromSeq == 3);
    _check('resume_ok.headSeq', resumeOk.headSeq == 7);
    _check('resume_ok 非对齐', !resumeOk.aligned);
  }
  const alignedJson =
      '{"t":"resume_ok","ch":"ctl","sid":"s-1","fromSeq":8,"headSeq":7}';
  final aligned = parseFrame(alignedJson);
  _check('空回放 = 已对齐', aligned is ResumeOkFrame && aligned.aligned);
  const resetJson = '{"t":"reset_required","ch":"ctl","sid":"s-1"}';
  final reset = parseFrame(resetJson);
  _check('reset_required 解析为 ResetRequiredFrame', reset is ResetRequiredFrame);
  if (reset is ResetRequiredFrame) {
    _check('reset_required.sid', reset.sid == 's-1');
  }
  _check('resume_ok 缺 fromSeq 抛错', _throwsOn(
    '{"t":"resume_ok","ch":"ctl","sid":"s-1","headSeq":7}',
  ));
  _check('reset_required 缺 sid 抛错', _throwsOn(
    '{"t":"reset_required","ch":"ctl"}',
  ));

  // ④c 水位恢复上行：形状对齐宿主 parseBridgeFrame.resume
  final resumeWire = buildResumeFrame(upSeq: 2, recvSeq: 5, sid: 's-1').toWireJson();
  _check('resume 上行 t', resumeWire.contains('"t":"resume"'));
  _check('resume.upSeq', resumeWire.contains('"upSeq":2'));
  _check('resume.recvSeq', resumeWire.contains('"recvSeq":5'));
  _check('resume.sid', resumeWire.contains('"sid":"s-1"'));
  final resumeAll = buildResumeFrame(upSeq: 0, recvSeq: 0).toWireJson();
  _check('resume 省略 sid = 恢复全部订阅', !resumeAll.contains('"sid"'));

  // ⑤ M3 审批提醒：attention{confirm} 取 requestId 供回执；其余 kind 透传
  const attentionJson =
      '{"t":"attention","ch":"events","sid":"s-1","kind":"confirm",'
      '"requestId":"req-7","label":"write_file：a.txt"}';
  final attention = parseFrame(attentionJson);
  _check('attention confirm 解析为 ConfirmAttentionFrame', attention is ConfirmAttentionFrame);
  if (attention is ConfirmAttentionFrame) {
    _check('attention.sid', attention.sid == 's-1');
    _check('attention.requestId 供回执定址', attention.requestId == 'req-7');
    _check('attention.label 可选读出', attention.label == 'write_file：a.txt');
    // 回执按宿主 §6.6 载荷形状构造（独立断言，不复用实现的序列化当期望）
    final wire = buildConfirmAnswerFrame(
      rid: 'u-9', sid: attention.sid, requestId: attention.requestId, approved: false,
    ).toWireJson();
    _check('回执 kind=confirm_answer', wire.contains('"kind":"confirm_answer"'));
    _check('回执带 requestId', wire.contains('"requestId":"req-7"'));
    _check('回执 approved=false 保留', wire.contains('"approved":false'));
    _check('回执 sid 与提醒一致', wire.contains('"sid":"s-1"'));
  }
  const attentionSettled =
      '{"t":"attention","ch":"events","sid":"s-1","kind":"settled"}';
  _check('attention 非 confirm 透传', parseFrame(attentionSettled) is UnknownFrame);
  const attentionNoReq =
      '{"t":"attention","ch":"events","sid":"s-1","kind":"confirm"}';
  _check('attention confirm 缺 requestId 抛错', _throwsOn(attentionNoReq));

  // ⑥ 认识的封套缺字段 = 契约违规，必须抛错（不静默降级）
  _check('缺 sid 抛错', _throwsOn(
    '{"t":"evt","ch":"events","seq":0,"kind":"snapshot",'
    '"p":{"state":{"phase":"idle"},"rounds":[],"pendingQueue":[]}}',
  ));
  _check('evt 缺 kind 抛错', _throwsOn(
    '{"t":"evt","ch":"events","sid":"s-1","seq":0,'
    '"p":{"state":{"phase":"idle"},"rounds":[],"pendingQueue":[]}}',
  ));
  _check('state 缺 phase 抛错', _throwsOn(
    '{"t":"evt","ch":"events","sid":"s-1","seq":0,"kind":"snapshot",'
    '"p":{"state":{},"rounds":[],"pendingQueue":[]}}',
  ));
  _check('pendingQueue 非字符串元素抛错', _throwsOn(
    '{"t":"evt","ch":"events","sid":"s-1","seq":0,"kind":"snapshot",'
    '"p":{"state":{"phase":"idle"},"rounds":[],"pendingQueue":[1]}}',
  ));
  _check('非对象帧抛错', _throwsOn('[]'));

  // ⑦ 上行构造 fail-fast：宿主 resume 解析要求非负整数，空 sid 等价缺字段
  _check('resume 负 upSeq 抛错', _throwsBuild(() => buildResumeFrame(upSeq: -1, recvSeq: 0)));
  _check('resume 负 recvSeq 抛错', _throwsBuild(() => buildResumeFrame(upSeq: 0, recvSeq: -1)));
  _check('resume 空 sid 抛错', _throwsBuild(
    () => buildResumeFrame(upSeq: 0, recvSeq: 0, sid: ''),
  ));

  if (_failures > 0) {
    stderr.writeln('CONTRACT_SMOKE failed: $_failures');
    exitCode = 1;
    return;
  }
  stdout.writeln('CONTRACT_SMOKE ok');
}

/// 该构造是否 fail-fast 抛 `ArgumentError`（上行形状自检）。
bool _throwsBuild(void Function() build) {
  try {
    build();
    return false;
  } on ArgumentError {
    return true;
  }
}

/// 该帧是否按契约违规抛出 [FrameFormatException]。
bool _throwsOn(String json) {
  try {
    parseFrame(json);
    return false;
  } on FrameFormatException {
    return true;
  }
}
