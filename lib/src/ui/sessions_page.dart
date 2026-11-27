/// 会话列表页 —— 渲染宿主会话列表的**真实数据**（无 mock、无占位行）。
///
/// 数据真源：连接控制器里的 `session_list_ok` 结果（`lib/src/ui/connection_controller.dart`）。
/// 未连接时显示空态与下一步指引；连接失败时显示原因——不把「没连上」渲染成「没有会话」。
library;

import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';

import 'connection_controller.dart';
import 'session_detail_page.dart';

/// 会话列表页。
class SessionsPage extends StatefulWidget {
  /// 构造会话页。
  ///
  /// @param controller 连接控制器（与设置页共用同一份）
  const SessionsPage({super.key, required this.controller});

  /// 连接控制器。
  final BridgeConnectionController controller;

  @override
  State<SessionsPage> createState() => _SessionsPageState();
}

/// [SessionsPage] 的状态：只负责订阅控制器与渲染。
class _SessionsPageState extends State<SessionsPage> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onConnectionChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onConnectionChanged);
    super.dispose();
  }

  /// 连接 / 列表变化时重建。
  void _onConnectionChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final BridgeConnectionController controller = widget.controller;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Color outline = Theme.of(context).colorScheme.outline;
    final bool connected = controller.status == BridgeConnectionStatus.connected;
    return Scaffold(
      appBar: AppBar(
        title: const Text('会话'),
        actions: <Widget>[
          IconButton(
            // 刷新只重拉列表，不重建连接（已连接时才可用）
            onPressed: connected ? () => controller.refreshSessions() : null,
            icon: const Icon(Icons.refresh),
            tooltip: '刷新会话列表',
          ),
        ],
      ),
      body: _buildBody(controller, textTheme, outline),
    );
  }

  /// 按连接状态渲染：列表 / 空态 / 连接中 / 失败原因。
  Widget _buildBody(
    BridgeConnectionController controller,
    TextTheme textTheme,
    Color outline,
  ) {
    if (controller.status == BridgeConnectionStatus.connecting) {
      return const Center(child: CircularProgressIndicator());
    }
    if (controller.sessions.isNotEmpty) {
      return ListView.separated(
        itemCount: controller.sessions.length,
        separatorBuilder: (BuildContext context, int index) => const Divider(height: 1),
        itemBuilder: (BuildContext context, int index) {
          final SessionSummary session = controller.sessions[index];
          return ListTile(
            title: Text(session.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              <String>[
                session.updatedAt,
                if (session.messageCount != null) '${session.messageCount} 条消息',
                if (session.lastOutcome != null) session.lastOutcome!,
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            // 进详情 = 手机端的操作面（看轮次 / 发提示词 / 批审批）
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => SessionDetailPage(
                    controller: controller,
                    sid: session.sessionId,
                    title: session.title,
                  ),
                ),
              );
            },
          );
        },
      );
    }
    final String title;
    final String hint;
    if (controller.status == BridgeConnectionStatus.connected) {
      title = 'PC 上还没有会话';
      hint = '在 PC 的 memora 里新建一个会话后，点右上角刷新。';
    } else if (controller.status == BridgeConnectionStatus.failed) {
      title = '连不上 PC 上的 memora';
      hint = controller.error ?? '连接失败：请到「设置」检查配对连接串。';
    } else {
      title = '还没有连上 PC 上的 memora';
      hint = '到「设置」粘贴 PC 生成的配对连接串；导入一次后会自动重连。';
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            // 未连接态图标：明确表达「现在没有数据」而不是「加载中」。
            Icon(Icons.cloud_off, size: 56, color: outline),
            const SizedBox(height: 16),
            Text(title, style: textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(color: outline),
            ),
          ],
        ),
      ),
    );
  }
}
