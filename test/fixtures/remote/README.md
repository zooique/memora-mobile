# 远程契约 golden fixture（镜像，禁止手改）

来源：memora 主仓 `docs/contract-fixtures/remote/`，由宿主生成器写出（唯一写入口）。

- 生成：`cd ../memora/hosts/memora-vscode` → `npm run fixtures:gen`
- 宿主侧断言（宿主构造 == fixture）：主仓 `src/extension/host/remote/__tests__/remoteFixtures.test.ts`
- 手机侧断言（fixture → DTO 字段级）：`dart run tool/fixture_smoke.dart`

| 文件 | 用途 |
|---|---|
| `snapshot.simple.{input,frame}.json` | 未裁剪快照：锁 `state` 对象、`attachmentUris` 必剥、队列字符串数组 |
| `snapshot.trimmed.{input,frame}.json` | 超限快照：锁尾部保留与 `truncated` 计数守恒 |

手改后果：主仓宿主单测仍会绿（它只认主仓那份），而手机断言会基于**伪造样本**通过 ——
等于把契约测试变成装饰。改样本一律重跑生成器。
