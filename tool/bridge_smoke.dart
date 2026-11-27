/// 桥冒烟：用仓库内 [BridgeClient] 跑「连接 → hello → 会话列表 → 订阅 → 快照」。
///
/// 前置：主仓开发夹具桥已启动并打印 `BRIDGE_READY`（由 `tool/check_bridge.dart` 编排）。
/// 本脚本只做断言与打印，不自己起服务、不生成证书。
///
/// 两档（差异只在传输层，断言链完全相同）：
///   lan      —— wss + 客户端证书 + 服务端 DER 固定（真机路径的同构替身）；
///   loopback —— 明文 ws + 只绑 127.0.0.1（方案 profile 2，仅开发验证）。
///
/// 失败必须可分辨（否则「连不上」和「契约坏了」会混成一个红）：
///   2 = 宿主以 err 拒绝（握手 / 请求）；3 = 帧契约违规；4 = TLS / 连接失败；5 = 等待超时。
///
/// 用法（仓库根）：
///   dart run tool/bridge_smoke.dart lan <host> <port> <pinFile> <certsDir> <phoneFp> <passcode> <sid>
///   dart run tool/bridge_smoke.dart loopback <host> <port> <sid>
library;

import 'dart:async';
import 'dart:io';

import 'package:memora_mobile/memora_mobile.dart';

/// 对已构造的客户端跑完整断言链；返回退出码。
Future<int> _runAssertions(BridgeClient client, String sid) async {
  try {
    final HelloOkFrame hello = await client.open();
    stdout.writeln(
      'RESULT hello_ok pcId=${hello.pcId} caps=${hello.caps.join(',')} '
      'assistantSid=${hello.assistantSid}',
    );

    final SessionListOkFrame list = await client.requestSessionList();
    stdout.writeln(
      'RESULT session_list_ok count=${list.sessions.length} '
      'ids=${list.sessions.map((SessionSummary s) => s.sessionId).join(',')}',
    );
    if (!list.sessions.any((SessionSummary s) => s.sessionId == sid)) {
      stderr.writeln('FAIL 会话列表不含目标会话 $sid');
      return 1;
    }

    final SnapshotFrame snapshot = await client.subscribe(sid);
    stdout.writeln(
      'RESULT snapshot sid=${snapshot.sid} seq=${snapshot.seq} '
      'phase=${snapshot.phase} rounds=${snapshot.rounds.length} '
      'pending=${snapshot.pendingQueue.length}',
    );
    if (snapshot.sid != sid || snapshot.phase.isEmpty) {
      stderr.writeln('FAIL 快照会话定址或相位不合法');
      return 1;
    }
    return 0;
  } on BridgeErrorException catch (error) {
    // 宿主明确拒绝：不是链路问题，是配对 / 权限 / 会话不存在
    stdout.writeln('RESULT rejected $error');
    return 2;
  } on FrameFormatException catch (error) {
    // 契约违规：手机端解析与宿主下发的字段形状不一致
    stdout.writeln('RESULT contract_violation $error');
    return 3;
  } on TlsException catch (error) {
    stdout.writeln('RESULT tls_error $error');
    return 4;
  } on SocketException catch (error) {
    stdout.writeln('RESULT connect_error $error');
    return 4;
  } on TimeoutException catch (error) {
    stdout.writeln('RESULT timeout $error');
    return 5;
  } on Object catch (error) {
    stdout.writeln('RESULT unexpected $error');
    return 1;
  } finally {
    await client.close();
  }
}

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    _usage();
    exitCode = 64;
    return;
  }
  final String mode = args[0];
  final int? port = args.length > 2 ? int.tryParse(args[2]) : null;
  if (port == null) {
    _usage();
    exitCode = 64;
    return;
  }

  if (mode == 'loopback') {
    // 回环档：无证书、无口令；参数只剩 host / port / sid
    if (args.length < 4) {
      _usage();
      exitCode = 64;
      return;
    }
    final BridgeClient client = BridgeClient.loopback(
      host: args[1],
      port: port,
      deviceId: 'memora-mobile-smoke',
    );
    exitCode = await _runAssertions(client, args[3]);
    return;
  }

  if (mode != 'lan') {
    _usage();
    exitCode = 64;
    return;
  }
  if (args.length < 8) {
    _usage();
    exitCode = 64;
    return;
  }
  final File pinFile = File(args[3]);
  if (!pinFile.existsSync()) {
    stderr.writeln('找不到 ${args[3]}；先运行 node tool/dev/gen_certs.mjs');
    exitCode = 66;
    return;
  }
  final String certsDir = args[4];
  final BridgeClient client = BridgeClient(
    host: args[1],
    port: port,
    deviceId: 'memora-mobile-smoke',
    phoneFp: args[5],
    passcode: args[6],
    pinned: PinnedTlsClient(
      expectedServerCertificateDerBase64: pinFile.readAsStringSync().trim(),
      clientCertificateChainPath: '$certsDir/client-cert.pem',
      clientPrivateKeyPath: '$certsDir/client-key.pem',
    ),
  );
  exitCode = await _runAssertions(client, args[7]);
}

/// 打印用法并以 64 退出（参数错误不算链路失败）。
void _usage() {
  stderr.writeln(
    'usage: dart run tool/bridge_smoke.dart lan <host> <port> <pinFile> '
    '<certsDir> <phoneFp> <passcode> <sid>\n'
    '       dart run tool/bridge_smoke.dart loopback <host> <port> <sid>',
  );
}
