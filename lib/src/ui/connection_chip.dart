/// 连接状态胶囊 —— 主页与宝任务页共用的唯一状态呈现。
///
/// 为什么外置：两页都要「如实显示四态 + 已连接时显示端点」，各写一份 switch
/// 就会出现两套文案 / 两种颜色，同一事实在界面上漂移。这里收口后，两页只传状态与端点。
library;

import 'package:material_ui/material_ui.dart';

import 'connection_controller.dart';

/// 连接状态胶囊（可点进设置；`onTap == null` 时只展示、不可点）。
class ConnectionChip extends StatelessWidget {
  /// 构造状态胶囊。
  ///
  /// @param status   当前连接状态
  /// @param endpoint 当前档案地址（`host:port`；未导入档案时 null）
  /// @param onTap    点击回调（null = 只读展示）
  const ConnectionChip({
    super.key,
    required this.status,
    required this.endpoint,
    this.onTap,
  });

  /// 当前连接状态。
  final BridgeConnectionStatus status;

  /// 当前档案地址（`host:port`；未导入档案时 null）。
  final String? endpoint;

  /// 点击回调（null = 只读展示）。
  final VoidCallback? onTap;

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
    final Widget chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      // AppBar / 卡片横向空间有限：长主机名截断，不让状态胶囊把标题挤没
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
    );
    final VoidCallback? tap = onTap;
    if (tap == null) return chip;
    return InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(999),
      child: chip,
    );
  }
}
