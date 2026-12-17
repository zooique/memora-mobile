---
alwaysApply: true
description: memora-mobile 提交前校验与提交纪律——改完必须跑 check_all，门禁不许绕过
---

# 提交前校验

改动后**必须**跑一键校验（四步，漏跑任何一步都算未验）：

```powershell
dart run tool/check_all.dart
```

它依次执行 `dart analyze` → `flutter test` → `tool/contract_smoke.dart`（内联 JSON）→ `tool/fixture_smoke.dart`（golden fixture）。
`dart` 未进 PATH 时，用跑 check_all 的那个 dart 可执行文件全路径调用即可（脚本内部用 `Platform.resolvedExecutable`，
子进程与父进程同一个 SDK，不会串版本）。

**单测半步的来历**：`b28457a` 新增 5 个 `test/*.dart` 时，脚本当时只有 analyze + 两条冒烟，三步全绿却一条测试没跑
（门禁绿 ≠ 被测的假绿）。现在 `flutter test` 是第二步，`dart analyze` 只查类型、不验行为，两者不能互相替代。

**涉及 mTLS 的改动**（`lib/src/transport/pinned_tls_client.dart`、`tool/mtls_smoke.dart`、
`tool/dev/mtls_server.mjs`、证书生成）**另外必须**跑：

```powershell
dart run tool/check_mtls.dart
```

它自带临时证书生成（每次重生成，规避 24h 有效期，DER 固定与 server 证书必然配对）、
Node TLS server 生命周期（端口 0 由 OS 分配）与三用例断言（`ok` 须 200；
`wrong-pin` 须命中 `CERTIFICATE_VERIFY_FAILED`；`no-client-cert` 须命中
`TLSV1_ALERT_CERTIFICATE_REQUIRED`），任一失败即非零退出。

**为什么不并入 `check_all`**：`check_all` 的外部依赖只到 flutter SDK 为止，mTLS 还要
Node server + `@peculiar/x509` 生成证书 + 进程编排；硬塞会让日常校验背上证书与端口两处外部故障源，
证书过期时整条检查假红。独立入口 + 本规则登记 = 改坏 mTLS 必被挡，且不污染日常校验。
`check_mtls` 依赖 `node` 在 PATH 且主仓宿主已装 `@peculiar/x509`（证书生成脚本按
`../memora/hosts/memora-vscode/package.json` 解析依赖，可用 `MEMORA_CERT_DEPS` 覆盖）。

**涉及桥 / 传输层 / 新增帧形状的改动**（`lib/src/transport/bridge_client.dart`、
`lib/src/contract/handshake.dart`、`tool/bridge_smoke.dart`）**另外必须**跑：

```powershell
dart run tool/check_bridge.dart
```

它先用 `tool/dev/gen_certs.mjs` 重生成临时证书，再以宿主目录为 cwd 启动主仓开发夹具
`hosts/memora-vscode/scripts/dev-bridge.mjs`，按 `lan`（wss + 双向证书 + DER 固定）与
`loopback`（明文 ws，仅 127.0.0.1）**两档各跑一遍**，最后用 `tool/bridge_smoke.dart`
断言 hello_ok → session_list_ok → snapshot 全链路。两档共用同一断言链：
它们只差传输层，两档都绿才说明帧解析没有被绑死在安全通道上。
外部依赖：`node` 在 PATH、主仓宿主已 `npm install`（需要 `ws` / `esbuild`）；
主仓不在默认相对位置时用 `MEMORA_HOST_DIR` 覆盖。

**口径**：它验的是「真桥实现 + 假宿主数据」，不等于真实 VS Code 宿主联调，
也不构成手机端（Android/iOS）验收。

**涉及 UI / 壳的改动**（`lib/main.dart`、`lib/src/ui/`）：`check_all` 第二步已是 `flutter test`，无需另跑；
但**新增**组件树断言必须落进 `test/ui_shell_test.dart` 或对应的 `test/*.dart`——壳的单主页结构
（宝入口 / 来源分组 / 待审批角标）与设置页自检链路由 `test/ui_shell_test.dart` 固定，
只改实现不补用例，等于新增的 UI 面仍未验。

**涉及帧形状的改动**：先在主仓宿主改 + `npm run fixtures:gen` + `npm run fixtures:check`，
再回本仓跑 `check_all`。顺序反了会出现「本仓绿、契约已过期」。

# 提交纪律

- conventional commits（`feat:` / `fix:` / `docs:` / `test:` / `chore:`），body 每行 <100 字。
- **不加** `--no-verify`、不跳过钩子。
- 推送需用户**明示**（远端已有 `origin`）；未明示时只提交、不推送。

# 注释与命名（项目补充）

写注释与命名的通用要求见全局用户规则（文件级/类级/函数级注释、`snake_case` 文件、`UpperCamelCase` 类、
`lowerCamelCase` 变量、`CONSTANT_CASE` 常量），此处不重复。

本仓独有两条：

- 注释解释**为什么**和**边界**，不复述代码；引用契约时写「主仓 §章节 + 符号名」，**禁写行号**（行号无 SSOT）。
- 常量全大写，故 `analysis_options.yaml` 未启用 `constant_identifier_names`——不要为此改回层层 lint 预设（本仓零依赖）。
