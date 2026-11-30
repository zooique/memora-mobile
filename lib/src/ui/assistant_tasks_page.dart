/// 宝任务页 —— 宝派发的工作会话（hosted 档）的唯一列表面。
///
/// 数据真源 = 控制器里已有的 `sessions` + `partitionSessions` 的 hosted 组：
/// 本页不拉新帧、不落缓存、不订阅会话，只把「宝建的」这一档单独摆出来。
/// 首页三档仍保留同一份分区结果，两处消费同一判据（`session_groups.dart`）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';

import 'connection_chip.dart';
import 'connection_controller.dart';
import 'session_detail_page.dart';
import 'session_groups.dart';
import 'session_tile.dart';

/// 宝任务页（只读列表 + 点进既有会话详情）。
class AssistantTasksPage extends StatefulWidget {
  /// 构造宝任务页。
  ///
  /// @param controller 连接控制器（与详情页 / 主页同一份，不另建）
  const AssistantTasksPage({super.key, required this.controller});

  /// 连接控制器。
  final BridgeConnectionController controller;

  @override
  State<AssistantTasksPage> createState() => _AssistantTasksPageState();
}

/// [AssistantTasksPage] 的状态：监听控制器（列表 / 状态变化即重建）。
class _AssistantTasksPageState extends State<AssistantTasksPage> {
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

  /// 控制器状态变化时重建（与主页同一套监听方式，不额外缓存列表）。
  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// 打开任务会话：复用既有详情页，不新增第二种会话渲染面。
  void _openTask(SessionSummary task) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => SessionDetailPage(
          controller: widget.controller,
          sid: task.sessionId,
          title: task.title,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final BridgeConnectionController controller = widget.controller;
    // 与主页同一条纯函数判据：hosted 档优先于留存档，本页只消费结果。
    final SessionGrouped groups = partitionSessions(
      controller.sessions,
      controller.archivedIds,
    );
    final List<SessionSummary> tasks = groups.hosted;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('宝任务')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: <Widget>[
          _AssistantCard(controller: controller),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
            child: Text(
              '宝派发的任务 ${tasks.length}',
              style: textTheme.titleSmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
          if (tasks.isEmpty)
            const _EmptyTasks()
          else
            ...tasks.map(
              (SessionSummary task) => SessionTile(
                session: task,
                onTap: () => _openTask(task),
              ),
            ),
        ],
      ),
    );
  }
}

/// 名片卡：只呈现现有真源（宝的身份名 + 连接状态 + 端点）。
///
/// 刻意不写「No.001」「IM 连接」等未由宿主下发的事实——本卡没有任何可编造的字段。
class _AssistantCard extends StatelessWidget {
  /// 构造名片卡。
  const _AssistantCard({required this.controller});

  /// 连接控制器（取状态与档案端点）。
  final BridgeConnectionController controller;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                CircleAvatar(
                  backgroundColor: colors.primaryContainer,
                  child: const Icon(Icons.smart_toy_outlined),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Memora 宝',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // 状态与端点由同一共享组件呈现；本页只读，点击进设置不是它的职责。
            ConnectionChip(
              status: controller.status,
              endpoint: controller.profile?.endpoint,
            ),
          ],
        ),
      ),
    );
  }
}

/// 宝还没有派发任务时的空态（不摆假条目、不留空壳 tab）。
class _EmptyTasks extends StatelessWidget {
  /// 构造空态。
  const _EmptyTasks();

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
      child: Column(
        children: <Widget>[
          Icon(Icons.task_alt, size: 48, color: colors.outline),
          const SizedBox(height: 12),
          Text(
            '宝还没有派发任务',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 6),
          Text(
            '在「Memora 宝」对话里让它开一个工作会话，任务会出现在这里。',
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: colors.outline),
          ),
        ],
      ),
    );
  }
}
