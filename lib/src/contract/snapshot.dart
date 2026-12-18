part of 'frame.dart';

/// 下行快照帧（`t:"evt"`、`kind:"snapshot"`）。
///
/// 字段真源（按优先级）：
///   ① 宿主实现：`remoteBridge.pushSnapshot` 的 `p` 载荷 + `protocol.ts` 的 `TurnState`；
///   ② 方案 §6.4（示例）。
/// 2026-11-27 交叉核对结论：`state` 是 **TurnState 对象**（相位在 `state.phase`），
/// 不是相位字符串；宿主不下发 `activity`，故本类不设该字段（不留僵尸键）。
/// `rounds` 只保留原始 JSON 对象层——`TrimmedRound` 字段级模型待 golden fixture
/// 生成器落地后再长；本切片不发明字段名。
final class SnapshotFrame extends WireFrame {
  const SnapshotFrame({
    required this.sid,
    required this.seq,
    required this.state,
    required this.phase,
    required this.pendingQueue,
    required this.queuedInputs,
    required this.rounds,
    required this.questions,
    this.pendingConfirmCount,
  });

  /// 从 `evt` 封套构造；缺字段即抛 [FrameFormatException]。
  factory SnapshotFrame.fromEnvelope(Map<String, Object?> envelope) {
    final payload = _requirePayload(envelope);
    final state = _requireMap(payload, 'state');
    return SnapshotFrame(
      sid: _requireString(envelope, 'sid'),
      seq: _requireInt(envelope, 'seq'),
      state: state,
      phase: _requireString(state, 'phase'),
      pendingQueue: _requireStringList(payload, 'pendingQueue'),
      // 快照是「当前真相」：缺该键 = 空队列，**不是**「沿用旧值」（清空恰好就是这么来的）
      queuedInputs: parseQueuedInputs(
        payload['queuedInputs'],
        key: 'queuedInputs',
      ),
      rounds: _requireMapList(payload, 'rounds'),
      // 提问随 TurnState.waiting 携带（宿主 protocol.ts.PendingQuestionDto）；
      // 缺失 / 非数组视为「无提问」，不是错误——绝大多数相位本来就没有该键
      questions: parseQuestions(state),
      // 待裁决审批数：新宿主恒写（含 0），旧宿主没有该键 ⇒ null
      pendingConfirmCount: _optionalNonNegativeInt(
        payload,
        'pendingConfirmCount',
      ),
    );
  }

  /// 会话定址（方案 §6.1：所有业务帧必带）。
  final String sid;

  /// 事件流水位：快照恒为 `0`，增量从 `1` 起，由宿主按「设备 × 会话」分配。
  /// 重订阅或快照重建会重置流状态，因此不是全会话单调递增（§6.1 / §6.7）。
  final int seq;

  /// `TurnState` 原始对象（宿主 `protocol.ts` 的唯一相位形态）。
  final Map<String, Object?> state;

  /// 相位字符串（`state.phase`）：`idle` / `running` / `waiting` / `settled`。
  final String phase;

  /// 待处理队列（宿主端口类型是 `readonly string[]`）。
  final List<String> pendingQueue;

  /// 宿主待发送队列投影（`{ id, text }` 逐条；空表 = 没有排队输入）。
  ///
  /// 与 [pendingQueue] 是**两套语义**：`pendingQueue` 是内核 interject 队列（插话进当前轮），
  /// 本字段是宿主面板「下一条消息排队区」（`chatPanel._queueFeature.view`）的只读投影。
  /// 字段真源：宿主 `shared/protocol.ts` 的 `QueuedInputView`。
  ///
  /// ⚠️ `id` 是**会话内递增序号、重启归零**，不是跨设备地址：上行撤回走**位置索引**
  /// （`remove_queued_input` 的 `index` 即本表下标），拿 id 当地址在旧快照上必然错位。
  final List<QueuedInputItem> queuedInputs;

  /// 轮次列表（已由宿主 `remoteSnapshotTrim` 裁剪）；字段级模型待 golden fixture 后再补。
  final List<Map<String, Object?>> rounds;

