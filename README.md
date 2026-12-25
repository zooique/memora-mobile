# memora-mobile

memora 手机端的**独立仓**（客户端，不是宿主）。通过 mTLS 长连接连上 PC 的 `RemoteBridge`，
在手机上做四件事：看会话与轮次、发提示词、处理审批与提问、只读浏览 PC 工作区文件。

## 这个仓是什么 / 不是什么

- **是**：memora 的**远程终端**——手机是「用户的手」，命令走宿主同一条执行面（方案 §19.2）。
- **不是**：第二个写 `.memora` 的写者；不是远程桌面；不跑内核、不接 relay / daemon / companion server；
  不做手机端派发决策（派发归宝 / Router，见方案 §19.6.1 第 9 条）。

架构与判据的唯一真源在主仓 memora：

- 传输与安全：方案 §19（桥住 extension host、TLS 1.3 + 双向自签证书 + DER 固定）
- 业务协议：宿主 `remoteBridge.ts` / `remoteBridgeProtocol.ts` 与方案 §6
  （**字段真源以宿主代码为准**；`state` 是 `TurnState` 对象，相位在 `state.phase`）
- 壳形态：方案 §19.6（含 2026-11-28 导航订正：**单主页聚合，不用底部 tabbar**）

主仓路径：`../memora/docs/方案-手机远程控制-20261110.md`（本仓**不复制**它）。

## 配套宿主版本

需配合 PC 上 VS Code 的 memora 插件使用；最低宿主版本要求以应用内介绍页的声明为准
（唯一真源：`lib/src/ui/intro_page.dart` `_MIN_PLUGIN_VERSION`，此处不复制版本号以免漂移）。

## 功能面（当前可用）

| 能力 | 说明 |
|---|---|
| 配对与重连 | 粘贴 PC 生成的 v2 连接串（口令 + 一次性客户端身份 + 服务端证书 pin）；PC 批准后档案落盘，之后启动即自动重连。可登记**多台 PC**：设置页列表点按切换、自定义备注名、单条删除 |
| 断线恢复 | 断线后重连成功时，若停在会话详情页，自动重新订阅拉全量快照（单测覆盖；关闭 App 后重连已真机通过，详情页自动重订阅待验） |
| 后台保活 | 设置页一键请求电池优化豁免 + 直达应用设置（Android，OEM 自启入口） |
| 会话总览 | 单主页三档互斥：**会话记录 / 留存区 / 宝派发的**（判据对齐 PC `historyMenuView.groupOfSession`） |
| 与宝对话 | 主页顶部宝入口；宝的 sid 由宿主在 `hello_ok` 下发，手机零缓存、零推断 |
| 会话详情 | 相位条 + 轮次（用户气泡 / 助手正文 Markdown / 工具结果）+ 过程时间线（默认一行摘要，点开看明细） |
| 发提示词 | `cmd.kind = send`；相位不允许时由宿主判 `busy` 并回 `err`，手机只做如实翻译、不预判 |
| 审批 | 内核确认卡：收到 `attention` 后出卡，回答走 `confirm_answer` |
| 提问 | 内核 ask：`QuestionCard` 支持单选 / 多选，回答走 `answer` |
| 新建会话 | 右下「＋」进**草稿页**，首条消息发送时才真实建会话（不抢 PC 焦点）；建会话可选角色包 |
| 工作区文件 | 只读浏览（目录懒加载 + 文本 / Markdown 预览）；仅当宿主在 `hello_ok` 声明 `fs` 能力时入口才出现 |

## 页面结构（单主页聚合，2026-11-28 拍板）

```
主页 HomeView
├── 状态胶囊（已连接 / 连接中 / 连接失败 / 未连接）
├── 宝入口卡（assistantSid 有值且已连接才可点）
├── 三档切换（会话记录 / 留存区 / 宝派发的，各带条数）
├── 会话列表（点击进详情；有在挂审批时带角标）
├── 顶栏右侧：工作区文件（条件出现）+ 设置
└── 右下「＋」：新建会话（进草稿页）
```

- **会话详情**（`session_detail_page.dart`）：宝对话与工作会话**共用同一页**，只是 sid 不同；
  新建走 `SessionDetailPage.draft`，不碰宿主。
- **设置**（`settings_page.dart`）：粘贴连接串（可加备注名）、已保存 PC 列表（点按切换 / 重命名 / 删除，
  多台 PC 各一份档案）、重连 / 断开、契约自检
  （实跑一次 `parseFrame` 并把运行期结果贴到屏上，不写静态文案）。
