/// 宝对话流里的派活卡 —— 纯数据投影（无 Flutter 依赖，可离线单测）
///
/// 语义对齐 PC，但**轮锚只读宿主下发的记录**（不再从过程事件流水现场解析）：
///   ① `rounds[].dispatchedTo`（宿主 `remoteSnapshotTrim.trimRound` 投影）=
///      「这一轮成功派了哪些会话」的唯一读口；记录由宿主从**未裁剪**的轮内过程事件解析，
///      手机侧事件被裁到 50 条也不影响贴卡位置；
///   ② 存在性与展示名仍来自 `session_list_ok.dispatchedSessions`（与 PC 同一判据）；
///   ③ 记录缺失时按 PC 语义兜底：在跑 → 卡落流尾；已收场 → 不出卡（不凭存在性编卡）。
///
/// 身份 = `(sid, roundId)`：同一会话在不同轮派活 = 多张同名卡，各自钉在触发轮，
/// 后续新轮不移动旧卡。**只有宝会话页消费本文件**（普通会话没有派发语义）。
///
/// 边界（如实写清）：
///   - 只认「业务已受理」的派发（判据在宿主解析侧，受理失败不产记录、不出卡）；
///   - 记录轮不在当前快照窗口（60 轮）时，卡落流尾而不是消失；
///   - 运行态只读 `runningIds`（列表刷新时的快照），不轮询、不实时推送。
library;

import '../contract/frame.dart';

/// 一轮派发锚：某次盖章发生在哪个触发轮（身份键的另一半）。
final class DispatchAnchor {
  const DispatchAnchor({
    required this.sid,
    required this.roundId,
    required this.text,
    required this.via,
  });

  /// 目标会话 id。
  final String sid;

  /// 触发派活的那一轮 id（记录所在的轮）。
  final String roundId;

  /// 派活原文（空串 = 记录里没有 text，不产生跨会话定位锚）。
  final String text;

  /// 派发形态（`create` / `delegate`；只透传，不参与展示）。
  final String via;
}

/// 一张派活卡的展示数据（标题 / 运行态 / 锚点都在构造时定好，渲染层不再推断）。
final class DispatchCardSpec {
  const DispatchCardSpec({
    required this.sid,
    required this.title,
    required this.running,
    this.roundId,
    this.text,
  });

  /// 目标会话 id（点击导航的定址键）。
  final String sid;

  /// 展示名（调用方按 sid 查会话列表，缺省已回落 sid）。
  final String title;

  /// 是否正在跑流（只来自宿主 `runningIds`）。
  final bool running;

  /// 触发轮 id；null = 锚点拼不出，卡落流尾。
  final String? roundId;

  /// 派活原文；null / 空串 = 打开会话时停在最新轮（不做跨会话定位）。
  final String? text;

  /// 卡片身份键（`(sid, roundId)`；无锚卡用 `tail` 区分）。
  String get identity => _entryKey(sid, roundId ?? '');
}

/// 时间线元素：一轮对话，或插在某轮之后（/ 流尾）的一张派活卡。
sealed class DispatchTimelineItem {
  const DispatchTimelineItem();
}

/// 一轮对话（`rounds` 里的下标，渲染层据此取原始轮对象）。
final class DispatchRoundItem extends DispatchTimelineItem {
  const DispatchRoundItem({required this.roundIndex});

  /// 在 `SessionView.rounds` 里的下标。
  final int roundIndex;
}

/// 一张派活卡。
final class DispatchCardItem extends DispatchTimelineItem {
  const DispatchCardItem({required this.card});

  /// 卡片数据。
  final DispatchCardSpec card;
}

/// 从快照轮次读取宿主投影的派发记录，并按 `(sid, roundId)` 去重。
///
/// 唯一数据源 = `round['dispatchedTo']`（宿主从**未裁剪**的轮内过程事件解析后随快照下发）。
/// 形状不符的条目逐条跳过（不拖垮整轮其它记录）；没有该键 = 该轮无记录（旧宿主 / 无派发），
/// 由上层按「在跑落流尾 / 已收场不出卡」兜底——**不再回退解析 processEvents**。
List<DispatchAnchor> dispatchAnchorsFromRounds(
  List<Map<String, Object?>> rounds,
) {
  final List<DispatchAnchor> out = <DispatchAnchor>[];
  final Set<String> seen = <String>{};
  for (final Map<String, Object?> round in rounds) {
    final Object? roundId = round['id'];
    if (roundId is! String || roundId.isEmpty) continue;
    final Object? rawRecords = round['dispatchedTo'];
    if (rawRecords is! List<Object?>) continue;
    for (final Object? raw in rawRecords) {
      if (raw is! Map<String, Object?>) continue;
      final String? sid = _stringOf(raw['sid']);
      if (sid == null) continue;
      if (!seen.add(_entryKey(sid, roundId))) continue;
      out.add(
        DispatchAnchor(
          sid: sid,
          roundId: roundId,
          text: _stringOf(raw['text']) ?? '',
          via: _stringOf(raw['via']) ?? 'delegate',
        ),
      );
    }
  }
  return out;
}