  /// 待回答提问（`state.questions`；空表 = 当前没有提问）。
  ///
  /// 快照是提问卡的**唯一可靠来源**：status 增量也可能携带，但重连 / 收场只保证快照。
  final List<PendingQuestion> questions;

  /// 该会话当前待裁决的审批数（`null` = 旧宿主没这个字段，不是 0）。
  ///
  /// 字段真源：宿主 `remoteBridgeProtocol.SnapshotPayload.pendingConfirmCount`
  /// （真源是 `ConfirmCoordinator.pendingSnapshot().count`，桥只转述）。
  ///
  /// 为什么必须区分 `null` 与 `0`：清旧审批卡只有两种可靠判据——相位已 `settled` / `idle`
  /// （旧兜底），或宿主直接告诉你「现在一条待裁决都没有」。新宿主恒写该键（含 0），
  /// 所以 `0` 本身就是「可以清」的证据；旧宿主没有该键（`null`）只能退回相位判据，
  /// 把 `null` 当 0 会在旧宿主上误清活卡。
  final int? pendingConfirmCount;
}

/// 下行错误帧（`t:"err"`）；`ch` 必带（§6.1 / §6.5）。
final class ErrFrame extends WireFrame {
  const ErrFrame({
    required this.ch,
    required this.rid,
    required this.sid,
    required this.code,
    required this.msg,
  });

  /// 从 `err` 封套构造；缺 `ch` / `code` 即抛 [FrameFormatException]。
  factory ErrFrame.fromEnvelope(Map<String, Object?> envelope) {
    return ErrFrame(
      ch: _requireString(envelope, 'ch'),
      rid: _optionalString(envelope, 'rid'),
      sid: _optionalString(envelope, 'sid'),
      code: _requireString(envelope, 'code'),
      msg: _optionalString(envelope, 'msg'),
    );
  }

  /// 该错误针对哪条通道（`ctl` / `cmd` / `events` / `blob`）。
  final String ch;

  /// 上行请求 id；`ctl` 面错误可能没有（如 `bad_passcode`）。
  final String? rid;

  /// 出错的会话定址；`ctl` 面错误可能没有（如握手被拒）。
  ///
  /// 与 [rid] 是两条正交的定位轴：`events` 面错误（如 `no_session`）只有 `sid`、
  /// 没有 `rid`——不带它就无法把错误归给正在等待的那个订阅请求。
  final String? sid;

  /// 固定错误码之一（枚举真源在宿主 `remoteCommandPolicy` 与方案 §6.2；
  /// 此处保持字符串，不建第二份枚举）。
  final String code;

  /// 人类可读说明；宿主 `remoteBridge` 的 `cmd` 错误不带该字段。
  final String? msg;
}

/// 下行审批提醒帧（`t:"attention"`、`kind:"confirm"`）。
///
/// 字段真源（按优先级）：
///   ① 宿主实现：`remoteBridgeProtocol.buildConfirmAttentionFrame`（唯一构造点，requestId 必填）；
///   ② 方案 §6.6（`confirm_answer { requestId, approved }` 按 requestId 应答）。
/// `requestId` 是回执定址凭据——缺它 = 手机收到提醒也批不了（假闭环），故缺字段即抛。
/// `label`（工具：文件名简写）可选：宿主不保证下发，展示层不得依赖它。
final class ConfirmAttentionFrame extends WireFrame {
  const ConfirmAttentionFrame({
    required this.sid,
    required this.requestId,
    required this.label,
  });

  /// 从 `attention` 封套构造；缺 `sid` / `requestId` 即抛 [FrameFormatException]。
  factory ConfirmAttentionFrame.fromEnvelope(Map<String, Object?> envelope) {
    return ConfirmAttentionFrame(
      sid: _requireString(envelope, 'sid'),
      requestId: _requireString(envelope, 'requestId'),
      label: _optionalString(envelope, 'label'),
    );
  }

  /// 会话定址（与快照 / 回执同一 sid）。
  final String sid;

  /// 待裁决请求 id——构造 `confirm_answer` 回执必带。
  final String requestId;

  /// `工具：文件名` 简写；宿主可能省略，缺省为 null。
  final String? label;
}

