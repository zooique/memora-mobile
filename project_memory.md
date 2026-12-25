# 项目记忆（memora-mobile 唯一台账）

> 载体与字段纪律 = `.trae/rules/ledger-release.md` §1。本文件只记硬约束、教训与落地批次索引；
> 发版收据的唯一真源仍是 `docs/方案-手机端发版-20261130.md` §八，条目正文不复制收据内容（复制即第二真源）。
> 本文件于 0.3.2 发版前按制度新建：此前规则与本仓发版 skill 已指定它，但 git 全历史无此文件，属制度与执行断裂。

## Hard Constraints

- 帧字段 / 错误码 / 水位语义真源 = 主仓宿主代码，本仓不自持协议、不手改 golden fixture、不发明宿主不下发的字段（真源分工见 `.trae/rules/contract-source.md`）。
- 改完必跑 `dart run tool/check_all.dart`（四步，漏一步算未验）；涉桥 / 传输层另跑 `check_bridge`，涉 mTLS 另跑 `check_mtls`（判据与命令见 `.trae/rules/verification.md`）。
- 正式签名 fail-closed：`android/app/build.gradle.kts` 的 `gradle.taskGraph.whenReady` 缺签名即失败，绝不回落 debug；`versionCode` 由 CI `--build-number "$GITHUB_RUN_NUMBER"` 覆盖，仓内 `pubspec.yaml` 的 `+N` 只随版本 bump 自然递增，禁止手改。
- 发版推送分两步、顺序不可换：先单独推 `main` 并只读核验远端 HEAD == 本地 HEAD，再单独推 `vX.Y.Z`；禁止一次推双 ref（真源 = `.trae/skills/memora-mobile-release/SKILL.md` 头号铁律）。
- 真机验收归属：用户本人执行才记「已验收」；代跑只能记「代跑实测」，真机项标「未验证」；无截图就直说「口头确认、无截图文件」（真源 = `.trae/rules/ledger-release.md` §2 验收人归属字段）。

## Lessons Learned

- **归档搬家后相对链接会断**（主仓 0.18.0 实踩，机制同构）：跨目录搬文档时逐条复验相对链接；本仓收据集中在方案 §八，靠追加小节避免搬家。
- **归档三件套缺一即断裂**：`§8.1 版本索引行` + `§8.x 收据` + 本文件批次条目，三处同版本号与 sha256 / run id / tag commit 互洽；只写收据会漏 §8.1 行（0.3.1 实踩，已补 `81a5f83`）。
- **本机 `dart` / `flutter` 命令会把 `pubspec.lock` 的 hosted url 改写成 `pub.flutter-io.cn`**：与发版无关的镜像噪音，用 `git restore -- pubspec.lock` 定向还原、不入库（0.3.1 / 0.3.2 两次实踩）。触发条件 = 每次跑完门禁发现 `pubspec.lock` 被改。
- **material_ui 与 legacy flutter/material 同名类型不同源**：`flutter_markdown_plus` 的 `selectable: true` 会拉进 legacy `SelectableText`，缺 `MaterialLocalizations` ⇒ 长按白遮罩；系统文案代理同样必须取 `material_ui` 那份 `GlobalMaterialLocalizations.delegates`。判据与根因见 `lib/src/ui/selectable_markdown.dart` 顶部注释。
- **桌面端无 `AppLifecycleState.resumed`**：断线自愈不能只挂 `reconnectIfNeededOnResume`，须与冷启动共用 `_scheduleAutoRetry` 有限次链；显式动作归零预算、自动重试不自清零（0.3.2 落地）。
- **真机验收顺延口径**：按主仓 `POST-RELEASE-DEVICE-SWEEP-1`（2026-12-21 用户拍板「等最近更新发版后再用正式版认真测」），真机清单整体顺延到发版后系统验收；该条到期复查 2027-02-10，未验收前不得在 Release 说明暗示已支持。

## 发版批次条目

### 0.3.2（2026-12-25）

- 收据真源：`docs/方案-手机端发版-20261130.md` §8.9；版本索引同文件 §8.1；CHANGELOG `0.3.2`。
- 落地内容：系统文案本地化代理、正文长按选区层、桌面版断线自愈有限次重试、`lastOutcome` 三值注释澄清；README 补最低宿主版本指针（真源 `intro_page.dart` `_MIN_PLUGIN_VERSION`）。
- 判号：patch（`0.3.1 → 0.3.2`），无新增用户入口 / 无协议字段扩张。
- 门禁：`check_all` 真校验（34 文件 / 327 用例 / 0 failed），`check_bridge` 真校验（lan + loopback），`check_mtls` 条件跳过（判据空）。
- 真机：用户本人确认 1 项（zh-CN 长按工具栏文案，口头确认、无截图），其余未验证；归属 = 代跑实测；按 `POST-RELEASE-DEVICE-SWEEP-1` 顺延。
- 产物核验：tag `v0.3.2`（tag 对象 `4178c34f`，commit `95583d4`）；Release published_at `2026-12-25T01:19:08Z`，asset `memora-mobile-0.3.2.apk`（59,030,689 字节），sha256 `718d3ca006f9d16c0db21dda60f27315c83393883dc0350a5fe4e6ccb24bc334`（API `digest` 与 Release body 双处一致）；run `51699781453` conclusion = success（head_sha `95583d4`，7m20s）。资产下载实算遇 HTTP 504 / 超时，未做成、不宣称。三件套字段互洽见 §8.9 文末与 §8.1 行。
