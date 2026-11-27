/// 主页 —— 单页聚合：宝入口 + 会话列表（按来源分组）+ 连接状态。
///
/// 为什么不是底部 tabbar：宝对话与工作会话是「两个目的地」，不是两套并列常驻功能；
/// 入口会继续长（设备、审批、自动化），底部常驻导航会把空间吃死（2026-11-28 拍板）。
///
/// 分组判据用宿主的 `origin` 字段（`hosted` = 宝创建 / 派发），不靠标题猜、不在手机端另立概念。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';

import 'connection_controller.dart';
import 'session_detail_page.dart';

/// 主页视图（由 `HomePage` 持有控制器并注入导航回调）。
class HomeView extends StatefulWidget {
  /// 构造主页视图。
  ///
  /// @param controller     连接控制器
  /// @param onOpenSettings 打开设置页（路由由外壳持有，本视图不自己 push 设置）
  const HomeView({super.key, required this.controller, required this.onOpenSettings});

  /// 连接控制器。
  final BridgeConnectionController controller;

  /// 打开设置页。
  final VoidCallback onOpenSettings;

  @override
  State<HomeView> createState() => _HomeViewState();
}

/// [HomeView] 的状态：订阅控制器 + 分组渲染。
class _HomeViewState extends State<HomeView> {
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
        builder: (BuildContext context) =>
            SessionDetailPage(controller: widget.controller, sid: sid, title: title),
      ),
    );
  }

  /// 新建会话（宿主生成 sid）并直接进入它。
  ///
  /// 标题用宿主回执里的实际展示名（不是手机自己造一个「新会话」）；
  /// 失败原因由控制器写进 [BridgeConnectionController.error]，主页错误条会显示。
  Future<void> _createSession(BridgeConnectionController controller) async {
    final SessionCreatedFrame? created = await controller.createSession();
    if (!mounted || created == null) return;
    _openSession(created.sid, created.title);
  }

  @override
  Widget build(BuildContext context) {
    final BridgeConnectionController controller = widget.controller;
    final List<SessionSummary> mine =
        controller.sessions.where((SessionSummary item) => item.origin != 'hosted').toList();
    final List<SessionSummary> hosted =
        controller.sessions.where((SessionSummary item) => item.origin == 'hosted').toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Memora'),
        actions: <Widget>[
          _ConnectionChip(status: controller.status, onTap: widget.onOpenSettings),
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
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
          children: <Widget>[
            if (controller.error != null) _ErrorBanner(message: controller.error!),
            _AssistantEntry(controller: controller, onOpen: _openSession),
            if (controller.sessions.isEmpty) _EmptySessions(controller: controller),
            if (mine.isNotEmpty) ...<Widget>[
              const _SectionHeader('我的会话'),
              ...mine.map(
                (SessionSummary item) => _SessionTile(
                  session: item,
                  onTap: () => _openSession(item.sessionId, item.title),
                ),
              ),
            ],
            if (hosted.isNotEmpty) ...<Widget>[
              const _SectionHeader('宝派发的会话'),
              ...hosted.map(
                (SessionSummary item) => _SessionTile(
                  session: item,
                  onTap: () => _openSession(item.sessionId, item.title),
                ),
              ),
            ],
          ],
        ),
      ),
      // 右下悬浮「＋」：已连接 = 直接在 PC 上建一个用户会话；未连接 = 去设置（不给死按钮）
      floatingActionButton: FloatingActionButton(
        tooltip: '新建会话',
        onPressed: () {
          if (controller.status == BridgeConnectionStatus.connected) {
            unawaited(_createSession(controller));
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
class _ConnectionChip extends StatelessWidget {
  /// 构造状态胶囊。
  const _ConnectionChip({required this.status, required this.onTap});

  /// 当前连接状态。
  final BridgeConnectionStatus status;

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
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(label, style: TextStyle(color: color, fontSize: 12)),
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
    final bool connected = controller.status == BridgeConnectionStatus.connected;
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

/// 分组标题。
class _SectionHeader extends StatelessWidget {
  /// 构造分组标题。
  const _SectionHeader(this.label);

  /// 标题文本。
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
      child: Text(
        label,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: Theme.of(context).colorScheme.outline,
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
    final int pending = session.pendingConfirmCount ?? 0;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        title: Text(session.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          <String>[
            session.updatedAt,
            if (session.messageCount != null) '${session.messageCount} 条消息',
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: pending > 0
            ? Badge(
                // 角标是「有活要你批」的唯一提示：未订阅该会话也能看到
                label: Text('$pending'),
                backgroundColor: Theme.of(context).colorScheme.error,
                child: const Icon(Icons.chevron_right),
              )
            : const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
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
          Icon(Icons.forum_outlined, size: 48, color: Theme.of(context).colorScheme.outline),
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
            child: Text(message, style: TextStyle(color: colors.onErrorContainer)),
          ),
        ],
      ),
    );
  }
}
