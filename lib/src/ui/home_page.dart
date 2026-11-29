/// 主页 —— 单页聚合：宝入口 + 会话列表（三档互斥）+ 连接状态。
///
/// 为什么不是底部 tabbar：宝对话与工作会话是「两个目的地」，不是两套并列常驻功能；
/// 入口会继续长（设备、审批、自动化），底部常驻导航会把空间吃死（2026-11-28 拍板）。
/// 会话列表内的三档切换 != 底部导航 tabbar：前者只是「看哪一组」，后者是常驻目的地。
///
/// 分组判据用宿主的 `origin` + `archivedIds`（`hosted` = 宝创建 / 派发），不靠标题猜；
/// 唯一实现在 `session_groups.dart`（对齐 PC `historyMenuView.groupOfSession`）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';

import 'connection_controller.dart';
import 'files_page.dart';
import 'session_detail_page.dart';
import 'session_groups.dart';

/// 主页视图（由 `HomePage` 持有控制器并注入导航回调）。
class HomeView extends StatefulWidget {
  /// 构造主页视图。
  ///
  /// @param controller     连接控制器
  /// @param onOpenSettings 打开设置页（路由由外壳持有，本视图不自己 push 设置）
  const HomeView({
    super.key,
    required this.controller,
    required this.onOpenSettings,
  });

  /// 连接控制器。
  final BridgeConnectionController controller;

  /// 打开设置页。
  final VoidCallback onOpenSettings;

  @override
  State<HomeView> createState() => _HomeViewState();
}

/// [HomeView] 的状态：订阅控制器 + 分组渲染。
class _HomeViewState extends State<HomeView> {
  /// 当前展示的会话档（三档互斥；默认「会话记录」，对齐 PC historyMenuView 的 recent）。
  ///
  /// 状态留在本页而非控制器：切档只是看哪一组，不是连接状态，断线重连后仍应停在你选的档。
  SessionGroup _group = SessionGroup.recent;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  /// 控制器状态变化时重建。
  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// 进入某个会话（宝与工作会话共用详情页，只有 sid / 标题不同）。
  void _openSession(String sid, String title) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => SessionDetailPage(
          controller: widget.controller,
          sid: sid,
          title: title,
        ),
      ),
    );
  }

  /// 新建会话：先选角色包，再进**草稿页**；真正建会话在草稿页首次发送时。
  ///
  /// 与 PC 对话面板「＋」同语义（`DraftSessionController`）：点一下只进空白页，
  /// 不立刻在 PC 上落一个空会话——否则用户每次试探都会在 PC 会话列表里留下垃圾。
  /// 角色列表取不到（旧宿主没声明 `role_list` 能力 / 请求失败）就跳过选择器，
  /// 直接进无角色草稿；建会话时宿主走默认包链。
  Future<void> _startDraft(BridgeConnectionController controller) async {
    final RoleListOkFrame? roles = await controller.loadRolePacks();
    if (!mounted) return;
    String? role;
    if (roles != null && roles.packs.isNotEmpty) {
      final String? picked = await _pickRolePack(roles);
      if (!mounted || picked == null) return; // null = 用户取消，不建
      role = picked.isEmpty ? null : picked; // 空串 = 明确「不指定角色」
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            SessionDetailPage.draft(controller: controller, draftRole: role),
      ),
    );
  }

  /// 角色选择单：返回所选角色包名（空串 = 不指定角色）；用户取消 = null。
  ///
  /// 列表与排序均为宿主投影（与 PC 输入区下拉同源），本页只负责「摆出来 + 交回选择」。
  Future<String?> _pickRolePack(RoleListOkFrame roles) {
    final String defaultName = roles.defaultName ?? '';
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        final TextTheme textTheme = Theme.of(sheetContext).textTheme;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text('选择角色包', style: textTheme.titleSmall),
              ),
              ListTile(
                leading: const Icon(Icons.remove_circle_outline),
                title: const Text('不指定'),
                subtitle: Text(
                  defaultName.isEmpty
                      ? '由 PC 按默认包创建'
                      : '由 PC 按默认包创建，当前默认：$defaultName',
                ),
                onTap: () => Navigator.of(sheetContext).pop(''),
              ),
              for (final RolePackMeta pack in roles.packs)
                ListTile(
                  leading: const Icon(Icons.badge_outlined),
                  title: Text(pack.displayName),
                  subtitle: pack.description.isEmpty
                      ? null
                      : Text(pack.description),
                  // 「默认」标记只认宿主给的 defaultName：手机不猜哪个是默认
                  trailing: pack.name == defaultName ? const Text('默认') : null,
                  onTap: () => Navigator.of(sheetContext).pop(pack.name),
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final BridgeConnectionController controller = widget.controller;
    // 分档判据单点：controller 现在保留全量（含留存档），这里按唯一纯函数切成互斥三组。
    final SessionGrouped groups = partitionSessions(
      controller.sessions,
      controller.archivedIds,
    );
    final List<SessionSummary> current = switch (_group) {
      SessionGroup.recent => groups.recent,
      SessionGroup.archived => groups.archived,
      SessionGroup.hosted => groups.hosted,
    };
    return Scaffold(
      appBar: AppBar(
        title: const Text('Memora'),
        actions: <Widget>[
          // 工作区文件入口：只在 PC 声明了 `fs` 能力时出现（旧宿主收到未知帧会断连）
          if (controller.canBrowseFiles)
            IconButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => FilesPage(api: controller),
                ),
              ),
              icon: const Icon(Icons.folder_outlined),
              tooltip: '工作区文件',
            ),
          _ConnectionChip(
            status: controller.status,
            // 只展示档案真源里的当前地址：命中端点的顺序提升由控制器写回 profile，
            // 这里不另存 lastGood / 不按 host 猜「LAN 还是公网」。
            endpoint: controller.profile?.endpoint,
            onTap: widget.onOpenSettings,
          ),
          IconButton(
            onPressed: widget.onOpenSettings,
            icon: const Icon(Icons.settings_outlined),
            tooltip: '设置',
          ),
        ],
      ),
      body: RefreshIndicator(
        // 下拉刷新 = 重拉会话列表（已连接时才真正有用；未连接会走重连）
        onRefresh: controller.refreshSessions,
        child: ListView(
          // 底部留白避开右下「＋」：24 + 按钮高 56 + 安全间距，否则最后一条会话被盖住
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
          children: <Widget>[
            if (controller.error != null)
              _ErrorBanner(message: controller.error!),
            _AssistantEntry(controller: controller, onOpen: _openSession),
            // 整机空态（没连上 / PC 上没有会话）优先于分档：此时切档没有意义。
            if (controller.sessions.isEmpty)
              _EmptySessions(controller: controller)
            else ...<Widget>[
              _SessionTabs(
                current: _group,
                counts: <SessionGroup, int>{
                  SessionGroup.recent: groups.recent.length,
                  SessionGroup.archived: groups.archived.length,
                  SessionGroup.hosted: groups.hosted.length,
                },
                onChanged: (SessionGroup group) =>
                    setState(() => _group = group),
              ),
              if (current.isEmpty)
                const _EmptyGroup()
              else
                ...current.map(
                  (SessionSummary item) => _SessionTile(
                    session: item,
                    onTap: () => _openSession(item.sessionId, item.title),
                  ),
                ),
            ],
          ],
        ),
      ),
      // 右下悬浮「＋」：已连接 = 选角色后进草稿页（首次发送才建会话）；未连接 = 去设置
      floatingActionButton: FloatingActionButton(
        tooltip: '新建会话',
        onPressed: () {
          if (controller.status == BridgeConnectionStatus.connected) {
            unawaited(_startDraft(controller));
          } else {
            widget.onOpenSettings();
          }
        },
        child: const Icon(Icons.add),
      ),
    );
  }
}

