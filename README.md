# memora-mobile

memora 手机端的**独立仓**（客户端，不是宿主）。当前有两块可验证地基（帧解析 + mTLS 客户端）与一个 Flutter 壳骨架（双 tab + 契约自检，windows 桌面目标可跑）。

## 这个仓是什么 / 不是什么

- **是**：memora 的**远程终端**——连宿主 `RemoteBridge`，看会话与轮次、发消息、答执行类审批。
- **不是**：第二个写 `.memora` 的写者；不是远程桌面；不跑内核、不接 relay / daemon / companion server。

架构与判据的唯一真源在主仓 memora：

- 传输与安全：方案 §19（桥住 extension host、TLS 1.3 + 双向自签证书 + DER 固定）
- 业务协议：宿主 `remoteBridge.ts` / `remoteBridgeProtocol.ts` 与方案 §6（**字段真源以宿主代码为准**；`state` 是 `TurnState` 对象，相位在 `state.phase`）
- 壳形态：方案 §19.6 / §19.7（宝卡 tab + 工作会话 tab，壳自建、ccpocket 只作叶子供体）

主仓路径：`../memora/docs/方案-手机远程控制-20261110.md`（本仓**不复制**它）。

## 当前切片

| 能力 | 位置 | 验证方式 |
|---|---|---|
| 帧封套解析（`evt` snapshot / `err` / 水位帧，其余透传） | `lib/src/contract/` | `tool/contract_smoke.dart`（内联 JSON）+ `tool/fixture_smoke.dart`（golden fixture） |
| mTLS 客户端（客户端证书 + 服务端证书 DER 等值固定，fail-closed） | `lib/src/transport/pinned_tls_client.dart` | `tool/mtls_smoke.dart` 三用例 |
| 桥客户端（`wss` + hello / session_list / sub / snapshot；另有开发用 `loopback` 明文档） | `lib/src/transport/bridge_client.dart` / `lib/src/contract/handshake.dart` | `tool/check_bridge.dart`（lan + loopback 两档，真桥 + 假宿主数据） |
| Flutter 壳（双 tab：会话 / 设置；设置页含契约自检） | `lib/main.dart` / `lib/src/ui/` | `flutter test`（组件测试）+ `flutter build windows` |

壳**当前只挂 windows 桌面目标**——本机无 Android SDK / 模拟器。桌面是开发期宿主，
用来尽早排掉平台无关的坑；它**不构成手机端验收**（真机项见下方「未验」）。

## 验证（本机命令）

前置：Flutter 3.50.1（装在 `D:\Runtimes\flutter`，**不在 PATH**；下文按需用全路径，或自行加入 PATH）。
国内网络先设镜像（实测可用，见文末「依赖下载镜像」）：

```powershell
$env:PUB_HOSTED_URL='https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL='https://storage.flutter-io.cn'
```

以下命令都在仓库根执行：

```powershell
# 0) 日常唯一入口：依赖解析 + 静态检查 + 两条契约冒烟（改动后必跑，别靠记忆挑命令）
flutter pub get
dart run tool/check_all.dart

# 0.5) 涉及 UI / 壳的改动另跑组件测试
flutter test

# 0.6) 桌面目标构建 / 运行（开发期宿主，不是产品形态）
flutter build windows --debug
flutter run -d windows

# 1.5) 桥联调（真桥实现 + 假宿主数据；需要 node + 主仓宿主的 ws / esbuild）
dart run tool/check_bridge.dart

# 2) golden fixture 单独重跑（样本由主仓宿主生成器产出，见 test/fixtures/remote/README.md）
dart run tool/fixture_smoke.dart

# 3) mTLS 冒烟：先生成开发证书（产物在 tool/dev/certs，已被 .gitignore 忽略）
#    依赖 @peculiar/x509：默认从 ../memora/hosts/memora-vscode/package.json 解析，
#    可用环境变量 MEMORA_CERT_DEPS 指向其他 package.json
node tool/dev/gen_certs.mjs

# 4) 起本地 mTLS 服务端（会打印 READY <port>，保持这个终端不关）
node tool/dev/mtls_server.mjs tool/dev/certs 0

# 5) 在另一个终端跑三用例（<port> 换成上一步打印的端口）
dart run tool/mtls_smoke.dart <port> tool/dev/certs/server-der.b64 ok
dart run tool/mtls_smoke.dart <port> tool/dev/certs/server-der.b64 wrong-pin
dart run tool/mtls_smoke.dart <port> tool/dev/certs/server-der.b64 no-client-cert
```

