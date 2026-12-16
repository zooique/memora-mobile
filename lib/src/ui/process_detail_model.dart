/// 过程事件展示模型（纯函数，无 UI / 无连接依赖）
///
/// 为什么单独成文件：参数摘要限长、工具状态、任务项状态三条判据是「展示正确性」，
/// 必须能脱离 Widget 单测；塞进 `process_timeline.dart` 会让它们只能靠 pump 间接覆盖。
///
/// 口径参照（跨语言无法共享代码，只能镜像判据，改口径须两边同步）：
///   - 工具行状态 / 失败判据：宿主 `webview/helpers/processFlowModel.ts`
///     （`blocked` 不算失败；`delegate` 四态里只有 `failed` 算失败）；
///   - 参数卡限长：宿主 `webview/helpers/toolCardBody.ts`
///     （长文本键只报字数、普通值 160、命令 2000、原始参数 4000）；
///   - 任务项状态：宿主 `planItemStatesFromEvents`（最后快照 + 其后 boundary 置为进行中）。
/// 数据真源仍是内核 `ProcessEvent` 判别联合，本文件只做展示投影，不另立 DTO 真源。
library;

import 'dart:convert';

/// 长文本参数键：不整段上屏，只报字符数（内容可能是整份文件 / 整段代码）。
const Set<String> LONG_ARG_KEYS = <String>{
  'content',
  'code',
  'old_string',
  'new_string',
  'patch',
  'text',
  'body',
  'edits',
};

/// 普通参数值的单行截断长度（超出省略，细节仍在「原始参数」里）。
const int ARG_VALUE_LIMIT = 160;

/// 命令原文预览上限（heredoc / base64 长命令同样能撑爆 DOM）。
const int COMMAND_PREVIEW_LIMIT = 2000;

/// 「原始参数」块的最大字符数（防整份文件内容进 Widget 树）。
const int RAW_ARGS_LIMIT = 4000;

/// 取字符串字段（缺失 / 类型不符按空串，不猜结构）。
String _text(Object? value) => value is String ? value : '';

/// 取事件载荷（非 Map 按空表，不抛错拖垮整帧）。
Map<String, Object?> _payloadOf(Object? event) {
  if (event is! Map<String, Object?>) return const <String, Object?>{};
  final Object? payload = event['payload'];
  return payload is Map<String, Object?> ? payload : const <String, Object?>{};
}

/// 按长度截断，超限时补省略号（`truncated` 供原始参数块如实标注）。
({String text, bool truncated}) _clip(String value, int limit) {
  if (value.length <= limit) return (text: value, truncated: false);
  return (text: '${value.substring(0, limit)}…', truncated: true);
}

/// 本轮证据中明确标记为「搜索失败」的 `web_search_result` 条数。
///
/// 唯一判据 = 证据载荷 `degraded == true`（内核 `WebSearchExecInfo` /
/// `RoundEvidenceEvent` 同名字段）。失败记录不是搜索结果，故此时 `count` 已为 0；
/// **不能**把 `count == 0` 当失败：那也可能是真零命中，两者结论相反。
/// 旧轮没有该字段 = 未标记，返回 0，不按标题或摘要文案猜测。
int degradedWebSearchCount(Object? rawEvidence) {
  if (rawEvidence is! List<Object?>) return 0;
  int count = 0;
  for (final Object? item in rawEvidence) {
    if (item is! Map<String, Object?> ||
        item['type'] != 'web_search_result') {
      continue;
    }
    final Object? payload = item['payload'];
    if (payload is Map<String, Object?> && payload['degraded'] == true) {
      count++;
    }
  }
  return count;
}

/// 工具结果按 `toolCallId` 建索引（`tool_start` 靠它配对状态与摘要）。
Map<String, Map<String, Object?>> toolResultsById(List<Object?> events) {
  final Map<String, Map<String, Object?>> index =
      <String, Map<String, Object?>>{};
  for (final Object? item in events) {
    if (item is! Map<String, Object?> || item['type'] != 'tool_result')
      continue;
    final Map<String, Object?> payload = _payloadOf(item);
    final String callId = _text(payload['toolCallId']);
    if (callId.isEmpty) continue;
    index[callId] = payload;
  }
  return index;
}

