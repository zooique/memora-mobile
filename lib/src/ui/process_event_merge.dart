/// 过程事件增量合并（纯函数，无 UI / 无连接依赖）
///
/// 为什么单独成文件：合并判据（幂等 / 排序 / 占位轮）是「数据正确性」，
/// 必须能脱离 socket 单测；放进控制器会让这些判据只能靠真机验。
///
/// 设计依据（宿主侧真源 `remoteBridgeProtocol.buildProcessEventDeltaFrame`）：
///   - 快照里 `round.processEvents` 是唯一真相，增量只做追加，不做任何状态推断；
///   - 事件自带 `seq` 是**轮内序号**，与封套水位 `seq` 是两个维度，幂等与排序都按它；
///   - 快照未到时先建占位轮（与正文增量同口径），后续快照整体覆盖，避免流中丢事件。
library;

/// 把一条过程事件合并进对应轮次。
///
/// 行为：
///   1. 找到 `roundId` 对应的轮；找不到则先建占位轮（`status: running`）；
///   2. 同一事件 `seq` 已存在 ⇒ 不重复入列（重连 / 重发不会翻倍）；
///   3. 入列后按事件 `seq` 升序稳定排序（乱序到达也不打乱时间线）。
///
/// @param rounds 当前轮次列表（**不被修改**）
/// @param roundId 事件所属轮次 id
/// @param eventSeq 事件在轮内的序号（幂等键）
/// @param event 事件原始对象（`type` / `seq` / `ts` / `payload`，逐字保留）
/// @returns 合并后的新轮次列表
List<Map<String, Object?>> mergeProcessEvent({
  required List<Map<String, Object?>> rounds,
  required String roundId,
  required int eventSeq,
  required Map<String, Object?> event,
}) {
  // 浅拷贝外层：只替换被命中的那一轮，其余引用原样保留
  final List<Map<String, Object?>> next = List<Map<String, Object?>>.of(rounds);
  int index = next.indexWhere(
    (Map<String, Object?> round) => round['id'] == roundId,
  );
  if (index < 0) {
    // 快照未到：先落占位轮，等快照整体覆盖（不在此处编造用户消息 / 相位）
    next.add(<String, Object?>{'id': roundId, 'status': 'running'});
    index = next.length - 1;
  }

  final Map<String, Object?> source = next[index];
  final Object? rawEvents = source['processEvents'];
  final List<Object?> events = rawEvents is List<Object?>
      ? List<Object?>.of(rawEvents)
      : <Object?>[];

  // 幂等闸：同一轮内事件序号唯一（宿主重发 / 重连补发都靠它去重）
  final bool duplicate = events.any(
    (Object? item) => item is Map<String, Object?> && item['seq'] == eventSeq,
  );
  if (!duplicate) {
    events.add(event);
    events.sort(_byEventSeq);
  }

  // 只替换命中轮的 map，不动其它轮（避免整表深拷贝）
  final Map<String, Object?> merged = Map<String, Object?>.of(source);
  merged['processEvents'] = events;
  next[index] = merged;
  return next;
}

/// 按事件轮内序号升序比较（非 int 的坏数据按 0 处理，不抛错拖垮整帧）。
int _byEventSeq(Object? left, Object? right) {
  final int leftSeq = left is Map<String, Object?> && left['seq'] is int
      ? left['seq']! as int
      : 0;
  final int rightSeq = right is Map<String, Object?> && right['seq'] is int
      ? right['seq']! as int
      : 0;
  return leftSeq.compareTo(rightSeq);
}
