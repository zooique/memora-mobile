/// 会话三档分区 —— 手机端**唯一**归属判据（纯函数，可离线单测）。
///
/// 对齐 PC `webview/scripts/historyMenuView.ts` 的 `groupOfSession`：
///   - 优先级 `hosted > archived > recent` 是 PC 定案而非随意排序：助手派发的工作会话
///     有独立语义，用户给它打留存标记也不改变「它是助手建的」这个事实；反过来若让
///     archived 优先，同一会话会随用户整理留存区在两组间跳来跳去。
///   - 数据只有一份，分组是**前端过滤**：PC 用 `sessions` 全量 + `archivedIds` 标记 +
///     `origin` 标记；手机桥帧 `session_list_ok` 已带齐同名字段，零协议改动。
///
/// 为什么独立成文件：controller 保留全量会话、主页按档渲染，两边若各判一次就会漂移。
/// 这里收口后，controller 不再剔除留存会话，主页只消费本文件的分区结果。
library;

// handshake.dart 是 frame.dart 的 part，必须经 library 入口导入（直接 import part 会丢符号）。
import '../contract/frame.dart';

/// 会话分组（与 PC `SessionGroup = 'recent' | 'archived' | 'hosted'` 同构）。
enum SessionGroup {
  /// 会话记录：用户自建、未进留存区。
  recent,

  /// 留存区：用户标记留存（只是显示分组，数据一字不动、可逆）。
  archived,

  /// 助手建的：宝派发的工作会话（`origin == 'hosted'`）。
  hosted,
}

/// 单条会话的归属（唯一判据；渲染、计数都消费它）。
SessionGroup groupOfSession(SessionSummary session, Set<String> archivedIds) {
  // hosted 优先：即使被打了留存标记，也仍是「助手建的」那一档。
  if (session.origin == 'hosted') return SessionGroup.hosted;
  return archivedIds.contains(session.sessionId)
      ? SessionGroup.archived
      : SessionGroup.recent;
}

/// 三档分区结果（各组互斥，条目总数恒等于入参会话数）。
typedef SessionGrouped = ({
  List<SessionSummary> recent,
  List<SessionSummary> archived,
  List<SessionSummary> hosted,
});

/// 把会话列表按三档分开（单一真源；不修改入参，组间互斥）。
SessionGrouped partitionSessions(
  Iterable<SessionSummary> sessions,
  Set<String> archivedIds,
) {
  final List<SessionSummary> recent = <SessionSummary>[];
  final List<SessionSummary> archived = <SessionSummary>[];
  final List<SessionSummary> hosted = <SessionSummary>[];
  for (final SessionSummary session in sessions) {
    switch (groupOfSession(session, archivedIds)) {
      case SessionGroup.recent:
        recent.add(session);
      case SessionGroup.archived:
        archived.add(session);
      case SessionGroup.hosted:
        hosted.add(session);
    }
  }
  return (recent: recent, archived: archived, hosted: hosted);
}