/// 连接状态胶囊（点它进设置；如实显示四态，不把「连接中」写成「已连接」）。
///
/// 已连接时多显示一行当前端点：用户据此判断走的是局域网还是公网，
/// 排查「换网后连不上」时不必再翻设置页。
class _ConnectionChip extends StatelessWidget {
  /// 构造状态胶囊。
  const _ConnectionChip({
    required this.status,
    required this.endpoint,
    required this.onTap,
  });

  /// 当前连接状态。
  final BridgeConnectionStatus status;

  /// 当前档案地址（`host:port`；未导入档案时 null）。
  final String? endpoint;

  /// 点击回调（进设置）。
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (String label, Color color) = switch (status) {
      BridgeConnectionStatus.connected => ('已连接', Colors.green),
      BridgeConnectionStatus.connecting => ('连接中', Colors.orange),
      BridgeConnectionStatus.failed => ('连接失败', Colors.red),
      BridgeConnectionStatus.idle => ('未连接', Colors.grey),
    };
    // 只有已连接才展示端点：连接中 / 失败时地址可能正在切换或已不可用，
    // 此时展示错误文案（含已尝试地址）比一个不再代表的地址更有用。
    final String? shownEndpoint = status == BridgeConnectionStatus.connected
        ? endpoint
        : null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        // AppBar 横向空间有限：长主机名截断，不让状态胶囊把标题挤没
        constraints: const BoxConstraints(maxWidth: 160),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(label, style: TextStyle(color: color, fontSize: 12)),
              ],
            ),
            if (shownEndpoint != null)
              Padding(
                padding: const EdgeInsets.only(left: 14, top: 1),
                child: Text(
                  shownEndpoint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 10),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 宝入口卡：与宝对话 = 进入一个会话（sid 由宿主下发，手机零缓存）。
class _AssistantEntry extends StatelessWidget {
  /// 构造宝入口卡。
  const _AssistantEntry({required this.controller, required this.onOpen});

  /// 连接控制器（取 assistantSid 与状态）。
  final BridgeConnectionController controller;

  /// 打开会话（sid + 标题）。
  final void Function(String sid, String title) onOpen;

  @override
  Widget build(BuildContext context) {
    final String? assistantSid = controller.assistantSid;
    final bool connected =
        controller.status == BridgeConnectionStatus.connected;
    final bool enabled = connected && assistantSid != null;
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: colors.primaryContainer,
          child: const Icon(Icons.smart_toy_outlined),
        ),
        title: const Text('Memora 宝'),
        subtitle: Text(
          assistantSid != null
              ? '把需求交给宝，它来创建 / 推进工作会话'
              : (connected ? 'PC 上还没有宝会话：先在 PC 打开一次 Memora 宝' : '连接 PC 后才能使用'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: enabled ? () => onOpen(assistantSid, 'Memora 宝') : null,
        enabled: enabled,
      ),
    );
  }
}

