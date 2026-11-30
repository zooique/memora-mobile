/// 宝对话流里的派活卡 —— 纯数据投影（无 Flutter 依赖，可离线单测）
///
/// 语义对齐 PC（真源按优先级）：
///   ① `hosts/memora-vscode/src/webview/helpers/processEventText.ts`
///      `dispatchedSidTextsFromEvents` / `isAcceptedDispatchResult` / `parseCreateSessionSid`；
///   ② `hosts/memora-vscode/src/webview/helpers/dispatchSessionCard.ts`
///      `renderDispatchCards`（存在性只认派发清单；锚点决定插在哪轮；拼不出锚点落流尾）；
///   ③ 本仓 `docs` 无第二份协议：派发清单来自 `session_list_ok.dispatchedSessions`，
///      锚点来自快照轮的 `processEvents`，两端都只读、不发明字段。
///
/// 身份 = `(sid, roundId)`：同一会话在不同轮派活 = 多张同名卡，各自钉在触发轮，
/// 后续新轮不移动旧卡。**只有宝会话页消费本文件**（普通会话没有派发语义）。
///
/// 边界（如实写清）：
///   - 只认「业务已受理」的派发（内核 `ok` + 回执摘要里的业务 `ok:true`），失败调用不出卡；
///   - 锚点轮不在当前快照窗口（60 轮）或过程事件被 50 条裁剪时，卡落流尾而不是消失；
///   - 运行态只读 `runningIds`（列表刷新时的快照），不轮询、不实时推送。
library;

import 'dart:convert';

import '../contract/frame.dart';

/// 新建会话的工具名（与宿主 `shared/constants.ts` 的 `CREATE_SESSION_TOOL_NAME` 逐字同值）。
///
/// 这里是**契约消费侧的镜像字面量**，不是第二定义：宿主改值时本仓测试会先红，
/// 提醒按 `.trae/rules/contract-source.md` 回主仓对齐，而不是让手机悄悄失配。
const String CREATE_SESSION_TOOL_NAME = 'create_session';

/// 派活到既有会话的工具名（与宿主 `SEND_TO_SESSION_TOOL_NAME` 逐字同值）。
const String SEND_TO_SESSION_TOOL_NAME = 'send_to_session';

/// 回执摘要里的「业务已受理」标记（`{"ok":true,...}`，允许单/双引号与空白）。
final RegExp _acceptedResultPattern = RegExp(r'''["']?ok["']?\s*:\s*true''');

/// 新建会话回执摘要里的 sid（宿主 `serializeCreateSessionResult` 的文本契约）。
final RegExp _createResultSidPattern = RegExp(
  r'''["']?sid["']?\s*:\s*["']([^"']+)["']''',
);

/// 一次成功盖章的派发（sid + 派活原文 + 形态）。
///
/// `text` 是跨会话定位锚：助手轮 `tool_start.args.text` 逐字成为目标轮
/// `userMessage.content`，点击卡片时用它找目标轮；拿不到就是空串（只打开会话）。
typedef DispatchSidText = ({String sid, String text, String via});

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

  /// 触发派活的那一轮 id（与本轮过程事件同一个 `round.id`）。
  final String roundId;

  /// 派活原文（空串 = 事件里没有 args.text，不产生定位锚）。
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

/// 从一轮过程事件解析「成功盖章的 (sid, 原文)」列表。
///
/// 与宿主 `dispatchedSidTextsFromEvents` 同一解析契约：
///   - `send_to_session` 成功：sid / text 都在 `tool_start.args`，用 `toolCallId` 配对回执；
///   - `create_session` 成功：text 在 `args.text`，sid 在 `tool_result.summary`；
///   - 业务受理判据 = 内核 `ok` + 摘要含业务 `ok:true`（只看内核 ok 会把 E_BUSY 当成功）。
///
/// 参数形状不符 / args 不是合法 JSON 一律跳过（与宿主 `parseToolArgs` 同宽容口径），
/// 不因为一条坏事件丢掉整轮其它锚点。
List<DispatchSidText> dispatchSidTextsFromEvents(List<Object?> events) {
  final List<DispatchSidText> out = <DispatchSidText>[];
  /// send_to_session：toolCallId → (sid, text)，回执本身不带 sid。
  final Map<String, ({String sid, String text})> sendByCall =
      <String, ({String sid, String text})>{};
  /// create_session：toolCallId → text，sid 要等回执摘要。
  final Map<String, String> createTextByCall = <String, String>{};
  for (final Object? raw in events) {
    if (raw is! Map<String, Object?>) continue;
    final Object? type = raw['type'];
    final Object? rawPayload = raw['payload'];
    if (rawPayload is! Map<String, Object?>) continue;
    final String? name = _stringOf(rawPayload['name']);
    if (name == null) continue;
    if (type == 'tool_start') {
      final String? callId = _stringOf(rawPayload['toolCallId']);
      if (callId == null) continue;
      if (name == CREATE_SESSION_TOOL_NAME) {
        final Map<String, Object?> args = _parseToolArgs(rawPayload['args']);
        final String? text = _argString(args, 'text');
        if (text != null) createTextByCall[callId] = text;
        continue;
      }
      if (name == SEND_TO_SESSION_TOOL_NAME) {
        final Map<String, Object?> args = _parseToolArgs(rawPayload['args']);
        final String? sid = _argString(args, 'sid');
        if (sid != null) {
          sendByCall[callId] = (
            sid: sid,
            text: _argString(args, 'text') ?? '',
          );
        }
      }
      continue;
    }
    if (type != 'tool_result') continue;
    if (!_isAcceptedDispatchResult(name, rawPayload)) continue;
    final String? callId = _stringOf(rawPayload['toolCallId']);
    if (callId == null) continue;
    if (name == CREATE_SESSION_TOOL_NAME) {
      final String? sid = parseCreateSessionSid(
        _stringOf(rawPayload['summary']) ?? '',
      );
      if (sid != null) {
        out.add((
          sid: sid,
          text: createTextByCall[callId] ?? '',
          via: 'create',
        ));
      }
      continue;
    }
    if (name == SEND_TO_SESSION_TOOL_NAME) {
      final ({String sid, String text})? send = sendByCall[callId];
      if (send != null) {
        out.add((sid: send.sid, text: send.text, via: 'delegate'));
      }
    }
  }
  return out;
}