/// 工具行状态（单一推导，摘要计数与明细行共用）。
///
/// 判据与宿主 `processFlowModel.toolRowStatus` / `isToolFailureResult` 同口径：
/// 无结果是进行中；`blocked` 是「被拦下未执行」，恒不算失败；`delegate` 只有
/// `failed` 算失败（`incomplete` / `interrupted` 不是失败）。
class ToolStatusView {
  /// 构造工具状态。
  const ToolStatusView({
    required this.label,
    required this.isBlocked,
    required this.isFailure,
    required this.isRunning,
  });

  /// 展示文案（进行中 / 已拦下 / 成功 / 失败 / 子任务四态）。
  final String label;

  /// 是否被策略拦下（独立计数，不并入失败）。
  final bool isBlocked;

  /// 是否算执行失败。
  final bool isFailure;

  /// 是否仍在执行（`tool_start` 已到、结果未回）。
  final bool isRunning;
}

/// 由工具结果推导工具状态（`result == null` = 进行中）。
ToolStatusView toolStatus(Map<String, Object?>? result) {
  if (result == null) {
    return const ToolStatusView(
      label: '进行中',
      isBlocked: false,
      isFailure: false,
      isRunning: true,
    );
  }
  if (result['blocked'] == true) {
    return const ToolStatusView(
      label: '已拦下',
      isBlocked: true,
      isFailure: false,
      isRunning: false,
    );
  }
  final Object? delegate = result['delegate'];
  if (delegate is Map<String, Object?>) {
    final String terminal = _text(delegate['terminal']);
    switch (terminal) {
      case 'completed':
        return const ToolStatusView(
          label: '子任务完成',
          isBlocked: false,
          isFailure: false,
          isRunning: false,
        );
      case 'incomplete':
        return const ToolStatusView(
          label: '子任务未完成',
          isBlocked: false,
          isFailure: false,
          isRunning: false,
        );
      case 'interrupted':
        return const ToolStatusView(
          label: '子任务中断',
          isBlocked: false,
          isFailure: false,
          isRunning: false,
        );
      case 'failed':
        return const ToolStatusView(
          label: '子任务失败',
          isBlocked: false,
          isFailure: true,
          isRunning: false,
        );
      default:
        break;
    }
  }
  return result['ok'] == false
      ? const ToolStatusView(
          label: '失败',
          isBlocked: false,
          isFailure: true,
          isRunning: false,
        )
      : const ToolStatusView(
          label: '成功',
          isBlocked: false,
          isFailure: false,
          isRunning: false,
        );
}

/// 单个参数值的展示文本（长文本键只报长度；对象 / 数组转 JSON 后截断）。
String summarizeArg(String key, Object? value) {
  if (value is String) {
    if (LONG_ARG_KEYS.contains(key)) return '${value.length} 字符';
    return _clip(value, ARG_VALUE_LIMIT).text;
  }
  if (value is num || value is bool) return value.toString();
  if (value == null) return '';
  String text;
  try {
    text = jsonEncode(value);
  } on Object {
    // 参数来自 JSON.parse，正常不会有环；兜底不抛，避免一条坏参数毁掉整行
    return '';
  }
  return _clip(text, ARG_VALUE_LIMIT).text;
}

/// 工具参数卡（全空 = 没有可展示的参数，行不可展开）。
class ToolArgsView {
  /// 构造参数卡。
  const ToolArgsView({
    required this.command,
    required this.entries,
    required this.raw,
    required this.rawTruncated,
  });

  /// `run_command` 的命令原文（已按 [COMMAND_PREVIEW_LIMIT] 截断；其它工具为空串）。
  final String command;

  /// 参数键值表（值已按 [ARG_VALUE_LIMIT] / 长文本键规则摘要）。
  final List<MapEntry<String, String>> entries;

  /// 原始 JSON（已按 [RAW_ARGS_LIMIT] 截断；非 JSON 时原文回退到这里）。
  final String raw;

  /// 原始 JSON 是否发生过截断（界面据此标注，不冒充完整原文）。
  final bool rawTruncated;

  /// 是否所有展示面都为空（空 = 不渲染展开入口）。
  bool get isEmpty => command.isEmpty && entries.isEmpty && raw.isEmpty;
}

