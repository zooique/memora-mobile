/// 用户气泡增量合并（纯函数，无 UI / 无连接依赖）
///
/// 设计依据（宿主侧真源 `remoteDeltaDiff.ts` 的 `user_message` spec + 唯一构造点
/// `remoteBridgeProtocol.buildUserMessageDeltaFrame`）：
///   - 气泡真源恒为宿主 `RoundView.userMessage`，手机不猜文本、不用本机时间造 ts；
///   - `roundId` 是轮身份：同轮已有真值则不覆盖（快照更新鲜），空壳则补齐；
///   - 增量只做「建立/补齐」，收场快照仍整体覆盖（与 `process_event_merge.dart` 同口径）。
///
/// 为什么单独成文件：幂等与轮锚判据是「数据正确性」，必须能脱离 socket / Flutter
/// 单测；放进控制器就只能靠真机验，而真机上「任务结束才显示」正是判据失守的形态。
library;

/// 把一条用户气泡增量合并进对应轮次。
///
/// 行为：
///   1. 找到 `roundId` 对应轮 ⇒ 仅当该轮 `userMessage.content` 为空时补齐（幂等）；
///   2. 找不到 ⇒ 建占位轮（带真 `userMessage` / `createdAt` / `status: running`）；
///   3. `createdAt` 缺省时回落 `userMessage.timestamp`，与宿主 `toRoundView` 同口径，
///      不让底栏时钟拿「看到的时刻」冒充「提问的时刻」。
///
/// @param rounds 当前轮次列表（**不被修改**）
/// @param roundId 轮身份（与 `RoundView.id` 同源）
/// @param userMessage 宿主逐字透传的用户消息对象（含 `content` / `timestamp`）
/// @param createdAt 宿主给出的轮起点 ts（可选）
/// @returns 合并后的新轮次列表
List<Map<String, Object?>> mergeUserMessage({
  required List<Map<String, Object?>> rounds,
  required String roundId,
  required Map<String, Object?> userMessage,
  String? createdAt,
}) {
  final List<Map<String, Object?>> next = List<Map<String, Object?>>.of(rounds);
  final int index = next.indexWhere(
    (Map<String, Object?> round) => round['id'] == roundId,
  );
  if (index < 0) {
    next.add(<String, Object?>{
      'id': roundId,
      'userMessage': userMessage,
      'createdAt': createdAt ?? userMessage['timestamp'],
      'status': 'running',
    });
    return next;
  }

  final Map<String, Object?> source = next[index];
  final Object? raw = source['userMessage'];
  final String content = raw is Map<String, Object?> && raw['content'] is String
      ? raw['content']! as String
      : '';
  // 幂等闸：真值已在（正文增量先到建的只是空壳）⇒ 不重写，也不覆盖快照里的更新版本
  if (content.isNotEmpty) return next;

  final Map<String, Object?> merged = Map<String, Object?>.of(source);
  merged['userMessage'] = userMessage;
  merged['createdAt'] = createdAt ?? userMessage['timestamp'];
  next[index] = merged;
  return next;
}
