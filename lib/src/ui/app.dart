/// memora 手机端 · App 外壳（主题 + 导航）
///
/// 边界：这里只装配「主题」与「两个 tab 的导航」。
/// 会话数据、帧解析、网络都各有真源（`lib/src/contract/` 与 `lib/src/transport/`），
/// 本文件不复制它们，也不替它们做判断。
library;

import 'package:material_ui/material_ui.dart';

import 'sessions_page.dart';
import 'settings_page.dart';

/// App 根组件：主题 + 首页壳。
class MemoraMobileApp extends StatelessWidget {
  /// 构造根组件。
  const MemoraMobileApp({super.key});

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
      home: const HomeShell(),
    );
  }
}

/// 双 tab 导航壳：会话 / 设置。
///
/// 用 StatefulWidget 而非状态管理库：本页唯一状态是「当前选中哪个 tab」，
/// 为它引入第三方库违反本仓零第三方依赖口径。
class HomeShell extends StatefulWidget {
  /// 构造导航壳。
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

/// [HomeShell] 的状态：只持有 tab 下标。
class _HomeShellState extends State<HomeShell> {
  /// 当前选中的 tab 下标：0 = 会话，1 = 设置。
  int _selectedIndex = 0;

  /// 两个 tab 的页面清单；顺序与下方 `destinations` 严格一一对应。
  static const List<Widget> _pages = <Widget>[
    SessionsPage(),
    SettingsPage(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // IndexedStack 保留另一页的状态（切走再切回不重建），
      // 后续接入连接态时不会因切换 tab 而丢连接。
      body: IndexedStack(index: _selectedIndex, children: _pages),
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
