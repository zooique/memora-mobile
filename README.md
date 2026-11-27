# memora-mobile

memora 手机端的**独立仓**（客户端，不是宿主）。当前只落了两件可在 Dart VM 上验证的地基，Flutter 壳与 UI 尚未开始。

## 这个仓是什么 / 不是什么

- **是**：memora 的**远程终端**——连宿主 `RemoteBridge`，看会话与轮次、发消息、答执行类审批。
- **不是**：第二个写 `.memora` 的写者；不是远程桌面；不跑内核、不接 relay / daemon / companion server。

架构与判据的唯一真源在主仓 memora：

- 传输与安全：方案 §19（桥住 extension host、TLS 1.3 + 双向自签证书 + DER 固定）
- 业务协议：宿主 `remoteBridge.ts` / `remoteBridgeProtocol.ts` 与方案 §6（**字段真源以宿主代码为准**；`state` 是 `TurnState` 对象，相位在 `state.phase`）
- 壳形态：方案 §19.6 / §19.7（宝卡 tab + 工作会话 tab，壳自建、ccpocket 只作叶子供体）

主仓路径：`../memora/docs/方案-手机远程控制-20261110.md`（本仓**不复制**它）。

## 当前切片（只做可验证的部分）

| 能力 | 位置 | 验证方式 |
|---|---|---|
| 帧封套解析（`evt` snapshot / `err`，其余透传） | `lib/src/contract/` | `tool/contract_smoke.dart`（内联 JSON）+ `tool/fixture_smoke.dart`（golden fixture） |
| mTLS 客户端（客户端证书 + 服务端证书 DER 等值固定，fail-closed） | `lib/src/transport/pinned_tls_client.dart` | `tool/mtls_smoke.dart` 三用例 |

刻意**未做**：`flutter create` 骨架、任何页面 / 导航 / 双 tab 壳、Flutter 三方依赖。
理由：本机尚无 Flutter / C++ / 模拟器工具链，写出来无法验证，等于空壳。工具链就绪后按主仓方案 §19.7 生长。

## 验证（本机命令）

前置：便携 Dart SDK（本轮用 3.14.1，不入仓）。以下命令都在仓库根执行。

```powershell
# 0) 日常唯一入口：静态检查 + 两条契约冒烟（改动后必跑，别靠记忆挑命令）
dart run tool/check_all.dart

# 1) 依赖解析（零依赖，可离线；首次或改 pubspec 后需要）
dart pub get --offline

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

## 与主仓的协作方式（本仓单独打开即可）

本仓有自己的 `.trae/rules/`（契约真源红线 + 提交前校验），单独用 Trae 打开 `memora-mobile` 时按它执行，
不会被 memora 那套内核规则污染。

只在**帧形状变更**时才需要回主仓：主仓改桥 → `npm run fixtures:gen` → `npm run fixtures:check` →
回本仓 `dart run tool/check_all.dart`。反序会出现「本仓绿、契约已过期」。

## 已验证 / 未验（禁止混写）

**已验证（Dart VM（Windows）级，2026-11-27，便携 Dart 3.14.1）**：

- `dart pub get --offline` → `Got dependencies!`；`dart analyze` → `No issues found!`
- `dart run tool/contract_smoke.dart` → 21 项全 PASS，末尾 `CONTRACT_SMOKE ok`
  （snapshot / err 解析：`phase` 从 `state.phase` 取、`pendingQueue` 字符串数组、`err.msg` 可缺省；
  未知封套透传、`delta` 不透当 snapshot；缺 `sid` / 缺 `kind` / 缺 `phase` / 元素类型错 / 非对象帧全部抛 `FrameFormatException`）。
- `dart run tool/fixture_smoke.dart` → 16 项全 PASS
  （样本由主仓宿主 `npm run fixtures:gen` 产出并镜像；裁剪不变量用 input 自证，不复刻 50/20 常量）。
- **交叉核对（2026-11-27）**：首版 DTO 曾按方案 §6.4 示例把 `state` 当字符串并预留 `activity`。
  对照宿主 `remoteBridge.pushSnapshot` + `protocol.ts.TurnState` 后发现两处不符，已按代码修正
  （`state` 保留 TurnState 对象 + 暴露 `phase`；删除宿主不下发的 `activity`），并同步订正方案 §6.3 / §6.4 的示例。
- mTLS 三用例（Node 服务端 + Dart 客户端，证书 ECDSA P-256 自签、24h 有效期、仅本机生成）：

| 用例 | 客户端观测 | 服务端观测 |
|---|---|---|
| `ok` | `RESULT status=200`（body 即服务端 JSON） | `HANDSHAKE {"tls":"TLSv1.3","peerCN":"memora-mobile-smoke-phone","peerFp256":"29:53:…:00:39"}`（与生成值逐字一致） |
| `wrong-pin` | `HandshakeException ... CERTIFICATE_VERIFY_FAILED`（固定不匹配即拒） | 无 `HANDSHAKE`（握手未完成） |
| `no-client-cert` | `HttpException ... TLSV1_ALERT_CERTIFICATE_REQUIRED` | `TLS_CLIENT_ERROR ... ERR_SSL_PEER_DID_NOT_RETURN_A_CERTIFICATE` |

> 以上是 **Dart VM（Windows）级**验证，不等于手机端全验；不得据此宣称「§18.5.2 V3 已通过」。

**未验（不得据本仓现状宣称）**：

- 真机 / 模拟器：证书文件打包与读取路径、App 沙箱权限、TLS 库版本、后台连接存活；
- Flutter 壳：会话列表 / 聊天屏 / 审批卡 / 双 tab 导航；
- 与真实宿主桥的联调（`hello` / `sub` / `snapshot` / `delta` / `resume`）；
- 字段级契约：`snapshot` 已由 golden fixture 锁住；`RoundView` 字段级 DTO 模型与 `err` / `delta` / `session_list_ok` 样本仍未做。

## 命名与注释约定

- Dart 文件 `snake_case`；类 `UpperCamelCase`；变量 / 方法 `lowerCamelCase`；常量 `CONSTANT_CASE`（因此不启用 `constant_identifier_names`）。
- 文件级 / 类级 / 函数级均写注释；注释只解释「为什么」和边界，不复述代码。
