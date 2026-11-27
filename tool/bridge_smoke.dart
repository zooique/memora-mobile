/// 桥冒烟：用仓库内 [BridgeClient] 跑「连接 → hello → 会话列表 → 订阅 → 快照」。
///
/// 前置：主仓开发夹具桥已启动并打印 `BRIDGE_READY`（由 `tool/check_bridge.dart` 编排）。
/// 本脚本只做断言与打印，不自己起服务、不生成证书。
///
/// 失败必须可分辨（否则「连不上」和「契约坏了」会混成一个红）：
///   2 = 宿主以 err 拒绝（握手 / 请求）；3 = 帧契约违规；4 = TLS / 连接失败；5 = 等待超时。
///
/// 用法（仓库根）：
///   dart run tool/bridge_smoke.dart <host> <port> <pinFile> <certsDir> <phoneFp> <passcode> <sid>
library;

import 'dart:async';
import 'dart:io';

import 'package:memora_mobile/memora_mobile.dart';

Future<void> main(List<String> args) async {
  if (args.length < 7) {
    stderr.writeln(
      'usage: dart run tool/bridge_smoke.dart <host> <port> <pinFile> '
      '<certsDir> <phoneFp> <passcode> <sid>',
    );
    exitCode = 64;
    return;
  }
  final String host = args[0];
  final int? port = int.tryParse(args[1]);
  if (port == null) {
    stderr.writeln('port 必须是整数');
    exitCode = 64;
    return;
  }
  final File pinFile = File(args[2]);
  if (!pinFile.existsSync()) {
    stderr.writeln('找不到 ${args[2]}；先运行 node tool/dev/gen_certs.mjs');
    exitCode = 66;
    return;
  }
  final String certsDir = args[3];
  final String phoneFp = args[4];
  final String passcode = args[5];
  final String sid = args[6];

  final BridgeClient client = BridgeClient(
    host: host,
    port: port,
    deviceId: 'memora-mobile-smoke',
    phoneFp: phoneFp,
    passcode: passcode,
    pinned: PinnedTlsClient(
      expectedServerCertificateDerBase64: pinFile.readAsStringSync().trim(),
      clientCertificateChainPath: '$certsDir/client-cert.pem',
      clientPrivateKeyPath: '$certsDir/client-key.pem',
    ),
  );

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
      exitCode = 1;
      return;
    }

    final SnapshotFrame snapshot = await client.subscribe(sid);
    stdout.writeln(
      'RESULT snapshot sid=${snapshot.sid} seq=${snapshot.seq} '
      'phase=${snapshot.phase} rounds=${snapshot.rounds.length} '
      'pending=${snapshot.pendingQueue.length}',
    );
    if (snapshot.sid != sid || snapshot.phase.isEmpty) {
      stderr.writeln('FAIL 快照会话定址或相位不合法');
      exitCode = 1;
      return;
    }
    exitCode = 0;
  } on BridgeErrorException catch (error) {
    // 宿主明确拒绝：不是链路问题，是配对 / 权限 / 会话不存在
    stdout.writeln('RESULT rejected $error');
    exitCode = 2;
  } on FrameFormatException catch (error) {
    // 契约违规：手机端解析与宿主下发的字段形状不一致
    stdout.writeln('RESULT contract_violation $error');
    exitCode = 3;
  } on TlsException catch (error) {
    stdout.writeln('RESULT tls_error $error');
    exitCode = 4;
  } on SocketException catch (error) {
    stdout.writeln('RESULT connect_error $error');
    exitCode = 4;
  } on TimeoutException catch (error) {
    stdout.writeln('RESULT timeout $error');
    exitCode = 5;
  } on Object catch (error) {
    stdout.writeln('RESULT unexpected $error');
    exitCode = 1;
  } finally {
    await client.close();
  }
}
