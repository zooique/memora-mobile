/// 一键校验入口：静态检查 + 两条冒烟
///
/// 为什么收成一个入口：三条命令靠记忆，漏跑一条就等于没验（且漏的往往是 fixture 那条）。
/// 子进程统一用 `Platform.resolvedExecutable`——即「跑本脚本的那个 dart」，
/// 保证 `analyze` / `run` 与调用方同一个 SDK，不会出现便携 SDK 与 PATH 版本串号。
///
/// 用法（仓库根）：dart run tool/check_all.dart
library;

import 'dart:convert';
import 'dart:io';

/// 一条校验步骤：参数 + 人类可读名
class _Step {
  const _Step(this.name, this.args);

  /// 步骤名（打印用）
  final String name;

  /// 传给 dart 的参数
  final List<String> args;
}

void main() {
  final dart = Platform.resolvedExecutable;
  const steps = <_Step>[
    _Step('dart analyze', ['analyze']),
    _Step('契约冒烟（内联 JSON）', ['run', 'tool/contract_smoke.dart']),
    _Step('golden fixture 断言', ['run', 'tool/fixture_smoke.dart']),
  ];

  for (final step in steps) {
    stdout.writeln('=== ${step.name} ===');
    // 显式按 UTF-8 解码子进程输出：Windows 控制台代码页（GBK）会把中文步骤名解成乱码
    final result = Process.runSync(
      dart,
      step.args,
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