/// 解析 `create_session` 回执摘要里的新会话 sid；解析不到返回 null（不编 sid）。
String? parseCreateSessionSid(String summary) {
  if (summary.isEmpty) return null;
  final RegExpMatch? match = _createResultSidPattern.firstMatch(summary);
  return match?.group(1);
}

/// 从整份快照轮次解析派发锚，并按 `(sid, roundId)` 去重。
///
/// 快照的 `processEvents` 可能被宿主裁到最近 N 条（trimmed），此时早期锚点可能
/// 只剩 `tool_result` 没有 `tool_start`——解析不出就不产锚点，由上层落流尾兜底。
List<DispatchAnchor> dispatchAnchorsFromRounds(
  List<Map<String, Object?>> rounds,
) {
  final List<DispatchAnchor> out = <DispatchAnchor>[];
  final Set<String> seen = <String>{};
  for (final Map<String, Object?> round in rounds) {
    final Object? roundId = round['id'];
    if (roundId is! String || roundId.isEmpty) continue;
    final Object? rawEvents = round['processEvents'];
    if (rawEvents is! List<Object?>) continue;
    for (final DispatchSidText item in dispatchSidTextsFromEvents(rawEvents)) {
      if (!seen.add(_entryKey(item.sid, roundId))) continue;
      out.add(
        DispatchAnchor(
          sid: item.sid,
          roundId: roundId,
          text: item.text,
          via: item.via,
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
///   2. 同 sid 的每个锚点各出一张卡，钉在该锚点轮之后；同一 `(sid, roundId)` 只出一张；
///   3. 锚点轮不在当前轮次窗口（60 轮裁剪）⇒ 该卡落流尾；
///   4. 清单里有、但整轮解析不出锚点（事件被 50 条裁剪 / 旧宿主无过程事件）⇒ 落流尾，
///      不凭空消失（PC 同一兜底心智）。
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
  // 锚点只能钉在本窗口真实存在的轮上；不存在的轮 = 已裁掉，退化为流尾。
  final Set<String> roundIds = <String>{};
  for (final Map<String, Object?> round in rounds) {
    final Object? roundId = round['id'];
    if (roundId is String && roundId.isNotEmpty) roundIds.add(roundId);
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
      tailCards.add(cardFor(meta));
      continue;
    }
    for (final DispatchAnchor anchor in anchors) {
      if (!seenIdentity.add(_entryKey(meta.sid, anchor.roundId))) continue;
      final DispatchCardSpec card = cardFor(
        meta,
        roundId: anchor.roundId,
        text: anchor.text,
      );
      if (roundIds.contains(anchor.roundId)) {
        (cardsAfterRound[anchor.roundId] ??= <DispatchCardSpec>[]).add(card);
      } else {
        // 锚点轮被快照窗口裁掉：仍在派发清单里 ⇒ 落流尾，不丢卡。
        tailCards.add(cardFor(meta, text: anchor.text));
      }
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

/// 回执是否「业务已受理」（只对派发工具成立）。
bool _isAcceptedDispatchResult(String name, Map<String, Object?> payload) {
  if (payload['ok'] != true) return false;
  if (name != CREATE_SESSION_TOOL_NAME && name != SEND_TO_SESSION_TOOL_NAME) {
    return false;
  }
  final Object? summary = payload['summary'];
  if (summary is! String) return false;
  return _acceptedResultPattern.hasMatch(summary);
}

/// 解析工具 args（宿主下发为 JSON 字符串；也容忍已是对象）。
Map<String, Object?> _parseToolArgs(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is! String || raw.isEmpty) return const <String, Object?>{};
  try {
    final Object? decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) return decoded;
  } on FormatException {
    // 坏 JSON = 无参数（与宿主 parseToolArgs 同口径），不拖垮整轮解析
  }
  return const <String, Object?>{};
}

/// 取非空字符串字段（缺失 / 类型不符 / 空串 = null）。
String? _stringOf(Object? value) {
  if (value is String && value.isNotEmpty) return value;
  return null;
}

/// 取工具 args 里的非空字符串参数。
String? _argString(Map<String, Object?> args, String key) => _stringOf(args[key]);