/// 三档互斥切换器（对齐 PC `historyMenuView` 的 `session-tabs`）。
///
/// 数量徽标直接取分区结果，不在这里另算一遍——算两次就会多一处判据。
class _SessionTabs extends StatelessWidget {
  /// 构造三档切换器。
  const _SessionTabs({
    required this.current,
    required this.counts,
    required this.onChanged,
  });

  /// 当前档。
  final SessionGroup current;

  /// 每档条目数（由 `partitionSessions` 结果派生）。
  final Map<SessionGroup, int> counts;

  /// 切档回调。
  final void Function(SessionGroup) onChanged;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          for (final SessionGroup group in SessionGroup.values)
            Expanded(
              child: InkWell(
                onTap: () => onChanged(group),
                borderRadius: BorderRadius.circular(9),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: group == current ? colors.surface : null,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(
                    '${_groupLabel(group)} ${counts[group] ?? 0}',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: group == current ? colors.primary : colors.outline,
                      fontWeight: group == current
                          ? FontWeight.w700
                          : FontWeight.w400,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 档位可见名（对齐 PC：Sessions / Retained / Assistant-created）。
String _groupLabel(SessionGroup group) => switch (group) {
  SessionGroup.recent => '会话记录',
  SessionGroup.archived => '留存区',
  SessionGroup.hosted => '宝派发的',
};

/// 某一档为空（整机空态由 [_EmptySessions] 负责，这里只说这一档没会话）。
class _EmptyGroup extends StatelessWidget {
  /// 构造空档提示。
  const _EmptyGroup();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Text(
          '这一档还没有会话',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
      ),
    );
  }
}

/// 会话行（带待审批角标）。
class _SessionTile extends StatelessWidget {
  /// 构造会话行。
  const _SessionTile({required this.session, required this.onTap});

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
(String, Color)? _outcomeLabel(String? outcome, ColorScheme colors) {
  return switch (outcome) {
    'completed' => ('已完成', colors.primary),
    'interrupted' => ('已中断', colors.error),
    'unsettled' => ('未收场', colors.outline),
    _ => null,
  };
}

/// 空列表态：区分「没连上」与「PC 上真的没有会话」。
class _EmptySessions extends StatelessWidget {
  /// 构造空态。
  const _EmptySessions({required this.controller});

  /// 连接控制器（取状态与原因）。
  final BridgeConnectionController controller;

  @override
  Widget build(BuildContext context) {
    final String title;
    final String hint;
    switch (controller.status) {
      case BridgeConnectionStatus.connected:
        title = 'PC 上还没有工作会话';
        hint = '点右下角「＋」新建一个，或进「Memora 宝」让它帮你开一个。';
      case BridgeConnectionStatus.connecting:
        title = '正在连接 PC…';
        hint = '首次配对需要在 PC 上点「允许」。';
      case BridgeConnectionStatus.failed:
        title = '连不上 PC 上的 memora';
        hint = controller.error ?? '到「设置」检查配对连接串。';
      case BridgeConnectionStatus.idle:
        title = '还没有连上 PC 上的 memora';
        hint = '到「设置」粘贴 PC 生成的配对连接串；导入一次后会自动重连。';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: <Widget>[
          Icon(
            Icons.forum_outlined,
            size: 48,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶部错误条（连接 / 请求失败原因，可上屏）。
class _ErrorBanner extends StatelessWidget {
  /// 构造错误条。
  const _ErrorBanner({required this.message});

  /// 错误文案。
  final String message;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.error_outline, size: 18, color: colors.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: colors.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}
