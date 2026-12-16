/// 过程时间线 —— 把一轮的 `processEvents` 渲染成「一句话摘要 + 按需展开明细」。
///
/// 为什么默认收起：手机一屏放不下几十条过程事件，全铺开会把正文挤出视野；
/// 摘要回答「这一轮跑过什么」，明细回答「具体做了什么」。这不是照搬 PC——
/// PC 是横向平铺，手机是纵向折叠。
///
/// 数据真源：`round.processEvents`（内核 `ProcessEvent` 判别联合，逐字保留，不重造 DTO）。
/// 状态口径与宿主 `processFlowModel` 一致：`tool_result.ok == false` 一律算失败；
/// `blocked == true` 单独标注（被拦下 ≠ 执行失败），手机端不另立第二套判据。
/// 参数卡限长与任务项状态同样镜像宿主 `toolCardBody` / `planItemStatesFromEvents`，
/// 判据收在 `process_detail_model.dart`（纯函数，可离线单测）。
library;

import 'package:material_ui/material_ui.dart';

import 'process_detail_model.dart';

/// 过程时间线（一轮一个实例）。
class ProcessTimeline extends StatefulWidget {
  /// 构造过程时间线。
  const ProcessTimeline({
    super.key,
    required this.events,
    this.degradedSearchCount = 0,
  });

  /// 该轮的过程事件（内核 `ProcessEvent` 原始对象列表）。
  final List<Object?> events;

  /// 该轮证据中明确失败的网络搜索次数（来自 `round.evidence.degraded`）。
  ///
  /// 证据与过程事件是两条数据轨：`tool_result` 仍可能是 `ok=true`（内核把降级行
  /// 交给模型继续处理），所以这里只显示「搜索失败、未产生结果」的事实，不改工具
  /// 状态、不计入执行失败数。缺省 0 = 旧轮无证据，不显示警告。
  final int degradedSearchCount;

  @override
  State<ProcessTimeline> createState() => _ProcessTimelineState();
}

class _ProcessTimelineState extends State<ProcessTimeline> {
  /// 明细是否展开（默认收起：先给摘要，想看再点）。
  bool _expanded = false;

  /// 取字符串字段（缺失 / 类型不符按空串，不猜结构）。
  String _text(Object? value) => value is String ? value : '';

  /// 取事件载荷（非 Map 按空表）。
  Map<String, Object?> _payloadOf(Object? event) {
    if (event is! Map<String, Object?>) return const <String, Object?>{};
    final Object? payload = event['payload'];
    return payload is Map<String, Object?>
        ? payload
        : const <String, Object?>{};
  }

