---
name: memora-mobile-release
description: 手机端 memora-mobile（Flutter · 仅 Android APK）的 GitHub Release 发版执行流程：Step 0 前置闸（方案 §二 前置条件逐条核对 + 收据预建）→ CHANGELOG 落版 → 版本三方一致 + check_all 门禁 → 收据 tag 前定稿 → 推 main 后单独推 tag `v*` 触发 mobile-release.yml → GitHub Release 产物核验 → 发版后订正。触发场景：用户说『发手机端版本 / memora-mobile 发版 / 手机仓发版 / 打 v0.x.y』时。
---

# 手机端发版执行（memora-mobile-release）

> 把 `memora-mobile` 从「就绪」推到「GitHub Release 已挂 APK」的端到端流程。
> 与主仓内核发版（npm）、宿主发版（vsce / Marketplace）互补：本仓只发 GitHub Release APK，不做 Play 商店、不做 iOS（真源 = 方案文档 §六「明确不做」）。

## 真源分工（本文不复制内容，只写调用形式与执行层护栏）

| 内容 | 真源 | 本文角色 |
| --- | --- | --- |
| 前置条件 / 执行顺序 / CI 设计 / 常见坑 | `docs/方案-手机端发版-20261130.md` §二 / §三 / §四 / §五 | 只给逐条核对动作 |
| 已发版收据（字段表 = 每版一节） | 同上 §八；字段口径 = `.trae/rules/ledger-release.md` §2 | 只给落盘时序（tag 前定稿 / tag 后补记） |
| 门禁命令与提交纪律 | `.trae/rules/verification.md` | 不复述清单，只写本流程的调用点 |
| 版本号判定（改动形态 → 版本号） | 主仓 `../memora/.trae/skills/memora-kernel-release/references/pre-release-audit.md` §2.5 | 主仓不在侧时按「patch=修与文案 / minor=新增入口或协议扩张」自判，结论写进收据「审查方式」行 |
| 台账 | 项目记忆 `project_memory.md`（本仓唯一台账，见 `.trae/rules/ledger-release.md` §1） | 落批次条目，回报正文不算账 |

## 头号铁律（违反即永久瑕疵）

- **tag 是不可逆点**：CHANGELOG 落版、pubspec bump、收据定稿、`check_all` 全绿 —— 全部在 `git tag vX.Y.Z` 之前提交到 tag 指向的 commit。GitHub Release 由 tag 触发一次性生成，带伤版本只能 bump 重发。
- **推送两步分开、顺序不可换**：先单独 `git push origin main` 并只读核验 `git ls-remote origin refs/heads/main` == 本地 `HEAD`，再单独 `git push origin vX.Y.Z`。禁止 `git push origin main vX.Y.Z` 一次推双 ref（主仓 0.13.0 实踩：合并推被安全层整体 SIGTERM，双 ref 同时落空）。
- **versionCode 禁止手改 `+N`**：CI 用 `--build-number $GITHUB_RUN_NUMBER` 覆盖；pubspec 的 `+N` 基线只随版本 bump 自然递增（方案 §2.3）。

## tag 格式真源

- 本仓 tag = **`vX.Y.Z`**（如 `v0.3.1`）。`mobile-release.yml` 触发条件 = `v*` / `mobile@*`（另留 `workflow_dispatch` 预演）。
- ⚠️ 勿用 `vscode@*`（宿主轴）/ `memora@*`（不存在的轴）；主仓内核也是 `v*` 但分属不同仓库，互不干扰。
- 枚举历史：`git tag -l "v*"`。

## 六步法（Step 0 是前置闸，不属六步）

> **顺序不可换：先审、再修、后验。** 审查与修复会改代码 ⇒ Step 2 门禁必须排在所有修复之后；收据要与门禁的 head 对上 ⇒ 收据定稿在门禁之后、tag 之前。

### Step 0：前置闸

1. **工作树与区间**（PowerShell，`;` 连接）：
   ```powershell
   git status --porcelain; git log --oneline -5
   $prev = git describe --tags --abbrev=0 --match 'v*'
   git log ($prev + '..HEAD') --oneline; git rev-list --count ($prev + '..HEAD')
   ```