- **文件**（`files_page.dart`）：只读；路径判据（`..` / 绝对路径 / 隐藏段）全在宿主，本端不复刻。

为什么不用底部 tabbar：宝对话与工作会话是「两个目的地」，不是两套并列常驻功能；
入口还会继续长（设备、审批、自动化），底部常驻导航会把空间吃死。

## 代码地图

| 层 | 位置 | 内容 |
|---|---|---|
| 契约 | `lib/src/contract/` | `frame.dart`（封套解析总入口 + part 声明）、`snapshot.dart`（快照 / 水位回执）、`rich_delta.dart`（`append_text`）、`command.dart`（`send` / `confirm_answer` / `answer` / `resume` 等上行）、`handshake.dart`（`hello` / `session_list` / `session_created` / `role_list`）、`fs.dart`（文件帧）、`pairing_link.dart`（v2 连接串） |
| 传输 | `lib/src/transport/` | `pinned_tls_client.dart`（双向证书 + 服务端 DER 等值固定，fail-closed）、`bridge_client.dart`（建连 + 请求/回执配对）、`pairing_profile.dart`（档案持久化；PEM 直接进 JSON，不拆文件） |
| 界面 | `lib/src/ui/` | `app.dart`（主题 + 路由）、`home_page.dart`、`session_detail_page.dart`、`settings_page.dart`、`files_page.dart`、`connection_controller.dart`（唯一连接状态机）、`session_groups.dart`（三档**唯一**判据）、`process_timeline.dart`、`process_event_merge.dart`、`user_message_merge.dart`、`session_naming_probe.dart`（新建后标题落定的有界探查） |
| 入口 | `lib/main.dart` | 解析档案目录 → 构造控制器 → 自动重连 → `runApp`。**平台插件只允许出现在这里**（否则 `dart run tool/*` 会因缺 `dart:ui` 编译失败） |
| 校验 | `tool/` | `check_all.dart`（一键）、`contract_smoke.dart`、`fixture_smoke.dart`、`check_bridge.dart`、`check_mtls.dart`、`bridge_smoke.dart`、`mtls_smoke.dart`，`dev/` 下为证书生成与假 mTLS 服务端 |
| 测试 | `test/` | 契约、连接控制器、三档分组、草稿会话、新建会话、提问卡、轮次卡、过程合并、滚动行为、文件页、配对档案与连接串等 |

## 验证（本机命令）

前置：Flutter 3.50.1（装在 `D:\Runtimes\flutter`，已在 PATH）。新机从零装环境见
[docs/android-build-env-setup.md](docs/android-build-env-setup.md)。
国内网络先设镜像（下面是当前终端临时生效；永久生效见该文 §3）：

```powershell
$env:PUB_HOSTED_URL='https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL='https://storage.flutter-io.cn'
```

以下命令都在仓库根执行：

```powershell
# 0) 日常唯一入口：静态检查 + 两条契约冒烟（改动后必跑，别靠记忆挑命令）
flutter pub get
dart run tool/check_all.dart

# 0.5) 涉及 UI / 壳 / 控制器的改动另跑组件测试
flutter test

# 1) 涉及 mTLS / 证书的改动
dart run tool/check_mtls.dart

# 2) 涉及桥 / 传输 / 帧形状的改动
dart run tool/check_bridge.dart

# 3) 桌面目标（开发期宿主，反馈快；不是产品形态）
flutter run -d windows

# 4) Android 目标（产品形态）
flutter build apk --debug
```

`check_all` = `dart analyze` + `contract_smoke` + `fixture_smoke` 三条串联，任一失败即非零退出。
`check_mtls` 自带临时证书生成与端口 0 分配；`check_bridge` 会起主仓开发夹具的真 `RemoteBridge`，
跑 `lan`（wss + 双向证书 + DER 固定）与 `loopback`（明文 ws，仅 `127.0.0.1`）两档。

### 手动跑 mTLS / 桥（调试用，非门禁）

一键脚本出问题、需要逐段看时，才用这些底层命令：

