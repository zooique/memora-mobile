/// memora 手机端 · App 外壳（主题 + 导航 + 连接态归属）
///
/// 边界：这里只装配「主题」「两个 tab 的导航」与**唯一一份**连接控制器。
/// 会话数据、帧解析、网络、连接状态各有真源（`lib/src/contract/`、`lib/src/transport/`、
/// `lib/src/ui/connection_controller.dart`），本文件不复制它们，也不替它们做判断。
///
/// 控制器为什么挂在壳上：设置页负责导入 / 重连，会话页负责展示列表——两页必须看同一份
/// 「当前连上没、有哪些会话」。挂在某个页面的 State 里，另一页就只能拿快照。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../transport/pairing_profile.dart';
import 'connection_controller.dart';
import 'sessions_page.dart';
import 'settings_page.dart';

/// App 根组件：主题 + 首页壳。
class MemoraMobileApp extends StatelessWidget {
  /// 构造根组件。
  ///
  /// @param controller    外部注入的连接控制器（测试 / 复用；缺省由壳自建）
  /// @param profileStore  档案存储（缺省 = 无持久化，测试与未接入私有目录的平台不会碰盘）
  const MemoraMobileApp({super.key, this.controller, this.profileStore});

  /// 连接控制器（可选注入）。
  final BridgeConnectionController? controller;

  /// 档案存储（可选注入）。
  final PairingProfileStore? profileStore;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'memora',
      // 调试角标在真机验收时会遮挡内容，默认关掉。
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        // 种子色决定整套 Material 3 配色；后续换肤只改这一处。
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF4C6FFF)),
        useMaterial3: true,
      ),
      home: HomeShell(controller: controller, profileStore: profileStore),
    );
  }
}

/// 双 tab 导航壳：会话 / 设置。
///
/// 用 StatefulWidget 而非状态管理库：本页唯一状态是「当前选中哪个 tab」与「连接控制器生命周期」，
/// 为它们引入第三方库违反本仓零第三方依赖口径。
class HomeShell extends StatefulWidget {
  /// 构造导航壳。
  const HomeShell({super.key, this.controller, this.profileStore});

  /// 连接控制器（可选注入）。
  final BridgeConnectionController? controller;

  /// 档案存储（可选注入）。
  final PairingProfileStore? profileStore;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

/// [HomeShell] 的状态：tab 下标 + 连接控制器。
class _HomeShellState extends State<HomeShell> {
  /// 当前选中的 tab 下标：0 = 会话，1 = 设置。
  int _selectedIndex = 0;

  /// 连接控制器（注入则复用，否则自建；自建的那份由本页负责 dispose）。
  late final BridgeConnectionController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? BridgeConnectionController(store: widget.profileStore);
    _ownsController = widget.controller == null;
    // 恢复已保存的档案（注入的控制器由调用方决定何时恢复，避免重复触发网络连接）
    if (_ownsController) unawaited(_controller.loadSaved());
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // IndexedStack 保留另一页的状态（切走再切回不重建），
      // 连接态挂在控制器上，切换 tab 不会丢连接。
      body: IndexedStack(
        index: _selectedIndex,
        children: <Widget>[
          SessionsPage(controller: _controller),
          SettingsPage(controller: _controller),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (int index) {
          setState(() => _selectedIndex = index);
        },
        destinations: const <NavigationDestination>[
          NavigationDestination(
            icon: Icon(Icons.forum_outlined),
            selectedIcon: Icon(Icons.forum),
            label: '会话',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: '设置',
          ),
        ],
      ),
    );
  }
}