  /// 单条明细行（图标 + 标题 + 内容；失败标红）。
  Widget _row({
    required ColorScheme colors,
    required IconData icon,
    required String title,
    String content = '',
    Color? color,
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
                    style: TextStyle(
                      color: effective,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (content.isNotEmpty)
                    TextSpan(
                      text: '  $content',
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

  /// 任务项状态图标与颜色（未知状态用中性问号，不伪造完成）。
  (IconData, Color) _planIcon(ColorScheme colors, String status) {
    switch (status) {
      case 'done':
        return (Icons.check_circle_outline, colors.primary);
      case 'active':
        return (Icons.radio_button_checked, colors.primary);
      case 'blocked':
        return (Icons.block, colors.error);
      case 'pending':
        return (Icons.radio_button_unchecked, colors.outline);
      default:
        return (Icons.help_outline, colors.outline);
    }
  }

  /// 任务项块（取最后快照 + 其后 boundary 覆盖；空表不渲染）。
  List<Widget> _planItemRows(ColorScheme colors) {
    final List<PlanItemView> items = planItemViews(widget.events);
    if (items.isEmpty) return const <Widget>[];
    return <Widget>[
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 2),
        child: Text(
          '任务项',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colors.outline,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      for (final PlanItemView item in items) _planItemRow(item, colors),
      const Divider(height: 12),
    ];
  }

  /// 单个任务项行（图标 + 标题 + 状态文案）。
  Widget _planItemRow(PlanItemView item, ColorScheme colors) {
    final (IconData, Color) icon = _planIcon(colors, item.status);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: <Widget>[
          Icon(icon.$1, size: 14, color: icon.$2),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          Text(
            planItemStatusLabel(item.status),
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: colors.outline),
          ),
        ],
      ),
    );
  }

  /// 展开后的逐条明细（未识别类型跳过，不伪造）。
  List<Widget> _detailRows(ColorScheme colors) {
    final Map<String, Map<String, Object?>> results = toolResultsById(
      widget.events,
    );
    final List<Widget> rows = <Widget>[];
    int index = 0;
    while (index < widget.events.length) {
      final Object? item = widget.events[index];
      index++;
      if (item is! Map<String, Object?>) continue;
      final String type = _text(item['type']);
      final Map<String, Object?> payload = _payloadOf(item);
      switch (type) {
        case 'thought':
          // 同 step 的连续思考碎片合成一块（一个 step 一个思考块，与宿主分桶同口径）
          final Object? step = payload['stepIndex'];
          final StringBuffer content = StringBuffer(_text(payload['content']));
          while (index < widget.events.length) {
            final Object? next = widget.events[index];
            if (next is! Map<String, Object?> || next['type'] != 'thought') {
              break;
            }
            final Map<String, Object?> nextPayload = _payloadOf(next);
            if (nextPayload['stepIndex'] != step) break;
            content.write('\n${_text(nextPayload['content'])}');
            index++;
          }
          rows.add(
            _row(
              colors: colors,
              icon: Icons.psychology_outlined,
              title: '思考',
              content: content.toString(),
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
        case 'text_self_review':
          rows.add(
            _row(
              colors: colors,
              icon: Icons.fact_check_outlined,
              title: '自审查',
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
        case 'error':
          rows.add(
            _row(
              colors: colors,
              icon: Icons.error_outline,
              title: '出错',
              content: errorMessageText(
                _text(payload['category']),
                _text(payload['message']),
              ),
              color: colors.error,
            ),
          );
        case 'aborted':
          rows.add(
            _row(
              colors: colors,
              icon: Icons.stop_circle_outlined,
              title: '中断',
              content: stopReasonText(
                _text(payload['stopReason']),
                _text(payload['reason']),
              ),
              color: colors.tertiary,
            ),
          );
        case 'tool_start':
          final String callId = _text(payload['toolCallId']);
          rows.add(
            _ToolDetailRow(
              name: _text(payload['name']),
              args: _text(payload['args']),
              result: results[callId],
            ),
          );
        default:
          // tool_result 已配对进 tool_start 行；meta / plan_* / thinking 等不逐条铺
          break;
      }
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final ProcessSummary summary = summarizeProcess(widget.events);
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
                    summary.text,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: colors.outline),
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
                children: <Widget>[
                  ..._planItemRows(colors),
                  ..._detailRows(colors),
                  if (widget.degradedSearchCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Icon(
                            Icons.wifi_off_outlined,
                            size: 14,
                            color: colors.tertiary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              widget.degradedSearchCount == 1
                                  ? '1 次网络搜索失败，未产生搜索结果'
                                  : '${widget.degradedSearchCount} 次网络搜索失败，未产生搜索结果',
                              key: const ValueKey<String>(
                                'process-search-degraded',
                              ),
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: colors.tertiary),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 工具行（可展开参数卡；参数全空时只显示一行，不给假展开入口）。
class _ToolDetailRow extends StatefulWidget {
  /// 构造工具行。
  const _ToolDetailRow({
    required this.name,
    required this.args,
    required this.result,
  });

  /// 工具名（空串 = 未知工具，显示「工具」）。
  final String name;

  /// 原始参数 JSON 字符串（可能为空 / 非 JSON）。
  final String args;

  /// 配对到的结果载荷（null = 仍在执行）。
  final Map<String, Object?>? result;

  @override
  State<_ToolDetailRow> createState() => _ToolDetailRowState();
}

class _ToolDetailRowState extends State<_ToolDetailRow> {
  /// 参数卡是否展开（默认收起：先看工具名与状态）。
  bool _open = false;

  /// 「原始参数」是否展开（默认收起：先看结构化键值）。
  bool _rawOpen = false;

  /// 工具状态图标（进行中 / 拦下 / 失败 / 成功）。
  IconData _icon(ToolStatusView status) {
    if (status.isRunning) return Icons.hourglass_empty;
    if (status.isBlocked) return Icons.block;
    if (status.isFailure) return Icons.error_outline;
    return Icons.build_outlined;
  }

  /// 工具状态颜色（失败红、拦下橙、其余中性）。
  Color _tone(ColorScheme colors, ToolStatusView status) {
    if (status.isFailure) return colors.error;
    if (status.isBlocked) return colors.tertiary;
    return colors.onSurfaceVariant;
  }

  /// 参数卡正文：命令原文 + 键值表 + 原始参数折叠。
  Widget _body(ToolArgsView view, ColorScheme colors) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 20, top: 4, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (view.command.isNotEmpty)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(6),
              ),
              child: SelectableText(
                view.command,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          for (final MapEntry<String, String> entry in view.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 104,
                    child: Text(
                      entry.key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.outline,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(entry.value, style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
            ),
          if (view.raw.isNotEmpty) ...<Widget>[
            InkWell(
              onTap: () => setState(() => _rawOpen = !_rawOpen),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      _rawOpen ? Icons.expand_less : Icons.chevron_right,
                      size: 14,
                      color: colors.outline,
                    ),
                    Text(
                      '原始参数',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.outline,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_rawOpen)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: SelectableText(
                  view.rawTruncated ? '${view.raw}\n（参数已截断）' : view.raw,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final ToolStatusView status = toolStatus(widget.result);
    final ToolArgsView view = buildToolArgsView(widget.name, widget.args);
    final bool hasBody = !view.isEmpty;
    final Color tone = _tone(colors, status);
    final String summary = widget.result == null
        ? ''
        : _stringOf(widget.result!['summary']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        InkWell(
          onTap: hasBody ? () => setState(() => _open = !_open) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(_icon(status), size: 14, color: tone),
                const SizedBox(width: 6),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: <InlineSpan>[
                        TextSpan(
                          text: widget.name.isEmpty ? '工具' : widget.name,
                          style: TextStyle(
                            color: tone,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (summary.isNotEmpty)
                          TextSpan(
                            text: '  $summary',
                            style: TextStyle(color: colors.outline),
                          ),
                        TextSpan(
                          text: '  [${status.label}]',
                          style: TextStyle(color: colors.outline),
                        ),
                      ],
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (hasBody)
                  Icon(
                    _open ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: colors.outline,
                  ),
              ],
            ),
          ),
        ),
        if (hasBody && _open) _body(view, colors),
      ],
    );
  }

  /// 取字符串字段（缺失 / 类型不符按空串）。
  String _stringOf(Object? value) => value is String ? value : '';
}