```powershell
# 生成开发证书（产物在 tool/dev/certs，已被 .gitignore 忽略）
# 依赖 @peculiar/x509：默认从 ../memora/hosts/memora-vscode/package.json 解析，
# 可用环境变量 MEMORA_CERT_DEPS 指向其他 package.json
node tool/dev/gen_certs.mjs

# 起本地 mTLS 服务端（打印 READY <port>，保持终端不关）
node tool/dev/mtls_server.mjs tool/dev/certs 0

# 另一个终端跑三用例（<port> 换上一行打印的端口）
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
真机走 LAN 档：宿主生成一次性连接串（含口令与客户端身份），手机粘贴即完成配对；2026-11-28 已在真机走通。

## 与主仓的协作方式（本仓单独打开即可）

本仓有自己的 `.trae/rules/`（契约真源红线 + 提交前校验），单独用 Trae 打开 `memora-mobile` 时按它执行，
不会被 memora 那套内核规则污染。

只在**帧形状变更**时才需要回主仓：主仓改桥 → `npm run fixtures:gen` → `npm run fixtures:check` →
回本仓 `dart run tool/check_all.dart`。反序会出现「本仓绿、契约已过期」。

## 已验证 / 未验（禁止混写）

**已验证**：

- **Dart VM 级（2026-11-27）**：`check_all` 全绿（`contract_smoke` 21 项 + `fixture_smoke` 16 项）；
  mTLS 三用例（`ok` 断言 `TLSv1.3` 与 `peerFp256` 逐字一致、`wrong-pin` 命中 `CERTIFICATE_VERIFY_FAILED`、
  `no-client-cert` 命中 `TLSV1_ALERT_CERTIFICATE_REQUIRED`）；桥联调 lan / loopback 两档跑通
  `hello` → `hello_ok` → `session_list_ok` → `sub` → `snapshot`（夹具假数据）。
- **Windows 桌面（2026-11-27）**：`flutter build windows --debug` 出包并启动存活。
- **Android 真机（2026-11-28 · 小米 13 / Android 16）**：`flutter build apk --debug` 出包装机；
  粘贴连接串完成双向证书配对；会话列表、进入会话发提示词、右下「＋」新建会话均走通。
  构建环境见 [docs/android-build-env-setup.md](docs/android-build-env-setup.md)。
- **提问卡提交（0.2.2 · 2026-12-02 真机通过）**：触发 ask → 选选项 / 自定义输入 → 提交 →
  卡片消失任务续跑；关闭 App 后重开自动重连（同日复测）。超时提示与心跳半开检测为
  单测覆盖 + 链路健壮性，未在真实断网环境取证。

**未验（不得据本仓现状宣称）**：

- **后台连接存活**：**关闭 App 后重开自动重连已真机通过（2026-12-02）**；
  切后台 / 被系统杀掉后的持续存活与自动恢复未验；
  保活引导（电池豁免请求 + 应用设置直达）已实现，**真机切后台效果待验**（含各 OEM 差异）；
- **审批卡真机闭环**：宿主侧已实现，手机端出卡与回答尚未在真机点过；
- **断线恢复**：重连后自动重拉全量快照**已实现并单测覆盖；关闭 App 后重连已真机通过，
  详情页自动重订阅（断线期间不退出详情页）未验**；
  水位 `resume` 增量恢复**未接**（契约已备：`buildResumeFrame` / `ResumeOkFrame` /
  `ResetRequiredFrame`，check_all 断言）——宿主 `sub` 无条件推全量快照且 `conn.subs`
  是连接级，现在接通只会走 `reset_required`，等宿主 delta-only 能力再接；
- **iOS**：平台目录未加入，全部未验；
- **字段级契约**：`snapshot` / `append_text` / `process_event` 已由 golden fixture 锁住；
  `err` / `session_list_ok` 等样本仍未做。

## 命名与注释约定

- Dart 文件 `snake_case`；类 `UpperCamelCase`；变量 / 方法 `lowerCamelCase`；常量 `CONSTANT_CASE`
  （因此不启用 `constant_identifier_names`）。
- 文件级 / 类级 / 函数级均写注释；注释只解释「为什么」和边界，不复述代码。

## 构建环境与依赖镜像（国内网络）

新机从零搭编译环境（JDK / Android SDK / 四个下载源 / 踩坑表 / 磁盘预算），见
[docs/android-build-env-setup.md](docs/android-build-env-setup.md)——那是这部分内容的
**唯一真源**，本文不再重复。

日常只需当前终端临时设两个 Dart 包镜像（永久生效见该文 §3）：

```powershell
$env:PUB_HOSTED_URL='https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL='https://storage.flutter-io.cn'
```
