part of 'frame.dart';

/// 流内正文增量帧（`t:"evt"`、`kind:"delta"`、`p.kind:"append_text"`）。
///
/// 字段真源（按优先级）：
///   ① 宿主实现：`remoteBridgeProtocol.buildAppendTextDeltaFrame`（唯一构造点）；
///   ② 方案 §6.4.1（`roundId` + `text` 判别联合）。
/// `text` 是本次新增的**后缀**，不是整段正文；轮身份用 `roundId` 定址。
/// 封套 `seq` 是水位，`roundId` 是轮身份，两者不可互代。
final class AppendTextDeltaFrame extends WireFrame {
  const AppendTextDeltaFrame({
    required this.sid,
    required this.seq,
    required this.roundId,
    required this.text,
  });

  /// 从 `evt(delta)` 封套构造；缺任一必填字段即抛 [FrameFormatException]。
  factory AppendTextDeltaFrame.fromEnvelope(Map<String, Object?> envelope) {
    final payload = _requirePayload(envelope);
    return AppendTextDeltaFrame(
      sid: _requireString(envelope, 'sid'),
      seq: _requireInt(envelope, 'seq'),
      roundId: _requireString(payload, 'roundId'),
      text: _requireString(payload, 'text'),
    );
  }

  /// 会话定址。
  final String sid;

  /// 增量水位（快照恒 0，增量从 1 起，按设备独立递增）。
  final int seq;

  /// 流内轮身份（宿主 `RoundView.id`，与 `PendingLiveRound.roundId` 同源）。
  final String roundId;

  /// 本次新增正文后缀；宿主差分保证非空，空串即契约违规。
  final String text;
}

/// 本轮用户气泡增量帧（`t:"evt"`、`kind:"delta"`、`p.kind:"user_message"`）。
///
/// 字段真源：宿主 `remoteBridgeProtocol.buildUserMessageDeltaFrame`（唯一构造点），
/// 载荷 `userMessage` 逐字透传 `RoundView.userMessage`，本类只校验共有必填字段
/// （`content` / `timestamp`），不重塑消息对象——重塑即第二份 DTO。
///
/// 上屏时机：宿主在轮锚确立那一刻差分产出，不等任务结束；`createdAt` 与
/// `userMessage.timestamp` 同源（对齐 `toRoundView`），空 ts 不猜本机时间。
final class UserMessageDeltaFrame extends WireFrame {
  const UserMessageDeltaFrame({
    required this.sid,
    required this.seq,
    required this.roundId,
    required this.userMessage,
    required this.createdAt,
  });

  /// 从 `evt(delta)` 封套构造；缺必填字段即抛 [FrameFormatException]。
  factory UserMessageDeltaFrame.fromEnvelope(Map<String, Object?> envelope) {
    final payload = _requirePayload(envelope);
    final userMessage = _requireMap(payload, 'userMessage');
    _requireString(userMessage, 'content');
    final timestamp = _requireString(userMessage, 'timestamp');
    final Object? rawCreatedAt = payload['createdAt'];
    return UserMessageDeltaFrame(
      sid: _requireString(envelope, 'sid'),
      seq: _requireInt(envelope, 'seq'),
      roundId: _requireString(payload, 'roundId'),
      userMessage: userMessage,
      createdAt: rawCreatedAt is String && rawCreatedAt.isNotEmpty
          ? rawCreatedAt
          : timestamp,
    );
  }

  /// 会话定址。
  final String sid;

  /// 增量水位（封套序号）。
  final int seq;

  /// 流内轮身份（宿主 `RoundView.id`）。
  final String roundId;

  /// 宿主逐字透传的用户消息对象。
  final Map<String, Object?> userMessage;

  /// 轮起点 ts（缺省回落 `userMessage.timestamp`）。
  final String createdAt;
}

/// 过程事件增量帧（`t:"evt"`、`kind:"delta"`、`p.kind:"process_event"`）。
///
/// 字段真源：宿主 `remoteBridgeProtocol.buildProcessEventDeltaFrame`（唯一构造点）
/// 逐字透传内核 `roundStore.ts` 的 `ProcessEvent` 判别联合。本类只校验该联合
/// **所有变体共有**的四字段（`type` / `seq` / `ts` / `payload`），不复制各变体的
/// 载荷形状，也不按 `type` 分支——那会把内核判别联合变成第二真源。
///
/// `eventSeq` 是轮内事件序号（幂等键），与封套水位 `seq` 是两个维度。
final class ProcessEventDeltaFrame extends WireFrame {
  const ProcessEventDeltaFrame({
    required this.sid,
    required this.seq,
    required this.roundId,
    required this.event,
    required this.eventSeq,
  });

  /// 从 `evt(delta)` 封套构造；共用字段缺失或类型不符即抛 [FrameFormatException]。
  factory ProcessEventDeltaFrame.fromEnvelope(Map<String, Object?> envelope) {
    final payload = _requirePayload(envelope);
    final event = _requireMap(payload, 'event');
    // 四个共有字段全验：缺字段的坏帧不能靠「原样透传」混过契约门。
    _requireString(event, 'type');
    final eventSeq = _requireInt(event, 'seq');
    _requireString(event, 'ts');
    _requireMap(event, 'payload');
    return ProcessEventDeltaFrame(
      sid: _requireString(envelope, 'sid'),
      seq: _requireInt(envelope, 'seq'),
      roundId: _requireString(payload, 'roundId'),
      event: event,
      eventSeq: eventSeq,
    );
  }

  /// 会话定址。
  final String sid;

  /// 增量水位（封套序号，按设备独立递增）。
  final int seq;

  /// 流内轮身份。
  final String roundId;

  /// 内核 `ProcessEvent` 原始对象，逐字保留，不重塑字段。
  final Map<String, Object?> event;

  /// 轮内事件序号（幂等键，来源 `event.seq`）。
  final int eventSeq;
}

/// 待发送队列整份增量帧（`t:"evt"`、`kind:"delta"`、`p.kind:"queue"`）。
///
/// 字段真源：宿主 `remoteBridgeProtocol.buildQueueDeltaFrame`（唯一构造点）。
///
/// ⚠️ **整份替换，不是逐条增量**：`items` 就是该会话当前的完整队列。
/// 为什么不发逐条 diff：队列短，而条目没有稳定的跨设备地址（`id` 会话内递增、
/// 重启归零），逐条 diff 会造出第二套身份判据（宿主 `remoteDeltaDiff` 注释同一结论）。
/// 因此空数组也是有效载荷——它表示「队列空了」，必须整份覆盖掉本端旧值。
final class QueueDeltaFrame extends WireFrame {
  const QueueDeltaFrame({
    required this.sid,
    required this.seq,
    required this.items,
  });

  /// 从 `evt(delta)` 封套构造；`items` 缺失或非数组即抛 [FrameFormatException]。
  factory QueueDeltaFrame.fromEnvelope(Map<String, Object?> envelope) {
    final payload = _requirePayload(envelope);
    final Object? raw = payload['items'];
    if (raw is! List<Object?>) {
      throw const FrameFormatException('字段 items 缺失或不是数组');
    }
    return QueueDeltaFrame(
      sid: _requireString(envelope, 'sid'),
      seq: _requireInt(envelope, 'seq'),
      items: parseQueuedInputs(raw, key: 'items'),
    );
  }

  /// 会话定址。
  final String sid;

  /// 增量水位（按设备独立递增）。
  final int seq;

  /// 该会话当前的完整待发送队列（顺序即撤回命令的下标序）。
  final List<QueuedInputItem> items;
}
