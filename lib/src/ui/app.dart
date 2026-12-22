/// memora 手机端 · App 外壳（主题 + 单主页导航 + 连接态归属）
///
/// 导航形态（2026-11-28 拍板，仿 Trae 手机端）：**单主页聚合，不用底部 tabbar**。
///   - 主页 = 宝入口 + 会话列表（三档互斥 tab：会话记录 / 留存区 / 宝派发的）+ 状态条；
///     分档判据单点在 `session_groups.dart`（对齐 PC `groupOfSession` 的优先级）；
///   - 设置页是路由，不进主页主体；
///   - 宝对话与工作会话共用同一个详情页（只是 sid 不同）——一个视图，两个目的地。
///
/// 边界：这里只装配主题、控制器、路由与前后台事件；会话数据 / 帧解析 / 网络 / 连接状态各有真源
/// （`lib/src/contract/`、`lib/src/transport/`、`lib/src/ui/connection_controller.dart`）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../transport/pairing_profile.dart';
import 'connection_controller.dart';
import 'home_page.dart';
import 'settings_page.dart';

/// App 根组件：主题 + 首页。
class MemoraMobileApp extends StatelessWidget {
  /// 构造根组件。
  ///
  /// @param controller    外部注入的连接控制器（测试 / 复用；缺省由首页自建）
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
      // 系统文案（选区工具栏「复制 / 全选」、日期格式、无障碍朗读）跟随系统语言。
      // 不挂这些代理时 MaterialApp 只有 `DefaultMaterialLocalizations`（纯英文），
      // 中文机上长按正文也只能看到 `Copy / Select all`。
      //
      // 取的是 `material_ui` 自己那份 `GlobalMaterialLocalizations`（它内部已含
      // widgets / cupertino 两个 delegate），**不能**换成 `flutter_localizations`
      // 的旧版：那版产出的是 legacy `package:flutter/material.dart` 的
      // `MaterialLocalizations`，与本仓 `material_ui` 的类型同名不同源，
      // 挂上去等于没挂（白遮罩那条 bug 就是同名不同源造成的）。
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      // UI 文案是硬编码中文，故 zh 排第一：系统语言是中文时落到 zh-CN；
      // 系统语言非中文时按 Flutter 的 locale 解析规则回落到 en-US。
      supportedLocales: const <Locale>[Locale('zh', 'CN'), Locale('en', 'US')],
      theme: ThemeData(
        // 种子色决定整套 Material 3 配色；后续换肤只改这一处。
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF4C6FFF)),
        useMaterial3: true,
      ),
      home: HomePage(controller: controller, profileStore: profileStore),
    );
  }
}

/// 首页壳：持有连接控制器与设置页路由（设置页需要控制器，故由本页统一创建 / 释放）。
class HomePage extends StatefulWidget {
  /// 构造首页壳。
  const HomePage({super.key, this.controller, this.profileStore});

  /// 连接控制器（可选注入）。
  final BridgeConnectionController? controller;

  /// 档案存储（可选注入）。
  final PairingProfileStore? profileStore;

  @override
  State<HomePage> createState() => _HomePageState();
}

/// [HomePage] 的状态：控制器生命周期 + 设置页路由 + 前后台切换重连。
class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  /// 连接控制器（注入则复用，否则自建；自建的那份由本页负责 dispose）。
  late final BridgeConnectionController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _controller =
        widget.controller ??
        BridgeConnectionController(store: widget.profileStore);
    _ownsController = widget.controller == null;
    // 恢复已保存的档案（注入的控制器由调用方决定何时恢复，避免重复触发网络连接）
    if (_ownsController) unawaited(_controller.loadSaved());
    // 手机切网 / 熄屏后回到前台：Wi-Fi 与蜂窝切换会让旧 socket 静默失效，
    // 这里只负责「回到前台」这个时机的通知，是否要连由控制器判（SSOT 在控制器）。
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  /// 回到前台时按需重连（已连接 / 正在连接时控制器会自己忽略）。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(_controller.reconnectIfNeededOnResume());
  }

  @override
  Widget build(BuildContext context) {
    return HomeView(
      controller: _controller,
      onOpenSettings: () {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) =>
                SettingsPage(controller: _controller),
          ),
        );
      },
    );
  }
}
