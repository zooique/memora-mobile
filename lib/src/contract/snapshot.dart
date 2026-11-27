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
    required this.rounds,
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
      rounds: _requireMapList(payload, 'rounds'),
    );
  }

  /// 会话定址（方案 §6.1：所有业务帧必带）。
  final String sid;

  /// 每会话单调递增；`0` 表示快照（§6.1 / §6.7）。当前桥只发快照，恒为 0。
  final int seq;

  /// `TurnState` 原始对象（宿主 `protocol.ts` 的唯一相位形态）。
  final Map<String, Object?> state;

  /// 相位字符串（`state.phase`）：`idle` / `running` / `waiting` / `settled`。
  final String phase;

  /// 待处理队列（宿主端口类型是 `readonly string[]`）。
  final List<String> pendingQueue;

  /// 轮次列表（已由宿主 `remoteSnapshotTrim` 裁剪）；字段级模型待 golden fixture 后再补。
  final List<Map<String, Object?>> rounds;
}

/// 下行错误帧（`t:"err"`）；`ch` 必带（§6.1 / §6.5）。
final class ErrFrame extends WireFrame {
  const ErrFrame({
    required this.ch,
    required this.rid,
    required this.code,
    required this.msg,
  });

  /// 从 `err` 封套构造；缺 `ch` / `code` 即抛 [FrameFormatException]。
  factory ErrFrame.fromEnvelope(Map<String, Object?> envelope) {
    return ErrFrame(
      ch: _requireString(envelope, 'ch'),
      rid: _optionalString(envelope, 'rid'),
      code: _requireString(envelope, 'code'),
      msg: _optionalString(envelope, 'msg'),
    );
  }

  /// 该错误针对哪条通道（`ctl` / `cmd` / `events` / `blob`）。
  final String ch;

  /// 上行请求 id；`ctl` 面错误可能没有（如 `bad_passcode`）。
  final String? rid;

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