/// 下行状态增量帧（`t:"evt"`、`kind:"delta"`、`p.kind:"status"`）。
///
/// 字段真源：宿主 `remoteBridgeProtocol.buildStatusDeltaFrame`（唯一构造点）——
/// `p` 只带 `{ kind:'status', state:TurnState }`，`state.phase` 是相位字符串。
/// 其余已消费的 `delta.kind` 见 `rich_delta.dart`；未消费的 kind（如 `draft`）由 [_parseDelta] 透传。
final class StatusDeltaFrame extends WireFrame {
  const StatusDeltaFrame({
    required this.sid,
    required this.seq,
    required this.state,
    required this.phase,
    required this.questions,
  });

  factory StatusDeltaFrame.fromEnvelope(Map<String, Object?> envelope) {
    final payload = _requirePayload(envelope);
    final state = _requireMap(payload, 'state');
    return StatusDeltaFrame(
      sid: _requireString(envelope, 'sid'),
      seq: _requireInt(envelope, 'seq'),
      state: state,
      phase: _requireString(state, 'phase'),
      // 相位转入 waiting(ask) 时增量也带 questions；与快照同一解析口径
      questions: parseQuestions(state),
    );
  }

  /// 会话定址。
  final String sid;

  /// 增量序号（快照恒 0，增量从 1 起，按「设备 × 会话」分配；重订阅 / 快照重建会归零）。
  final int seq;

  /// `TurnState` 原始对象（与快照同一相位形态）。
  final Map<String, Object?> state;

  /// 相位字符串（`state.phase`）。
  final String phase;

  /// 待回答提问（`state.questions`；空表 = 当前没有提问）。
  final List<PendingQuestion> questions;
}

/// 水位可补回执（`t:"resume_ok"`；§6.7）。
///
/// 字段真源：宿主 `remoteBridgeProtocol.buildResumeOkFrame`（唯一构造点）。
/// 回放区间 `[fromSeq, headSeq]`，`headSeq + 1 == fromSeq` 表示已对齐（空回放）。
final class ResumeOkFrame extends WireFrame {
  const ResumeOkFrame({
    required this.sid,
    required this.fromSeq,
    required this.headSeq,
  });

  factory ResumeOkFrame.fromEnvelope(Map<String, Object?> envelope) {
    return ResumeOkFrame(
      sid: _requireString(envelope, 'sid'),
      fromSeq: _requireInt(envelope, 'fromSeq'),
      headSeq: _requireInt(envelope, 'headSeq'),
    );
  }

  final String sid;
  final int fromSeq;
  final int headSeq;

  /// 是否无需回放（手机已与 PC 对齐）。
  bool get aligned => fromSeq > headSeq;
}

/// 水位不可补回执（`t:"reset_required"`；§6.7）。
///
/// 字段真源：宿主 `remoteBridgeProtocol.buildResetRequiredFrame`（唯一构造点）。
/// 手机收到后必须重拉该会话快照，不得继续按旧水位消费增量。
final class ResetRequiredFrame extends WireFrame {
  const ResetRequiredFrame({required this.sid});

  factory ResetRequiredFrame.fromEnvelope(Map<String, Object?> envelope) {
    return ResetRequiredFrame(sid: _requireString(envelope, 'sid'));
  }

  final String sid;
}

/// 待回答提问（`TurnState.waiting(ask)` 的 `questions` 元素）。
///
/// 字段真源：宿主 `protocol.ts.PendingQuestionDto`（形状唯一，不另立第二套）。
final class PendingQuestion {
  const PendingQuestion({
    required this.slot,
    required this.question,
    required this.options,
    required this.allowCustom,
    this.askCallId,
  });

  /// 提问槽位标识（内核 `AskQuestion.slot` 同源）。
  final String slot;

  /// 题身份（内核 `ask_user` 工具调用 id）；旧内核可能缺省。
  final String? askCallId;

  /// 提问原文。
  final String question;

  /// 候选选项（LLM 提供时；空表 = 只能自由输入）。
  final List<String> options;

  /// 是否允许自定义输入（非选项作答）。
  final bool allowCustom;
}

