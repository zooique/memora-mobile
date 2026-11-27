/// memora 手机端 · App 入口
///
/// 职责只有一件：构造根组件并交给 `runApp`。
/// 界面在 `lib/src/ui/`，契约在 `lib/src/contract/`，网络在 `lib/src/transport/`——
/// 本文件不写业务逻辑（SSOT：入口层只做挂载，不做裁决）。
library;

import 'package:material_ui/material_ui.dart';

import 'src/ui/app.dart';

/// App 启动入口。
void main() {
  runApp(const MemoraMobileApp());
}
