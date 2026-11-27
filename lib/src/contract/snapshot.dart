part of 'frame.dart';

/// 下行快照帧（`t:"evt"`、`kind:"snapshot"`）。
///
/// 载荷形态以主仓方案 §6.4 为准：`{rounds, state, pendingQueue, activity}`。
/// `rounds` 只保留原始 JSON 对象层——`TrimmedRound` 的字段级模型等主仓
/// golden fixture 生成器落地后再长；本切片不发明字段名。
final class SnapshotFrame extends WireFrame {
  const SnapshotFrame({
    required this.sid,
    required this.seq,
    required this.state,
    required this.pendingQueue,
    required this.rounds,
    required this.activity,
  });

  /// 从 `evt` 封套构造；缺字段即抛 [FrameFormatException]。
  factory SnapshotFrame.fromEnvelope(Map<String, Object?> envelope) {
    final payload = _requirePayload(envelope);
    return SnapshotFrame(
      sid: _requireString(envelope, 'sid'),
      seq: _requireInt(envelope, 'seq'),
      state: _requireString(payload, 'state'),
      pendingQueue: _requireList(payload, 'pendingQueue'),
      rounds: _requireMapList(payload, 'rounds'),
      activity: _optionalMap(payload, 'activity'),
    );
  }

  /// 会话定址（主仓方案 §6.1：所有业务帧必带）。
  final String sid;

  /// 每会话单调递增；`0` 表示快照（§6.1 / §6.7）。
  final int seq;

  /// turn 相位：`idle` / `running` / `waiting` / `settled`（复用 TurnState）。
  final String state;

  /// 待处理队列（插话 / 待批项）；元素形状按主仓 §6.3 复用 DTO，本切片原样保留。
  final List<Object?> pendingQueue;

  /// 轮次列表；字段级模型待 golden fixture 后再补。
  final List<Map<String, Object?>> rounds;

  /// 活跃度等附加信息（§6.4 示例里是 `{}`）。
  final Map<String, Object?>? activity;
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

  /// 固定错误码之一（枚举真源在主仓方案 §6.2；此处保持字符串，不建第二份枚举）。
  final String code;

  /// 人类可读说明。
  final String? msg;
}

/// 必填数组字段；缺失即违规。
List<Object?> _requireList(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is List<Object?>) return value;
  throw FrameFormatException('字段 $key 缺失或不是数组');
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

/// 可选对象字段。
Map<String, Object?>? _optionalMap(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value == null) return null;
  if (value is Map<String, Object?>) return value;
  throw FrameFormatException('字段 $key 必须是对象');
}