2. **前置条件逐条核对**（方案 §二；每条给命令输出进收据，不采信记忆）：正式签名 fail-closed / versionCode 口径 / 最低宿主版本声明（README + `intro_page.dart` `_MIN_PLUGIN_VERSION` 同步）/ `allowBackup=false` / 仓库卫生（`git ls-files` 无 keystore、私钥、token）/ 真机清单（§2.5 —— 用户本人执行，**代跑不得记「已验收」**）。
3. **内核/宿主配套面**：本版若消费宿主新能力（新词根、新快照字段），最低宿主版本声明必须随配套宿主上调——引用关系写进 CHANGELOG 条目与收据。
4. **收据预建**：在方案文档 §八 追加 `### 8.x X.Y.Z 发版收据（YYYY-MM-DD）` 骨架（字段表照 `ledger-release.md` §2 + §8.7 先例），状态 = 待 tag；Step 3 填值，Step 6 补产物。
5. **阻断**：§二 前置缺任一条、或区间内有未处置审查发现 ⇒ 停在 Step 0 报告，不进 Step 1。

### Step 1：CHANGELOG 落版（tag 前提交）

1. `CHANGELOG.md` `## Unreleased` 区：**逐提交对拍**区间内全部用户可见改动（漏条目 = 既成事实缺口，见 §8.7 先例）→ 改标题为 `## X.Y.Z`，日期留空（Step 3 收据定稿时与发布日 ±1 天一并写，或落版当天写）。
2. 判号结论（patch / minor + 理由）写进收据「审查方式」行，不写进 CHANGELOG 标题。
3. 收据引用 CHANGELOG 条目数时按「区间实测 + 对拍命令」三件套，不裸写数字。

### Step 2：版本三方一致 + 本地门禁

1. **三方一致**：`pubspec.yaml` `version: X.Y.Z+N` = CHANGELOG `## X.Y.Z` = 即将推送的 tag `vX.Y.Z`（versionName 部分）。
2. **门禁**（真源 = `verification.md`，命令不复述）：
   - 必跑 `dart run tool/check_all.dart`（四步：analyze + flutter test + contract smoke + fixture smoke）；
   - `check_bridge`：涉及 `lib/src/transport/bridge_client.dart` / `lib/src/contract/handshake.dart` 时**必跑**，否则条件跳过——跳过判据命令写进收据（`git diff --name-only <prev-tag>..HEAD -- <涉桥文件>` = 空）；
   - `check_mtls`：同上，涉 `pinned_tls_client.dart` / `tool/mtls_smoke.dart` / 证书生成才跑；
   - UI 面改动 `check_all` 第二步的 `flutter test` 已覆盖，新增组件树断言须落进 `test/*.dart`。
3. 测试报告按「文件数 + 用例数」两维度记，失败 0 才放行。

### Step 3：收据定稿（tag 前必做，不许只活在回报里）

1. 填 §八 收据表：版本/tag、审查端点（本收据前最后一笔提交短哈希 + 时刻）、端点后记账提交（`git log <端点>..HEAD --oneline` 现取）、区间（`git rev-list --count` 锚定上一 tag）、审查方式（三原则抽查 + 判号）、审查发现/观察项、真机验收（**代跑就写代跑实测，真机项写未验证**）、产物核验（tag 后补）。
2. 门禁表逐项标**真校验 / 条件跳过（附判据原文）/ 未查实**——「全绿」可同时容纳真校验与空转，不标态读者无法分不出。
3. `git status --porcelain` 必须干净（收据 = tag 前最后一笔）。

### Step 4：发版（先推 main，再推 tag）

1. 推 main → 只读核验 `git ls-remote origin refs/heads/main` == 本地 HEAD；不等 ⇒ 停在 main 排障，不得推 tag。
2. `git tag -a vX.Y.Z -F <tag消息>`（annotated）→ 单独 `git push origin vX.Y.Z`；推完 `git ls-remote origin 'refs/tags/vX.Y.Z*'` 双字段核对（tag 对象 + 解引用 commit）。
3. 多 push URL：`origin` 配双远端时**逐地** `git ls-remote <url> <ref>`，不看整体退出码（gitee + github 各查一遍）。
4. 流水线 = `mobile-release.yml`：SDK/NDK/CMake 安装 → `check_all` → `flutter test` → release 构建（`--build-number $GITHUB_RUN_NUMBER`）→ `apksigner` 非 debug 双闸 + tag↔versionName 闸 → 产物 `memora-mobile-<version>.apk` + sha256 → 幂等上传 GitHub Release。

