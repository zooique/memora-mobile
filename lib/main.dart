/// memora 手机端 · App 入口
///
/// 职责只有三件：解析档案目录 → 构造连接控制器并恢复已保存档案 → 交给 `runApp`。
/// 界面在 `lib/src/ui/`，契约在 `lib/src/contract/`，网络在 `lib/src/transport/`——
/// 本文件不写业务逻辑（SSOT：入口层只做挂载，不做裁决）。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
// 唯一的平台插件依赖点：移动端应用私有目录没有环境变量可用，必须走平台通道
import 'package:path_provider/path_provider.dart';

import 'src/transport/pairing_profile.dart';
import 'src/ui/app.dart';
import 'src/ui/connection_controller.dart';

/// App 启动入口。
Future<void> main() async {
  // 档案目录要走平台环境变量，先确保绑定初始化（移动端还要弹平台通道）。
  WidgetsFlutterBinding.ensureInitialized();
  final Directory? directory = await _resolveProfileDirectory();
  final PairingProfileStore? store = directory == null
      ? null
      : FilePairingProfileStore(directory);
  final BridgeConnectionController controller = BridgeConnectionController(
    store: store,
  );
  // 启动即恢复已保存档案并自动重连（一次授权后不再需要用户操作）；
  // 不 await：首屏先出，连接结果由控制器广播给两个页面。
  unawaited(controller.loadSaved(autoConnect: true));
  runApp(MemoraMobileApp(controller: controller, profileStore: store));
}

/// 解析配对档案目录（平台差异的唯一决策点）。
///
/// - 桌面：交给 transport 层读环境变量（纯 Dart，零插件）；
/// - 移动端：走 `path_provider` 的应用私有目录（卸载即清、其他 App 不可读）。
///
/// 为什么放在入口层而不是 transport：`dart run tool/*.dart` 这类门禁工具的
/// 依赖链一旦碰到 Flutter 插件，就会因缺少 `dart:ui` 编译失败——
/// 平台插件只允许出现在 App 入口。
Future<Directory?> _resolveProfileDirectory() async {
  if (Platform.isAndroid || Platform.isIOS) {
    final Directory base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}memora-mobile');
  }
  return resolveDefaultProfileDirectory();
}
