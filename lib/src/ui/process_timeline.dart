/// 过程时间线 —— 把一轮的 `processEvents` 渲染成「一句话摘要 + 按需展开明细」。
///
/// 为什么默认收起：手机一屏放不下几十条过程事件，全铺开会把正文挤出视野；
/// 摘要回答「这一轮跑过什么」，明细回答「具体做了什么」。这不是照搬 PC——
/// PC 是横向平铺，手机是纵向折叠。
///
/// 数据真源：`round.processEvents`（内核 `ProcessEvent` 判别联合，逐字保留，不重造 DTO）。
/// 状态口径与宿主 `processFlowModel` 一致：`tool_result.ok == false` 一律算失败；
/// `blocked == true` 单独标注（被拦下 ≠ 执行失败），手机端不另立第二套判据。
library;

import 'package:material_ui/material_ui.dart';

/// 过程时间线（一轮一个实例）。
class ProcessTimeline extends StatefulWidget {
  /// 构造过程时间线。
  const ProcessTimeline({super.key, required this.events});

  /// 该轮的过程事件（内核 `ProcessEvent` 原始对象列表）。
  final List<Object?> events;

  @override
  State<ProcessTimeline> createState() => _ProcessTimelineState();
}

class _ProcessTimelineState extends State<ProcessTimeline> {
  /// 明细是否展开（默认收起：先给摘要，想看再点）。
  bool _expanded = false;

  /// 取字符串字段（缺失 / 类型不符按空串，不猜结构）。
  String _text(Object? value) => value is String ? value : '';

  /// 工具结果按 `toolCallId` 建索引（`tool_start` 靠它配对状态与摘要）。
  Map<String, Map<String, Object?>> _toolResults() {
    final Map<String, Map<String, Object?>> index = <String, Map<String, Object?>>{};
    for (final Object? item in widget.events) {
      if (item is! Map<String, Object?> || item['type'] != 'tool_result') continue;
      final Object? payload = item['payload'];
      if (payload is! Map<String, Object?>) continue;
      final String callId = _text(payload['toolCallId']);
      if (callId.isEmpty) continue;
      index[callId] = payload;
    }
    return index;
  }

  /// 摘要行文案：`思考 N 段 · 工具 M 次 · K 失败`（无内容的部分不显示）。
  String _summary() {
    final Map<String, Map<String, Object?>> results = _toolResults();
    int thoughts = 0;
    int tools = 0;
    int failures = 0;
    int blocked = 0;
    for (final Object? item in widget.events) {
      if (item is! Map<String, Object?>) continue;
      final Object? type = item['type'];
      if (type == 'thought') thoughts++;
      if (type == 'tool_start') tools++;
      if (type == 'tool_result') {
        final Object? payload = item['payload'];
        if (payload is Map<String, Object?> && payload['ok'] == false) {
          // blocked 是「被拦下未执行」，与「执行失败」分开计数（与宿主口径一致）
          if (payload['blocked'] == true) {
            blocked++;
          } else {
            failures++;
          }
        }
      }
    }
    final List<String> parts = <String>[];
    if (thoughts > 0) parts.add('思考 $thoughts 段');
    if (tools > 0) parts.add('工具 $tools 次');
    if (failures > 0) parts.add('$failures 失败');
    if (blocked > 0) parts.add('$blocked 拦下');
    if (parts.isEmpty) {
      // 只剩 meta / 未知事件时，如实说「有过程」，不编造种类
      return '${results.length} 条过程记录';
    }
    return parts.join(' · ');
  }

  /// 单条明细行（图标 + 标题 + 内容；失败标红）。
  Widget _row({
    required ColorScheme colors,
    required IconData icon,
    required String title,
    String content = '',
    Color? color,
    String? trailing,
  }) {
    final Color effective = color ?? colors.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 14, color: effective),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  TextSpan(
                    text: title,
                    style: TextStyle(color: effective, fontWeight: FontWeight.w500),
                  ),
                  if (content.isNotEmpty)
                    TextSpan(
                      text: '  $content',
                      style: TextStyle(color: colors.outline),
                    ),
                  if (trailing != null)
                    TextSpan(
                      text: '  [$trailing]',
                      style: TextStyle(color: colors.outline),
                    ),
                ],
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  /// 展开后的逐条明细（未识别类型跳过，不伪造）。
  List<Widget> _detailRows(ColorScheme colors) {
    final Map<String, Map<String, Object?>> results = _toolResults();
    final List<Widget> rows = <Widget>[];
    for (final Object? item in widget.events) {
      if (item is! Map<String, Object?>) continue;
      final Object? type = item['type'];
      final Object? rawPayload = item['payload'];
      final Map<String, Object?> payload = rawPayload is Map<String, Object?>
          ? rawPayload
          : const <String, Object?>{};
      switch (type) {
        case 'thought':
          rows.add(
            _row(
              colors: colors,
              icon: Icons.psychology_outlined,
              title: '思考',
              content: _text(payload['content']),
            ),
          );
        case 'narrate':
          rows.add(
            _row(
              colors: colors,
              icon: Icons.notes_outlined,
              title: '叙述',
              content: _text(payload['content']),
            ),
          );
        case 'background_report':
          rows.add(
            _row(
              colors: colors,
              icon: Icons.dns_outlined,
              title: '后台',
              content: _text(payload['content']),
            ),
          );
        case 'tool_start':
          final String callId = _text(payload['toolCallId']);
          final String name = _text(payload['name']);
          final Map<String, Object?>? result = results[callId];
          final bool hasResult = result != null;
          final bool ok = result?['ok'] != false;
          final bool isBlocked = result?['blocked'] == true;
          rows.add(
            _row(
              colors: colors,
              icon: !hasResult
                  ? Icons.hourglass_empty
                  : (ok ? Icons.build_outlined : Icons.error_outline),
              title: name.isEmpty ? '工具' : name,
              content: _text(result?['summary']),
              // 失败标红；被拦下不算执行失败，不上红
              color: hasResult && !ok && !isBlocked ? colors.error : null,
              trailing: !hasResult
                  ? '进行中'
                  : (isBlocked ? '已拦下' : (ok ? '成功' : '失败')),
            ),
          );
        default:
          // tool_result 已配对进 tool_start 行；meta / plan_* 等本切片不渲染
          break;
      }
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Row(
              children: <Widget>[
                Icon(
                  _expanded ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: colors.outline,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    _summary(),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: colors.outline),
                  ),
                ),
              ],
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _detailRows(colors),
              ),
            ),
        ],
      ),
    );
  }
}
