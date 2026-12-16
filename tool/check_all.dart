/// 一键校验入口：静态检查 + 单测 + 两条冒烟
///
/// 为什么收成一个入口：命令靠记忆，漏跑一条就等于没验（且漏的往往是 fixture 那条）。
/// 单测步骤一开始也漏了——`b28457a` 新增 5 个 `test/*.dart`，本脚本三步（analyze +
/// contract_smoke + fixture_smoke）全绿却一条测试都没跑，是「门禁绿 ≠ 被测」的假绿。
///
/// 子进程缺省用 `Platform.resolvedExecutable`——即「跑本脚本的那个 dart」，
/// 保证 `analyze` / `run` 与调用方同一个 SDK，不会出现便携 SDK 与 PATH 版本串号；
/// `flutter test` 只能走 flutter 命令（本仓测试依赖 flutter_test），故显式指定 exe。
///
/// 用法（仓库根）：dart run tool/check_all.dart
library;

import 'dart:convert';
import 'dart:io';

/// 一条校验步骤：参数 + 人类可读名
class _Step {
  const _Step(this.name, this.args, {this.exe});

  /// 步骤名（打印用）
  final String name;

  /// 传给可执行文件的参数
  final List<String> args;

  /// 可执行文件；缺省 = 当前 dart（同一 SDK）
  final String? exe;
}

void main() {
  final dart = Platform.resolvedExecutable;
  const steps = <_Step>[
    _Step('dart analyze', ['analyze']),
    // 缺了这步，本仓 31 个 test/*.dart 一条都不会被跑（analyze 只查类型，不验行为）
    _Step('单测（flutter test）', ['test'], exe: 'flutter'),
    _Step('契约冒烟（内联 JSON）', ['run', 'tool/contract_smoke.dart']),
    _Step('golden fixture 断言', ['run', 'tool/fixture_smoke.dart']),
  ];

  for (final step in steps) {
    stdout.writeln('=== ${step.name} ===');
    final exe = step.exe ?? dart;
    // 显式按 UTF-8 解码子进程输出：Windows 控制台代码页（GBK）会把中文步骤名解成乱码
    final result = Process.runSync(
      exe,
      step.args,
      // flutter 在 Windows 是 .bat，直接 spawn 解析不到，须过 shell
      runInShell: step.exe != null,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    stdout.write(result.stdout);
    stderr.write(result.stderr);
    if (result.exitCode != 0) {
      stderr.writeln('CHECK_ALL failed at: ${step.name} (exit ${result.exitCode})');
      exitCode = 1;
      return;
    }
  }
  stdout.writeln('CHECK_ALL ok');
}