/// 把 `tool_start.payload.args`（JSON 字符串）整理成可扫读的参数卡。
///
/// 边界（不编数据）：只消费参数，不消费结果面——`ProcessEvent` 的结果只有
/// `summary` 字符串，没有 stdout / 行级 diff，所以这里天然不做终端输出 / diff。
ToolArgsView buildToolArgsView(String name, String rawArgs) {
  final String raw = rawArgs.trim();
  if (raw.isEmpty) {
    return const ToolArgsView(
      command: '',
      entries: <MapEntry<String, String>>[],
      raw: '',
      rawTruncated: false,
    );
  }
  Object? decoded;
  try {
    decoded = jsonDecode(raw) as Object?;
  } on FormatException {
    decoded = null;
  }
  // 非 JSON / 非对象：保持原样呈现（不假装能结构化）
  if (decoded is! Map<String, Object?>) {
    final ({String text, bool truncated}) clipped = _clip(raw, RAW_ARGS_LIMIT);
    return ToolArgsView(
      command: '',
      entries: const <MapEntry<String, String>>[],
      raw: clipped.text,
      rawTruncated: clipped.truncated,
    );
  }
  // 命令是 `run_command` 的主内容，摘要成字符数就没用了 ⇒ 单独留原文预览，
  // 并从参数表里剔除（表格里再重复一遍没意义，与宿主 toolCardBody 同口径）
  final bool isCommand = name == 'run_command' && decoded['command'] is String;
  final String command = isCommand
      ? _clip(decoded['command'] as String, COMMAND_PREVIEW_LIMIT).text
      : '';
  final List<MapEntry<String, String>> entries = <MapEntry<String, String>>[];
  for (final MapEntry<String, Object?> entry in decoded.entries) {
    if (isCommand && entry.key == 'command') continue;
    entries.add(
      MapEntry<String, String>(entry.key, summarizeArg(entry.key, entry.value)),
    );
  }
  final ({String text, bool truncated}) clippedRaw = _clip(raw, RAW_ARGS_LIMIT);
  return ToolArgsView(
    command: command,
    entries: entries,
    raw: clippedRaw.text,
    rawTruncated: clippedRaw.truncated,
  );
}

/// 过程摘要（折叠态那一行）。
class ProcessSummary {
  /// 构造摘要。
  const ProcessSummary({required this.text});

  /// 上屏文案（正在执行 / 思考 / 工具 / 失败 / 拦下；无分类时如实报事件条数）。
  final String text;
}

/// 生成折叠态摘要：`正在执行 X · 思考 N 段 · 工具 M 次 · K 失败 · J 拦下`。
///
/// 思考按 `stepIndex` 去重计数（一个 step 一个思考块，与宿主分桶口径一致）；
/// 无任何可分类内容时如实报事件总条数——**不拿工具结果数冒充全部**。
ProcessSummary summarizeProcess(List<Object?> events) {
  final Map<String, Map<String, Object?>> results = toolResultsById(events);
  final Set<String> thoughtSteps = <String>{};
  int tools = 0;
  int failures = 0;
  int blocked = 0;
  String? runningTool;
  for (final Object? item in events) {
    if (item is! Map<String, Object?>) continue;
    final String type = _text(item['type']);
    final Map<String, Object?> payload = _payloadOf(item);
    switch (type) {
      case 'thought':
        final Object? step = payload['stepIndex'];
        thoughtSteps.add(step is int ? 'step:$step' : 'root');
      case 'tool_start':
        tools += 1;
        final String callId = _text(payload['toolCallId']);
        if (callId.isNotEmpty && !results.containsKey(callId)) {
          final String name = _text(payload['name']);
          runningTool = name.isEmpty ? '工具' : name;
        }
      case 'tool_result':
        final ToolStatusView status = toolStatus(payload);
        if (status.isBlocked) blocked += 1;
        if (status.isFailure) failures += 1;
      default:
        break;
    }
  }
  final List<String> parts = <String>[];
  if (runningTool != null) parts.add('正在执行 $runningTool');
  if (thoughtSteps.isNotEmpty) parts.add('思考 ${thoughtSteps.length} 段');
  if (tools > 0) parts.add('工具 $tools 次');
  if (failures > 0) parts.add('$failures 失败');
  if (blocked > 0) parts.add('$blocked 拦下');
  if (parts.isEmpty) {
    // 只剩 meta / 未知事件时，如实报总条数，不编造种类
    return ProcessSummary(text: '${events.length} 条过程记录');
  }
  return ProcessSummary(text: parts.join(' · '));
}

/// 任务项展示行（`plan_snapshot` 终态 + 其后 boundary 覆盖）。
class PlanItemView {
  /// 构造任务项展示行。
  const PlanItemView({
    required this.id,
    required this.title,
    required this.status,
  });

