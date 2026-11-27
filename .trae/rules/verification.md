---
alwaysApply: true
description: memora-mobile 提交前校验与提交纪律——改完必须跑 check_all，门禁不许绕过
---

# 提交前校验

改动后**必须**跑一键校验（等价于三条命令，漏跑任何一条都算未验）：

```powershell
dart run tool/check_all.dart
```

它依次执行 `dart analyze` → `tool/contract_smoke.dart`（内联 JSON）→ `tool/fixture_smoke.dart`（golden fixture）。
`dart` 未进 PATH 时，用跑 check_all 的那个 dart 可执行文件全路径调用即可（脚本内部用 `Platform.resolvedExecutable`，
子进程与父进程同一个 SDK，不会串版本）。

**涉及帧形状的改动**：先在主仓宿主改 + `npm run fixtures:gen` + `npm run fixtures:check`，
再回本仓跑 `check_all`。顺序反了会出现「本仓绿、契约已过期」。

# 提交纪律

- conventional commits（`feat:` / `fix:` / `docs:` / `test:` / `chore:`），body 每行 <100 字。
- **不加** `--no-verify`、不跳过钩子。
- 本仓**只提交不推送**（无远端）；推送/建远端是独立决定，需明示。

# 注释与命名（项目补充）

写注释与命名的通用要求见全局用户规则（文件级/类级/函数级注释、`snake_case` 文件、`UpperCamelCase` 类、
`lowerCamelCase` 变量、`CONSTANT_CASE` 常量），此处不重复。

本仓独有两条：

- 注释解释**为什么**和**边界**，不复述代码；引用契约时写「主仓 §章节 + 符号名」，**禁写行号**（行号无 SSOT）。
- 常量全大写，故 `analysis_options.yaml` 未启用 `constant_identifier_names`——不要为此改回层层 lint 预设（本仓零依赖）。
