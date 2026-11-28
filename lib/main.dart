/// memora 手机端 · App 入口
///
/// 职责只有三件：解析档案目录 → 构造连接控制器并恢复已保存档案 → 交给 `runApp`。
/// 界面在 `lib/src/ui/`，契约在 `lib/src/contract/`，网络在 `lib/src/transport/`——
/// 本文件不写业务逻辑（SSOT：入口层只做挂载，不做裁决）。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'src/transport/pairing_profile.dart';
import 'src/ui/app.dart';
import 'src/ui/connection_controller.dart';

/// App 启动入口。
Future<void> main() async {
  // 档案目录要走平台环境变量，先确保绑定初始化（后续若接平台通道也依赖它）。
  WidgetsFlutterBinding.ensureInitialized();
  // Android / iOS 的私有目录要经平台通道（path_provider），必须 await；
  // 桌面走环境变量，await 只多一次微任务。
  final Directory? directory = await resolveDefaultProfileDirectory();
  final PairingProfileStore? store = directory == null
      ? null
      : FilePairingProfileStore(directory);
  final BridgeConnectionController controller = BridgeConnectionController(store: store);
  // 启动即恢复已保存档案并自动重连（一次授权后不再需要用户操作）；
  // 不 await：首屏先出，连接结果由控制器广播给两个页面。
  unawaited(controller.loadSaved(autoConnect: true));
  runApp(MemoraMobileApp(controller: controller, profileStore: store));
}