### Step 5：产物核验（判据 = Release 实读，不认 run 状态 API）

> 🔴 Actions run 状态 API 有快照延迟（主仓 0.4.0 实证）；判成功 = **GitHub Release 已建且 asset 正确** + run conclusion（后到）。

1. `gh release view vX.Y.Z --json publishedAt,assets` 实读：asset 名 = `memora-mobile-X.Y.Z.apk`、`state: uploaded`、字节数与 `digest`。
2. run：`gh run list --branch vX.Y.Z` → `gh run view <id>` conclusion = success（失败先分类：门禁/构建红 → 删 tag 重打（删前先核 Release 未生成）；出口红 → 见主仓 host-release「仅补发」概念，本仓目前无补发入口，只能 bump）。
3. **残留边界不因发版消失**（方案 §六）：Release 说明与收据不得暗示「后台存活 / 审批卡真机闭环 / 断线增量恢复」已支持。

### Step 6：发版后订正（收据 + 台账归档三件套）

> 参考主仓「版本索引 ↔ 归档表 ↔ 台账条目」一致性闸的机制精神；本仓不新造归档目录
> （`.trae/rules/ledger-release.md` §2），三件套的本地落点 = **§8.1 版本索引行 + §8.x 收据 + project_memory 批次条目**，缺一即归档断裂。

1. 收据补记「产物已核验」段（照 §8.7 文末先例：published_at / asset 字节数 / sha256 双处一致 / run id 与 head_sha / 耗时；证据来源 = GitHub API 本机实读）。
2. **§8.1 版本 / tag / Release 表追加本版一行**（方案 §8.3 明文规定「后续每发一版，在 §8.1 追加一行」——收据小节与索引行是**两个动作**，只写收据必漏索引，0.3.1 实踩）；顺带核对表下 bullet 的 `pubspec.yaml 当前 =` 陈述是否仍与 `pubspec.yaml` 实读一致（0.3.1 实踩：停在 `0.2.2+3` 两个版本没跟上）。
3. 项目记忆 `project_memory.md` 落批次条目（落地批次同批入账，见 `.trae/rules/ledger-release.md` §1）。
4. **三件套一致性核对**：同版本号在 §8.1 行、§8.x 收据标题、project_memory 批次条目三处齐备且字段互洽（sha256 / run id / tag commit 三处同值）——对应主仓 hygiene「版本索引三方一致」判据的本地形态。
5. 提交（conventional commits，逐文件 `git add`，禁 `-A` / `commit -a`）；推送按用户节奏，发版收尾的记账提交默认只提交不推送。

## 已知坑（对抗式核查清单）

- 🔴 **三颗地雷在 CI 侧**（gradle-wrapper 腾讯镜像 / 阿里云仓库优先级 / jni 原生依赖要 NDK+CMake）——真源 = 方案 §4.1，workflow 已内置处置；改 workflow 前先读该节，本文件不复制。
- 🔴 **签名 fail-closed**：拿不到 `key.properties` 四项必须让 release 构建显式失败，绝不回落 debug（方案 §2.2）；`apksigner` 断言非 `CN=Android Debug`。
- 🔴 **手机端零 l10n**：UI 文案硬编码中文（单语），无 bundle 键面校验——改文案只需过 `check_all`，不存在 nls 门。
- 🔴 **本仓无独立 node_modules / pnpm 门禁**：全部 Dart 侧，`dart` 未进 PATH 时用跑 check_all 的那个 dart 可执行文件全路径（`verification.md` 口径）。
- 🔴 **跨仓引用写 `../memora/...`**：仓内写相对路径，不写本机绝对路径（方案 §七 自查口径；公开仓卫生）。
- 🔴 **真机验收归属**：桌面端 Flutter 取证不能替代 Android 真机（方案 §2.5）；代跑 = 「代跑实测」，不得记「已验收」（`ledger-release.md` §2 验收人归属字段）。

## 验收门槛

GitHub Release 存在 + asset `memora-mobile-X.Y.Z.apk` 已上传且 sha256 双处一致 + run conclusion = success + 收据 §8.x 字段齐全（含产物核验补记）+ **归档三件套齐备**（§8.1 版本索引行 / §8.x 收据 / project_memory 批次条目，同版字段互洽）+ `check_all` 绿（收据 head 对得上）+ CHANGELOG 无 Unreleased 残留 + 三方版本一致 = 完成。