### 连真宿主（回环档，同一台机器 · 可选）

桌面壳与 VS Code 在同一台机器时，可以用**真宿主**（`remoteBridgeHost`，真会话数据）代替夹具：

1. 给扩展宿主进程设环境变量后 F5（`MEMORA_REMOTE_BRIDGE=loopback`；
   `MEMORA_REMOTE_BRIDGE_PORT=0` 表示由系统分配，也可写进 `.vscode/launch.json` 的 `env`）。
   宿主日志会打印监听地址与端口。
2. 本仓运行：

```powershell
dart run tool/bridge_smoke.dart loopback 127.0.0.1 <port> <sid>
```

先随便填 `<sid>`：失败输出里的 `RESULT session_list_ok ids=...` 会列出真实会话 id，再填真实的跑一次。

回环档**只绑 `127.0.0.1`、只放行 `answer`**，是方案里的开发验证档（profile 2），不可用于真机。
真机走 LAN 档，而「首次配对如何把 PC 证书交给手机」的引导尚未实现——这是真机联调的前置缺口。

## 与主仓的协作方式（本仓单独打开即可）

本仓有自己的 `.trae/rules/`（契约真源红线 + 提交前校验），单独用 Trae 打开 `memora-mobile` 时按它执行，
不会被 memora 那套内核规则污染。

只在**帧形状变更**时才需要回主仓：主仓改桥 → `npm run fixtures:gen` → `npm run fixtures:check` →
回本仓 `dart run tool/check_all.dart`。反序会出现「本仓绿、契约已过期」。

## 已验证 / 未验（禁止混写）

**已验证（Dart VM / Windows 桌面目标，2026-11-27）**：

- `dart pub get --offline` → `Got dependencies!`；`dart analyze` → `No issues found!`
- `dart run tool/contract_smoke.dart` → 21 项全 PASS，末尾 `CONTRACT_SMOKE ok`
  （snapshot / err 解析：`phase` 从 `state.phase` 取、`pendingQueue` 字符串数组、`err.msg` 可缺省；
  未知封套透传、`delta` 不透当 snapshot；缺 `sid` / 缺 `kind` / 缺 `phase` / 元素类型错 / 非对象帧全部抛 `FrameFormatException`）。
- `dart run tool/fixture_smoke.dart` → 16 项全 PASS
  （样本由主仓宿主 `npm run fixtures:gen` 产出并镜像；裁剪不变量用 input 自证，不复刻 50/20 常量）。
- **交叉核对（2026-11-27）**：首版 DTO 曾按方案 §6.4 示例把 `state` 当字符串并预留 `activity`。
  对照宿主 `remoteBridge.pushSnapshot` + `protocol.ts.TurnState` 后发现两处不符，已按代码修正
  （`state` 保留 TurnState 对象 + 暴露 `phase`；删除宿主不下发的 `activity`），并同步订正方案 §6.3 / §6.4 的示例。
- **Flutter 壳（2026-11-27，windows 桌面目标）**：`flutter build windows --debug` 成功
  （产物 `memora_mobile.exe`，窗口标题 `memora`），启动后存活不闪退；`flutter test` 2 个组件测试全过
  （双 tab 切换 + 设置页自检返回「契约层 OK」）。
  **仍属 Dart VM / 桌面级**——不覆盖手机端沙箱、证书打包路径、后台连接存活。
