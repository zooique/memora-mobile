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
      '"p":{"rounds":[{"roundId":"r1","status":"complete","evidence":['
      '{"type":"output_truncated","payload":{"contentChars":12}}]}],'
      '"state":{"phase":"running","roundId":"r1"},'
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
    // evidence 是轮内原始 JSON：解析层不得剥字段，展示层才有 output_truncated 可判。
    final Object? evidence = snapshot.rounds.first['evidence'];
    _check(
      'round.evidence 原样保留',
      evidence is List<Object?> &&
          evidence.single is Map<String, Object?> &&
          (evidence.single as Map<String, Object?>)['type'] ==
              'output_truncated',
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

  // ③ 未消费封套透传（不是丢弃、不是抛错）
  //    样本用 `host_state`（profile 3 才会下发，本切片不消费）。
  //    ⚠️ 不要再用 `hello_ok` 当未知样本——它自 2026-11-27 起已被消费（见 §③b）。
  const hostStateJson =
      '{"t":"host_state","ch":"ctl","status":"starting"}';
  final unknown = parseFrame(hostStateJson);
  _check('未消费封套 → UnknownFrame', unknown is UnknownFrame);
  if (unknown is UnknownFrame) {
    _check('保留原始 t', unknown.type == 'host_state');
    _check('保留原始帧', unknown.raw['status'] == 'starting');
  }

  // ③b 握手与会话列表：手机建连链路的唯一两条下行应答
  const helloOkJson =
      '{"t":"hello_ok","ch":"ctl","serverTime":1764000000,"pcId":"pc-1",'
      '"caps":["process_events"],"limits":{"maxFrame":1048576,"credit":0},'
      '"assistantSid":"assist-1"}';
  final helloOk = parseFrame(helloOkJson);
  _check('hello_ok 解析为 HelloOkFrame', helloOk is HelloOkFrame);
  if (helloOk is HelloOkFrame) {
    _check('hello_ok.pcId', helloOk.pcId == 'pc-1');
    _check('hello_ok.caps', helloOk.caps.length == 1 && helloOk.caps.first == 'process_events');
    _check('hello_ok.limits 拆出 maxFrame', helloOk.maxFrame == 1048576);
    _check('hello_ok.assistantSid', helloOk.assistantSid == 'assist-1');
  }

  const sessionListOkJson =
      '{"t":"session_list_ok","ch":"ctl","sessions":[{"sessionId":"s-1",'
      '"title":"标题","updatedAt":"2026-11-27T00:00:00Z","messageCount":2,'
      '"origin":"user","lastOutcome":"completed"}],"archivedIds":["s-0"]}';
  final sessionListOk = parseFrame(sessionListOkJson);
  _check('session_list_ok 解析为 SessionListOkFrame', sessionListOk is SessionListOkFrame);
  if (sessionListOk is SessionListOkFrame) {
    _check('session_list_ok 会话数', sessionListOk.sessions.length == 1);
    _check('会话摘要字段', sessionListOk.sessions.first.sessionId == 's-1' &&
        sessionListOk.sessions.first.messageCount == 2);
    _check('archivedIds', sessionListOk.archivedIds.length == 1);
    _check('assistantSid 可缺省', sessionListOk.assistantSid == null);
    // 旧宿主没有派发键：按空表降级（不显示派活卡 / 运行态），不是契约违规。
    _check('旧帧缺 dispatchedSessions 降级为空', sessionListOk.dispatchedSessions.isEmpty);
    _check('旧帧缺 runningIds 降级为空', sessionListOk.runningIds.isEmpty);
  }

  // ③b-2 派发清单 + 在跑集合（可选键；形状对齐宿主 buildSessionListOkFrame）
  const dispatchedJson =
      '{"t":"session_list_ok","ch":"ctl","sessions":[],"archivedIds":[],'
      '"assistantSid":"assist-1",'
      '"dispatchedSessions":[{"sid":"w-1","title":"工作会话","via":"create"}],'
      '"runningIds":["w-1"]}';
  final dispatchedList = parseFrame(dispatchedJson);
  _check(
    'dispatchedSessions 解析为 DispatchedSession',
    dispatchedList is SessionListOkFrame &&
        dispatchedList.dispatchedSessions.length == 1 &&
        dispatchedList.dispatchedSessions.first.sid == 'w-1' &&
        dispatchedList.dispatchedSessions.first.title == '工作会话' &&
        dispatchedList.dispatchedSessions.first.via == 'create',
  );
  _check(
    'runningIds 解析',
    dispatchedList is SessionListOkFrame &&
        dispatchedList.runningIds.length == 1 &&
        dispatchedList.runningIds.first == 'w-1',
  );
  _check(
    'dispatchedSessions 元素非对象抛错',
    _throwsOn(
      '{"t":"session_list_ok","ch":"ctl","sessions":[],"archivedIds":[],'
      '"dispatchedSessions":[1]}',
    ),
  );
  _check(
    'runningIds 元素非字符串抛错',
    _throwsOn(
      '{"t":"session_list_ok","ch":"ctl","sessions":[],"archivedIds":[],'
      '"runningIds":[1]}',
    ),
  );

  // ③c 上行握手帧：直连口令 ⇒ mode=direct，且 phoneFp 原样进帧
  final helloUp = buildHelloFrame(
    deviceId: 'd-1',
    nonce: 'n-1',
    phoneFp: 'AB12',
    passcode: '12345678',
  );
  _check('hello 上行 mode=direct', helloUp.mode == 'direct' && helloUp.pid == '12345678');
  _check('hello 上行含 phoneFp', helloUp.toWireJson().contains('"phoneFp":"AB12"'));
  _check('sub 上行帧', buildSubFrame(sid: 's-1').toWireJson() == '{"t":"sub","sid":"s-1"}');

  // ③d 手机直接新建会话：上行 rid 必填 / 空标题归一；下行三字段必填（不得静默降级成空 sid）
  final createUp = buildSessionCreateFrame(rid: 'c-1');
  _check('session_create 上行无 title 键', !createUp.toWireJson().contains('title'));
  _check(
    'session_create 空标题归一为未给',
    buildSessionCreateFrame(rid: 'c-2', title: '   ').title == null,
  );
  final created = parseFrame(
    '{"t":"session_created","ch":"ctl","rid":"c-1","sid":"2026-11-28-sx","title":"新会话"}',
  );
  _check('session_created 解析为 SessionCreatedFrame', created is SessionCreatedFrame);
  if (created is SessionCreatedFrame) {
    _check('session_created 三字段', created.rid == 'c-1' &&
        created.sid == '2026-11-28-sx' && created.title == '新会话');
  }
  var missingSidThrew = false;
  try {
    parseFrame('{"t":"session_created","ch":"ctl","rid":"c-1","title":"x"}');
  } on FrameFormatException {
    missingSidThrew = true;
  }
  _check('session_created 缺 sid 即抛（不静默降级）', missingSidThrew);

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