  /// 任务项 id（内核 `planItemId`）。
  final String id;

  /// 展示名（boundary 提供的 title；缺失时按位次显示「任务项 N」）。
  final String title;

  /// 状态（pending / active / done / blocked；未知按空串）。
  final String status;
}

/// 任务项状态下拉（取最后一条 `plan_snapshot`，其后 boundary 覆盖为 active）。
///
/// 与宿主 `planItemStatesFromEvents` 同口径：无快照时只信最后一条 boundary，
/// 其余项不伪造 done——「不知道」就不显示状态，而不是猜一个。
List<PlanItemView> planItemViews(List<Object?> events) {
  int lastSnapshotIndex = -1;
  final Map<String, String> titles = <String, String>{};
  for (int index = 0; index < events.length; index++) {
    final Object? item = events[index];
    if (item is! Map<String, Object?>) continue;
    final String type = _text(item['type']);
    final Map<String, Object?> payload = _payloadOf(item);
    final String id = _text(payload['planItemId']);
    final String title = _text(payload['title']);
    if (type == 'plan_item_boundary' && id.isNotEmpty && title.isNotEmpty) {
      titles[id] = title;
    }
    if (type == 'plan_snapshot') lastSnapshotIndex = index;
  }
  final List<PlanItemView> out = <PlanItemView>[];
  if (lastSnapshotIndex >= 0) {
    final Map<String, Object?> payload = _payloadOf(events[lastSnapshotIndex]);
    final Object? rawItems = payload['items'];
    if (rawItems is List<Object?>) {
      for (final Object? raw in rawItems) {
        if (raw is! Map<String, Object?>) continue;
        final String id = _text(raw['planItemId']);
        if (id.isEmpty) continue;
        out.add(
          PlanItemView(
            id: id,
            title: titles[id] ?? '任务项 ${out.length + 1}',
            status: _text(raw['status']),
          ),
        );
      }
    }
    // 快照之后开始的 boundary ⇒ 进行中（覆盖快照里已过时的待办态）
    for (int index = lastSnapshotIndex + 1; index < events.length; index++) {
      final Object? item = events[index];
      if (item is! Map<String, Object?> ||
          item['type'] != 'plan_item_boundary') {
        continue;
      }
      final String id = _text(_payloadOf(item)['planItemId']);
      if (id.isEmpty) continue;
      final int hit = out.indexWhere((PlanItemView view) => view.id == id);
      if (hit >= 0) {
        out[hit] = PlanItemView(
          id: id,
          title: out[hit].title,
          status: 'active',
        );
      }
    }
    return out;
  }
  // 无快照：只信最后一条 boundary（内核宣告「开始执行」），不回填其余项状态
  for (int index = events.length - 1; index >= 0; index--) {
    final Object? item = events[index];
    if (item is! Map<String, Object?> || item['type'] != 'plan_item_boundary') {
      continue;
    }
    final Map<String, Object?> payload = _payloadOf(item);
    final String id = _text(payload['planItemId']);
    if (id.isEmpty) continue;
    final String title = _text(payload['title']);
    out.add(
      PlanItemView(
        id: id,
        title: title.isEmpty ? '任务项 1' : title,
        status: 'active',
      ),
    );
    break;
  }
  return out;
}

/// 任务项状态文案（空串 = 状态未知，不显示标签）。
String planItemStatusLabel(String status) {
  switch (status) {
    case 'active':
      return '进行中';
    case 'done':
      return '完成';
    case 'blocked':
      return '受阻';
    case 'pending':
      return '待办';
    default:
      return '';
  }
}

/// 中断原因文案（`aborted.payload.stopReason` 三档；未知回退原文）。
String stopReasonText(String? stopReason, String? reason) {
  switch (stopReason) {
    case 'user':
      return '用户停止';
    case 'timeout':
      return '超时';
    case 'interrupted':
      return '中断';
    default:
      return reason == null || reason.isEmpty ? '已中断' : reason;
  }
}

/// 流式错误文案（`error.payload.category` + message；category 只做粗分）。
String errorMessageText(String? category, String? message) {
  final String detail = message == null || message.isEmpty ? '未知错误' : message;
  final String prefix = switch (category) {
    'connection' => '连接错误',
    'timeout' => '超时',
    _ => '错误',
  };
  return '$prefix：$detail';
}