/// 待发送队列条目（宿主 `QueuedInputView` 的下行投影）。
///
/// 只有 `id` / `text` 两键：宿主侧的附件与技能角标**没有**下发（设计稿 §3 的
/// 「远端显示粒度」小口径仍未拍板），本端不得自己补字段名。
final class QueuedInputItem {
  const QueuedInputItem({required this.id, required this.text});

  /// 会话内递增序号（快照与增量同源；**不是**跨设备地址，见 [SnapshotFrame.queuedInputs]）。
  final int id;

  /// 排队输入原文（宿主原样透传，本端不 trim、不预渲染 Markdown）。
  final String text;
}

/// 解析 `queuedInputs` / `items`：单条坏数据跳过而不是抛错。
///
/// 与 [parseQuestions] 同口径——队列是**可选**载荷，一条坏数据不该让整帧快照作废
/// （否则用户既看不到会话内容，也撤不了队列里的其它条）。
/// 但「键存在却不是数组」仍抛：那是形状违规，不是单条数据坏。
///
/// @param raw  字段原始值（`null` = 缺失）
/// @param key  字段名（报错文案用；快照是 `queuedInputs`、增量是 `items`）
List<QueuedInputItem> parseQueuedInputs(Object? raw, {required String key}) {
  if (raw == null) return const <QueuedInputItem>[];
  if (raw is! List<Object?>) {
    throw FrameFormatException('字段 $key 必须是数组');
  }
  final List<QueuedInputItem> result = <QueuedInputItem>[];
  for (final Object? item in raw) {
    if (item is! Map<String, Object?>) continue;
    final Object? id = item['id'];
    final Object? text = item['text'];
    if (id is! int || text is! String) continue;
    result.add(QueuedInputItem(id: id, text: text));
  }
  return result;
}

/// 解析 `state.questions`。
///
/// 缺失 / 非数组 / 单条坏数据一律跳过而不是抛错：提问是**可选**字段，
/// 且一条坏数据不该让整帧快照作废（否则用户既看不到会话内容、也答不了题）。
List<PendingQuestion> parseQuestions(Map<String, Object?> state) {
  final Object? raw = state['questions'];
  if (raw is! List<Object?>) return const <PendingQuestion>[];
  final List<PendingQuestion> result = <PendingQuestion>[];
  for (final Object? item in raw) {
    if (item is! Map<String, Object?>) continue;
    final Object? slot = item['slot'];
    final Object? question = item['question'];
    if (slot is! String || question is! String) continue;
    final Object? options = item['options'];
    final Object? askCallId = item['askCallId'];
    result.add(
      PendingQuestion(
        slot: slot,
        askCallId: askCallId is String ? askCallId : null,
        question: question,
        options: options is List<Object?>
            ? options.whereType<String>().toList(growable: false)
            : const <String>[],
        allowCustom: item['allowCustom'] == true,
      ),
    );
  }
  return result;
}

/// 必填对象字段；缺失即违规。
Map<String, Object?> _requireMap(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is Map<String, Object?>) return value;
  throw FrameFormatException('字段 $key 缺失或不是对象');
}

/// 必填数组字段；缺失即违规。
List<Object?> _requireList(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is List<Object?>) return value;
  throw FrameFormatException('字段 $key 缺失或不是数组');
}

/// 必填字符串数组字段；元素非字符串即违规（宿主端口类型是 `readonly string[]`）。
List<String> _requireStringList(Map<String, Object?> map, String key) {
  final raw = _requireList(map, key);
  final result = <String>[];
  for (final item in raw) {
    if (item is! String) {
      throw FrameFormatException('字段 $key 的元素必须是字符串');
    }
    result.add(item);
  }
  return result;
}

/// 必填「对象数组」字段；缺失即违规。
List<Map<String, Object?>> _requireMapList(
  Map<String, Object?> map,
  String key,
) {
  final raw = _requireList(map, key);
  final result = <Map<String, Object?>>[];
  for (final item in raw) {
    if (item is! Map<String, Object?>) {
      throw FrameFormatException('字段 $key 的元素必须是对象');
    }
    result.add(item);
  }
  return result;
}
