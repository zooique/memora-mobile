/// 会话行 —— 主页三档列表与宝任务页共用的唯一渲染。
///
/// 为什么外置：两页展示的是同一份 `SessionSummary`（同一宿主投影），
/// 复制一份就会出现「主页有角标、任务页没有」这类同事实两呈现的漂移。
library;

import 'package:material_ui/material_ui.dart';

import '../contract/frame.dart';

/// 会话行（带待审批角标）。
class SessionTile extends StatelessWidget {
  /// 构造会话行。
  ///
  /// @param session 会话摘要（宿主下发）
  /// @param onTap   点击进入详情
  const SessionTile({super.key, required this.session, required this.onTap});

  /// 会话摘要（宿主下发）。
  final SessionSummary session;

  /// 点击进入详情。
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final int pending = session.pendingConfirmCount ?? 0;
    // 待审批优先，「最近结果」让位：有活要你批时，历史结果不该抢注意力
    final (String, Color)? outcome = pending > 0
        ? null
        : _outcomeLabel(session.lastOutcome, colors);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        title: Text(
          session.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        // 副行只放「人能读的时间 + 已发生的结果」；消息条数不上屏（见 _outcomeLabel 注释）
        subtitle: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(_humanTime(session.updatedAt)),
            if (outcome != null) ...<Widget>[
              const SizedBox(width: 8),
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: outcome.$2,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                outcome.$1,
                style: TextStyle(color: outcome.$2, fontSize: 12),
              ),
            ],
          ],
        ),
        trailing: pending > 0
            ? Badge(
                // 角标是「有活要你批」的唯一提示：未订阅该会话也能看到
                label: Text('$pending'),
                backgroundColor: colors.error,
                child: Icon(Icons.chevron_right, color: colors.outline),
              )
            : Icon(Icons.chevron_right, color: colors.outline),
        onTap: onTap,
      ),
    );
  }
}

/// 把宿主下发的 ISO 时间转成人能读的相对时间。
///
/// 宿主原样透传 ISO 8601（如 `2026-11-28T00:37:48.430Z`），直接上屏等于把机器格式摊给人。
/// 解析失败返回原串——宿主将来换格式时至少不丢信息、不崩。
String _humanTime(String iso) {
  final DateTime? at = DateTime.tryParse(iso)?.toLocal();
  if (at == null) return iso;
  final DateTime now = DateTime.now();
  final Duration age = now.difference(at);
  if (age.isNegative || age.inMinutes < 1) return '刚刚';
  if (age.inHours < 1) return '${age.inMinutes} 分钟前';
  // 按「自然日」分档，而不是按小时差——23:50 与次日 00:10 相差 20 分钟，该显示「昨天」
  final DateTime today = DateTime(now.year, now.month, now.day);
  final DateTime day = DateTime(at.year, at.month, at.day);
  final int days = today.difference(day).inDays;
  final String hm =
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  if (days == 0) return '今天 $hm';
  if (days == 1) return '昨天 $hm';
  if (at.year == now.year) return '${at.month}月${at.day}日';
  return '${at.year}年${at.month}月${at.day}日';
}

/// 最近一轮结果的展示标签（**已发生**的结果，不代表当前是否在跑）。
///
/// 取值真源 = 宿主 `lastOutcome`；未知取值不显示（不猜、不新增枚举）。
/// 刻意不造「进行中」：`SessionSummary` 没有相位字段，那个事实只在订阅后的
/// `SessionView.phase` 里——用上一轮结果冒充当前状态就是假事实。
///
/// 三值而非四值（`SESSION-TILE-OUTCOME-STALE-1`）：内核 `RoundStatus` 的 `pending`
/// **不下发**（宿主 `toLastOutcome` 返回 undefined），因为「上一轮结局」在收场前不存在；
/// PC 侧有实时活跃度能压过 lastOutcome，手机侧没有活跃度源，只能靠不下发保持诚实。
(String, Color)? _outcomeLabel(String? outcome, ColorScheme colors) {
  return switch (outcome) {
    'completed' => ('已完成', colors.primary),
    'interrupted' => ('已中断', colors.error),
    'unsettled' => ('未收场', colors.outline),
    _ => null,
  };
}
