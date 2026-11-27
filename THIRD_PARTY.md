# 第三方代码登记

本仓**不是 fork**，也不 vendored 任何上游整仓。所有借用都必须在这里留一行账。

## 上游参考（当前 vendored 文件数：0）

| 项目 | 许可 | 快照 | 用途 | 本仓已借用文件 |
|---|---|---|---|---|
| [`K9i-0/ccpocket`](https://github.com/K9i-0/ccpocket) | MIT | commit `9e87d373`（version 1.189.0+348，2026-11-27 浅克隆只读） | **叶子供体**：会话列表卡片、列表骨架、审批卡 UI 的交互参考 | **无**（本轮未复制任何文件） |

上游快照的静态判定（为什么只借叶子、不搬连接层）记录在主仓方案 §18.5.1.1。

## 允许借用的面（将来借用时逐文件登记）

- UI 叶子：`session_card`、会话列表骨架、审批卡 / 问题卡的呈现与交互顺序；
- 通用写法：Flutter `ListView` 保位滚动、审批卡三态的按钮布局。

借用时必须在本表补一行：**上游提交 + 文件路径 + 本仓落点 + 改了什么**。

## 禁止搬用的面（搬了就是第二执行面 / 第二真源）

- `apps/mobile/lib/services/bridge_service.dart`（约 205 KB，provider-bound 的连接 / 重连层）；
- provider 专有 DTO 与语义：`codexSandboxMode` / `claudeEffort` / `antigravitySettings`、Codex / Claude / Antigravity 的会话路由；
- 任何 relay / daemon / companion server、Firebase / RevenueCat / 内购与遥测相关代码；
- 上游的协议实现（`get_history_delta` / `approve_always` 等）：memora 的契约真源在主仓方案 §6，
  只允许在 App 侧做**映射**，不允许把上游协议当第二份契约。

## 许可

上游为 MIT；本仓为 MIT（见 `LICENSE`）。若未来引入 Apache-2.0 代码，必须同时保留其 NOTICE 并在上表登记。