/// 把轮次与派发清单铺成「轮 / 卡」时间线（对话流内插卡的唯一排布判据）。
///
/// 规则（对齐 PC `renderDispatchCards`）：
///   1. 存在性只认 [dispatchedSessions]：清单里没有的 sid 一律不出卡（残留快照不编卡）；
///   2. 同 sid 的每个记录各出一张卡，钉在该记录轮之后；同一 `(sid, roundId)` 只出一张；
///   3. 记录随所在轮到达 ⇒ 记录轮被 60 轮窗口裁掉时记录一并消失，按「无记录」兜底；
///   4. 清单里有、但没有该会话的任何派发记录 ⇒ **对齐 PC**：只有正在跑时先落一张
///      无锚卡（等回执），已收场不凭存在性编卡。
///
/// @param rounds 当前会话快照轮次（顺序即展示顺序）
/// @param dispatchedSessions 宿主派发清单（存在性唯一闸门）
/// @param runningIds 宿主在跑集合（只用于运行中圆点）
/// @param titleFor sid → 展示名（调用方按会话列表查，缺省回落 sid）
List<DispatchTimelineItem> buildDispatchTimeline({
  required List<Map<String, Object?>> rounds,
  required List<DispatchedSession> dispatchedSessions,
  required Set<String> runningIds,
  required String Function(String sid) titleFor,
}) {
  final Map<String, List<DispatchAnchor>> anchorsBySid =
      <String, List<DispatchAnchor>>{};
  for (final DispatchAnchor anchor in dispatchAnchorsFromRounds(rounds)) {
    (anchorsBySid[anchor.sid] ??= <DispatchAnchor>[]).add(anchor);
  }
  final Map<String, List<DispatchCardSpec>> cardsAfterRound =
      <String, List<DispatchCardSpec>>{};
  final List<DispatchCardSpec> tailCards = <DispatchCardSpec>[];
  final Set<String> seenSid = <String>{};
  final Set<String> seenIdentity = <String>{};

  /// 造一张卡（标题 / 运行态在这里一次定好）。
  DispatchCardSpec cardFor(
    DispatchedSession meta, {
    String? roundId,
    String? text,
  }) {
    final String title = titleFor(meta.sid);
    return DispatchCardSpec(
      sid: meta.sid,
      title: title.isEmpty ? meta.sid : title,
      running: runningIds.contains(meta.sid),
      roundId: roundId,
      text: (text ?? '').isEmpty ? null : text,
    );
  }

  for (final DispatchedSession meta in dispatchedSessions) {
    // 宿主清单已按 sid 去重；手机再挡一次，避免坏数据让同会话出现两张无锚卡。
    if (!seenSid.add(meta.sid)) continue;
    final List<DispatchAnchor> anchors =
        anchorsBySid[meta.sid] ?? const <DispatchAnchor>[];
    if (anchors.isEmpty) {
      // 记录缺失（旧宿主 / 该会话本轮无记录）：与 PC 同一兜底——只在「正在跑」时
      // 先出一张无锚卡落流尾；已收场不凭存在性编卡（否则残留清单会凭空插卡）。
      if (runningIds.contains(meta.sid)) tailCards.add(cardFor(meta));
      continue;
    }
    for (final DispatchAnchor anchor in anchors) {
      if (!seenIdentity.add(_entryKey(meta.sid, anchor.roundId))) continue;
      // 记录由本窗口的轮携带 ⇒ 记录轮必然在当前轮次里，直接钉在它之后。
      (cardsAfterRound[anchor.roundId] ??= <DispatchCardSpec>[]).add(
        cardFor(meta, roundId: anchor.roundId, text: anchor.text),
      );
    }
  }

  final List<DispatchTimelineItem> items = <DispatchTimelineItem>[];
  for (int index = 0; index < rounds.length; index++) {
    items.add(DispatchRoundItem(roundIndex: index));
    final Object? roundId = rounds[index]['id'];
    if (roundId is! String) continue;
    final List<DispatchCardSpec>? cards = cardsAfterRound[roundId];
    if (cards == null) continue;
    for (final DispatchCardSpec card in cards) {
      items.add(DispatchCardItem(card: card));
    }
  }
  for (final DispatchCardSpec card in tailCards) {
    items.add(DispatchCardItem(card: card));
  }
  return items;
}

/// 在轮次里找「用户气泡正文逐字等于 [text]」的那一轮；找不到返回 -1。
///
/// 判据与 PC `data-dispatch-text` 同口径：派活原文逐字成为目标轮用户消息，
/// 不做模糊匹配（近似匹配会把历史里相似的一句当成目标，滚错轮）。
int roundIndexForText(List<Map<String, Object?>> rounds, String text) {
  if (text.isEmpty) return -1;
  for (int index = 0; index < rounds.length; index++) {
    final Object? message = rounds[index]['userMessage'];
    if (message is Map<String, Object?> && message['content'] == text) {
      return index;
    }
  }
  return -1;
}

/// 身份键：带长度前缀，避免 sid / roundId 含分隔符时串键（与 PC 同形）。
String _entryKey(String sid, String roundId) => '${sid.length}:$sid:$roundId';

/// 取非空字符串字段（缺失 / 类型不符 / 空串 = null）。
String? _stringOf(Object? value) {
  if (value is String && value.isNotEmpty) return value;
  return null;
}
