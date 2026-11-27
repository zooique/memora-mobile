/// mTLS 一键校验：自带临时证书生成 + Node TLS server 生命周期 + 三用例断言。
///
/// 为什么不并入 `check_all`：那个入口是零外部依赖的纯 Dart 校验（analyze + 两条内联冒烟），
/// 而 mTLS 冒烟需要外部 Node server + `@peculiar/x509` 证书生成 + 进程编排。
/// 硬塞会让「零依赖一键校验」背上外部进程，且证书 24h 过期时整条检查假红。
/// 故独立成入口，写进 `verification.md`：改 `pinned_tls_client` / 证书栈必须跑本脚本。
///
/// 证书每次重新生成（只够一次冒烟），保证 DER 固定值与 server 证书必然配对、
/// 不会因隔天过期而假红。server 用端口 0 由 OS 分配，避免固定端口冲突。
///
/// 用法（仓库根）：dart run tool/check_mtls.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mtls_cases.dart';

const _certsDir = 'tool/dev/certs';
const _pinFile = '$_certsDir/server-der.b64';
const _smoke = 'tool/mtls_smoke.dart';

Future<int> _run(String exe, List<String> args) async {
  final result = await Process.run(
    exe,
    args,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  stdout.write(result.stdout);
  stderr.write(result.stderr);
  return result.exitCode;
}

Future<void> main() async {
  final dart = Platform.resolvedExecutable;

  stdout.writeln('=== 生成临时证书 ===');
  if (await _run('node', ['tool/dev/gen_certs.mjs', _certsDir]) != 0) {
    stderr.writeln('CHECK_MTLS failed: 证书生成失败');
    exitCode = 1;
    return;
  }

  final server = await Process.start(
    'node',
    ['tool/dev/mtls_server.mjs', _certsDir, '0'],
  );
  final ready = Completer<int>();
  utf8.decoder
      .bind(server.stdout)
      .transform(const LineSplitter())
      .listen((line) {
    stdout.writeln('[server] $line');
    final match = RegExp(r'^READY (\d+)$').firstMatch(line.trim());
    if (match != null && !ready.isCompleted) {
      ready.complete(int.parse(match.group(1)!));
    }
  });
  utf8.decoder.bind(server.stderr).listen((line) {
    stderr.writeln('[server] $line');
  });

  try {
    final port = await ready.future.timeout(const Duration(seconds: 15));
    for (final mode in cases) {
      stdout.writeln('=== $mode ===');
      final code = await _run(
        dart,
        ['run', _smoke, '$port', _pinFile, mode, _certsDir],
      );
      if (code != 0) {
        stderr.writeln('CHECK_MTLS failed at: $mode (exit $code)');
        exitCode = 1;
        return;
      }
    }
    stdout.writeln('CHECK_MTLS ok');
  } on TimeoutException {
    stderr.writeln('CHECK_MTLS failed: server 启动超时');
    exitCode = 1;
  } finally {
    server.kill();
  }
}