- **桥联调（2026-11-27 晚 · 真桥实现 + 假宿主数据）**：主仓开发夹具起真 `RemoteBridge`，
  `lan`（wss + 双向证书 + DER 固定）与 `loopback`（明文 ws，仅本机）两档各跑一遍，
  均跑通 `hello`（LAN 档 `phoneFp` 与 TLS 指纹逐字比对）→ `hello_ok` →
  `session_list_ok` → `sub` → `snapshot(seq=0, phase=idle, rounds=1)`，`CHECK_BRIDGE ok`。
  **口径**：宿主端口数据是夹具假数据；真宿主路径见上节「连真宿主（回环档）」。
- mTLS 三用例（Node 服务端 + Dart 客户端，证书 ECDSA P-256 自签、24h 有效期、仅本机生成）：

| 用例 | 客户端观测 | 服务端观测 |
|---|---|---|
| `ok` | `RESULT status=200`（body 即服务端 JSON） | `HANDSHAKE {"tls":"TLSv1.3","peerCN":"memora-mobile-smoke-phone","peerFp256":"29:53:…:00:39"}`（与生成值逐字一致） |
| `wrong-pin` | `HandshakeException ... CERTIFICATE_VERIFY_FAILED`（固定不匹配即拒） | 无 `HANDSHAKE`（握手未完成） |
| `no-client-cert` | `HttpException ... TLSV1_ALERT_CERTIFICATE_REQUIRED` | `TLS_CLIENT_ERROR ... ERR_SSL_PEER_DID_NOT_RETURN_A_CERTIFICATE` |

> 以上是 **Dart VM（Windows）级**验证，不等于手机端全验；不得据此宣称「§18.5.2 V3 已通过」。

**未验（不得据本仓现状宣称）**：

- 真机 / 模拟器：证书文件打包与读取路径、App 沙箱权限、TLS 库版本、后台连接存活；
- 手机端壳（`android/` `ios/` 平台目录尚未加入）：桌面目标验证的是同一份 `lib/`，不等于手机可跑；
- 会话列表真实数据 / 聊天屏 / 审批卡 / 双 tab 壳之外的全部页面；
- 与真实 VS Code 宿主的联调（`remoteBridgeHost` 路径 + `delta` / `resume`）；
  已验的是「真桥实现 + 假宿主数据」的 `hello` / `sub` / `snapshot`；
- 字段级契约：`snapshot` 已由 golden fixture 锁住；`RoundView` 字段级 DTO 模型与 `err` / `delta` / `session_list_ok` 样本仍未做。

## 命名与注释约定

- Dart 文件 `snake_case`；类 `UpperCamelCase`；变量 / 方法 `lowerCamelCase`；常量 `CONSTANT_CASE`（因此不启用 `constant_identifier_names`）。
- 文件级 / 类级 / 函数级均写注释；注释只解释「为什么」和边界，不复述代码。

## 依赖下载镜像（国内网络）

本机实测（2026-11-27）：`pub.flutter-io.cn`、`storage.flutter-io.cn`、`dl.google.com` 均直连可用；
**`maven.google.com` 超时**（Gradle 依赖会卡在这里，见下）。

| 用途 | 地址 | 用法 |
|---|---|---|
| Dart 包 | `https://pub.flutter-io.cn` | 环境变量 `PUB_HOSTED_URL` |
| Flutter 引擎/产物 | `https://storage.flutter-io.cn` | 环境变量 `FLUTTER_STORAGE_BASE_URL` |
| Android SDK / 命令行工具 | `https://dl.google.com/android/repository/` | 直连可用；兜底 `https://mirrors.cloud.tencent.com/AndroidSDK/` |
| Gradle 的 `google()` 仓库 | `https://maven.aliyun.com/repository/google` | Android 平台加入后，在 `android/build.gradle` 与 `android/settings.gradle` 前置该仓库 |

永久生效（用户级环境变量，非必需）：

```powershell
[Environment]::SetEnvironmentVariable('PUB_HOSTED_URL','https://pub.flutter-io.cn','User')
[Environment]::SetEnvironmentVariable('FLUTTER_STORAGE_BASE_URL','https://storage.flutter-io.cn','User')
```

> 已下线：清华 `mirrors.tuna.tsinghua.edu.cn/flutter/` 实测 404，勿再引用。

