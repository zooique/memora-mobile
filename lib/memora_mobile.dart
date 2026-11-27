/// memora 手机端客户端核心（独立仓 `memora-mobile`）。
///
/// 当前切片只含两件可在 Dart VM 上验证的地基：
/// ① 帧封套解析（`evt` snapshot / `err`）；
/// ② mTLS 客户端（客户端证书 + 服务端证书 DER 固定）。
/// Flutter 壳 / UI / 双 tab 导航尚未开始——工具链就绪前不写无法验证的骨架。
library;

export 'src/contract/frame.dart';
export 'src/transport/pinned_tls_client.dart';
