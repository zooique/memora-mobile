/// 桥联调一键校验：临时证书 + 主仓开发夹具桥（两档）+ `bridge_smoke` 断言。
///
/// 两档都跑：`lan`（wss + 双向证书 + DER 固定）与 `loopback`（明文 ws，仅本机）。
/// 它们共用同一条断言链，区别只在传输层——两档都绿才能说明客户端没有把「安全通道」
/// 与「帧解析」耦合在一起。
///
/// 口径（勿读成产品验证）：真 `RemoteBridge` + 真 mTLS，但**宿主数据是夹具假数据**
/// （1 个会话 + 1 个轮次），也不构成手机端（Android/iOS）验收。
///
/// 为什么不并入 `check_all`：本检查需要 `node` 与主仓宿主的 `ws` / `esbuild` 依赖，
/// 且要起长驻进程；`check_all` 是零外部依赖的纯 Dart 校验（与 `check_mtls` 同一分工）。
///
/// 用法（仓库根）：dart run tool/check_bridge.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 证书目录（已被 .gitignore 忽略，只在本机生成）。
const String _certsDir = 'tool/dev/certs';

/// 服务端证书 DER 的 base64（Dart 侧做等值固定的输入）。
const String _pinFile = '$_certsDir/server-der.b64';

/// 冒烟脚本（断言 hello → session_list → snapshot）。
const String _smoke = 'tool/bridge_smoke.dart';

/// 主仓宿主目录（相对手机仓根；可用环境变量覆盖以适配不同 checkout 布局）。
const String _defaultHostDir = '../memora/hosts/memora-vscode';

/// 要跑的两档（顺序即输出顺序）。
const List<String> _modes = <String>['lan', 'loopback'];

/// 跑一个子进程并把输出原样透出；返回退出码。
Future<int> _run(String exe, List<String> args) async {
  final ProcessResult result = await Process.run(
    exe,
    args,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  stdout.write(result.stdout);
  stderr.write(result.stderr);
  return result.exitCode;
}

/// 起一次夹具桥、跑一次冒烟、再收掉桥；返回冒烟退出码。
Future<int> _runCase({
  required String dart,
  required String hostDir,
  required String certsAbs,
  required String mode,
}) async {
  final List<String> bridgeArgs = <String>[
    'scripts/dev-bridge.mjs',
    '--mode',
    mode,
    '--host',
    '127.0.0.1',
    '--port',
    '0',
  ];
  // 只有 LAN 档需要证书
  if (mode == 'lan') bridgeArgs.addAll(<String>['--certs', certsAbs]);

  final Process bridge = await Process.start(
    'node',
    bridgeArgs,
    workingDirectory: hostDir,
  );

  // READY 行是唯一可信的启动判据：固定 sleep 既慢又不可靠
  final Completer<Map<String, Object?>> ready = Completer<Map<String, Object?>>();
  utf8.decoder
      .bind(bridge.stdout)
      .transform(const LineSplitter())
      .listen((String line) {
    stdout.writeln('[bridge:$mode] $line');
    final RegExpMatch? match =
        RegExp(r'^BRIDGE_READY (.+)$').firstMatch(line.trim());
    if (match != null && !ready.isCompleted) {
      ready.complete(jsonDecode(match.group(1)!) as Map<String, Object?>);
    }
  });
  utf8.decoder.bind(bridge.stderr).listen((String line) {
    stderr.writeln('[bridge:$mode] $line');
  });

  try {
    // esbuild 现打包 + 起 server，首次运行给足时间
    final Map<String, Object?> info =
        await ready.future.timeout(const Duration(seconds: 60));
    final Object? port = info['port'];
    final Object? connectHost = info['connectHost'] ?? '127.0.0.1';
    final Object? sid = info['sessionId'];
    if (port is! int || sid is! String) {
      stderr.writeln('CHECK_BRIDGE failed: [$mode] BRIDGE_READY 字段不完整');
      return 1;
    }

    final List<String> smokeArgs = <String>[mode, '$connectHost', '$port'];
    if (mode == 'lan') {
      final Object? phoneFp = info['phoneFp'];
      final Object? passcode = info['passcode'];
      if (phoneFp is! String || passcode is! String) {
        stderr.writeln('CHECK_BRIDGE failed: [lan] BRIDGE_READY 缺 phoneFp / passcode');
        return 1;
      }
      smokeArgs.addAll(<String>[_pinFile, _certsDir, phoneFp, passcode, sid]);
    } else {
      smokeArgs.add(sid);
    }

    return await _run(dart, <String>['run', _smoke, ...smokeArgs]);
  } on TimeoutException {
    stderr.writeln('CHECK_BRIDGE failed: [$mode] 夹具桥启动超时（60s 内未打印 BRIDGE_READY）');
    return 1;
  } finally {
    bridge.kill();
  }
}

Future<void> main() async {
  final String dart = Platform.resolvedExecutable;
  final String hostDir =
      Platform.environment['MEMORA_HOST_DIR'] ?? _defaultHostDir;

  stdout.writeln('=== 生成临时证书 ===');
  if (await _run('node', <String>['tool/dev/gen_certs.mjs', _certsDir]) != 0) {
    stderr.writeln('CHECK_BRIDGE failed: 证书生成失败');
    exitCode = 1;
    return;
  }
  // 桥在宿主目录里跑，故证书目录必须给绝对路径
  final String certsAbs = Directory(_certsDir).absolute.path;

  for (final String mode in _modes) {
    stdout.writeln('=== [$mode] 冒烟（hello → session_list → snapshot） ===');
    final int code = await _runCase(
      dart: dart,
      hostDir: hostDir,
      certsAbs: certsAbs,
      mode: mode,
    );
    if (code != 0) {
      stderr.writeln('CHECK_BRIDGE failed at: $mode (exit $code)');
      exitCode = 1;
      return;
    }
  }
  stdout.writeln('CHECK_BRIDGE ok');
}
