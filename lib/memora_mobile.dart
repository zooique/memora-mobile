/// memora 手机端客户端核心（独立仓 `memora-mobile`）。
///
/// 本库对外只导出可在纯 Dart 环境验证的地基：
/// ① 帧封套解析与上行构造（`evt` / `err` / 水位帧 / hello 等，见 `src/contract/`）；
/// ② mTLS 客户端（客户端证书 + 服务端证书 DER 固定，见 `src/transport/pinned_tls_client.dart`）；
/// ③ 远程桥 WebSocket 客户端（复用 ② 的 TLS 配置，见 `src/transport/bridge_client.dart`）；
/// ④ 配对档案（一次授权 · 永久重连的本地形态，见 `src/transport/pairing_profile.dart`）。
///
/// Flutter 壳已开工（2026-11-27）：入口 `lib/main.dart`、界面 `lib/src/ui/`。
/// 壳只消费本库，不复制协议逻辑——协议真源在主仓宿主（见 `.trae/rules/contract-source.md`）。
/// ⚠️ 连接控制器与页面不在此导出：它们依赖 Flutter（`ChangeNotifier` 等），
/// 而 `tool/*.dart` 用纯 `dart run` 执行，导出它们会让工具链解析不到 Flutter SDK。
library;

export 'src/contract/frame.dart';
// 发图提案与压缩判据（手机发图链；与帧构造同属纯 Dart 可测面）
export 'src/contract/send_image.dart';
export 'src/contract/image_compress.dart';
// 已发图片的本地留影缓存（显示投影；与发图提案同属纯 Dart 可测面）
export 'src/contract/sent_image_cache.dart';
export 'src/contract/pairing_link.dart';
export 'src/transport/pairing_profile.dart';
export 'src/transport/pinned_tls_client.dart';
export 'src/transport/bridge_client.dart';
