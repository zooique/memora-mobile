---
alwaysApply: true
description: memora-mobile 契约真源与禁止事项——帧字段以主仓宿主代码为准，fixture 只能重生成
---

# 契约真源（本仓唯一红线）

本仓是**客户端**，协议不自持。任何帧字段、错误码、水位语义，真源都在主仓 memora：

| 内容 | 真源 |
| --- | --- |
| 帧封套 / 上行解析 / 下行构造 | `hosts/memora-vscode/src/extension/host/remote/remoteBridgeProtocol.ts` |
| 快照裁剪口径（`TrimmedRound`） | 同目录 `remoteSnapshotTrim.ts` |
| 设计与判据（含未实现面的约定） | `docs/方案-手机远程控制-20261110.md` §6 |

## 禁止

- ❌ **复制**主仓 `protocol.ts` / `remoteBridgeProtocol.ts` 进本仓（= 第二真源，必漂移）。
- ❌ **手改** `test/fixtures/remote/*.json`：样本唯一写入口是主仓 `npm run fixtures:gen`。
  手改后主仓单测仍绿（它只认重算结果），本仓会拿伪造样本"通过"——契约测试退化成装饰。
- ❌ 在客户端**发明**字段（如给快照补 `activity`）。宿主不下发的键一律不加。
- ❌ 把方案文档里的**示例**当字段真源：文档可能与代码脱节（2026-11-27 已踩过 `state` 形状），
  冲突时以宿主代码为准，并回主仓订正文档。

## 未知封套的处理

不认识的 `t` / `kind` → `UnknownFrame` **透传**（保留原帧，不猜字段、不丢弃）；
认识的封套缺必填字段 → 抛 `FrameFormatException`（**不许静默降级**：静默会让「快照没到」表现为「App 没反应」）。

## 生成/校验

```powershell
cd ..\memora\hosts\memora-vscode ; npm run fixtures:gen   # 重生成样本并镜像到本仓
```
