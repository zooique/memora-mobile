/// 会话列表页（首切片：空态 + 指向真实数据的下一步）。
///
/// 为什么不放假数据：列表的唯一真源是宿主桥下发的 snapshot。
/// 塞 mock 会让「还没联调」看起来像「已经实现」——那是把缺陷藏进 UI，
/// 而没有任何测试会因此变红。
library;

import 'package:material_ui/material_ui.dart';

/// 会话列表页。
class SessionsPage extends StatelessWidget {
  /// 构造会话页。
  const SessionsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Color outline = Theme.of(context).colorScheme.outline;
    return Scaffold(
      appBar: AppBar(title: const Text('会话')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              // 未连接态图标：明确表达「现在没有数据」而不是「加载中」。
              Icon(Icons.cloud_off, size: 56, color: outline),
              const SizedBox(height: 16),
              Text('还没有连上 PC 上的 memora', style: textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(
                '到「设置」填宿主桥地址并连接后，会话列表会从真实快照渲染。',
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(color: outline),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
