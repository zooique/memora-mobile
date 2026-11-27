/// mTLS 冒烟：用仓库内 [PinnedTlsClient] 跑三用例。
///
/// 用例：
///   ok              —— 出示客户端证书 + 正确的服务端 DER 固定 ⇒ 期望 HTTP 200；
///   wrong-pin       —— 故意写错固定值 ⇒ 期望握手被拒（证明固定真的能拦，不是只记录）；
///   no-client-cert  —— 不出示客户端证书 ⇒ 期望服务端拒绝（证明 mTLS 是强制的）。
///
/// 负向用例的判据是**具体 TLS 错误码**，不是「catch 到任意异常」。
/// 否则端口不通、证书文件损坏、DNS 失败等任何握手失败都会让负向用例假绿——
/// 那样「固定真的能拦 / mTLS 真的强制」这两条断言等于没有（2026-11-27 审查补）。
/// 只断言错误码前缀：BoringSSL 的 `file:line` 随 SDK 版本漂移，全串比对会假红。
///
/// 用法（仓库根）：
///   dart run tool/mtls_smoke.dart <port> <server-der.b64> <ok|wrong-pin|no-client-cert> [certsDir]
library;

import 'dart:convert';
import 'dart:io';

import 'package:memora_mobile/memora_mobile.dart';

import 'mtls_cases.dart';

Future<void> main(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln(
      'usage: dart run tool/mtls_smoke.dart <port> <server-der.b64> '
      '<ok|wrong-pin|no-client-cert> [certsDir]',
    );
    exitCode = 64;
    return;
  }
  final port = int.tryParse(args[0]);
  if (port == null) {
    stderr.writeln('port 必须是整数');
    exitCode = 64;
    return;
  }
  final pinFile = File(args[1]);
  if (!pinFile.existsSync()) {
    stderr.writeln('找不到 ${args[1]}；先运行 node tool/dev/gen_certs.mjs');
    exitCode = 66;
    return;
  }
  final mode = args[2];
  if (mode != 'ok' && !expectedErrorCodes.containsKey(mode)) {
    stderr.writeln('未知用例: $mode（期望 ok / wrong-pin / no-client-cert）');
    exitCode = 64;
    return;
  }
  final certsDir = args.length > 3 ? args[3] : 'tool/dev/certs';
  final pin = pinFile.readAsStringSync().trim();
  // 用例 wrong-pin：翻转固定值首字节，保证「一定不匹配」
  final effectivePin = mode == 'wrong-pin' ? _flipPin(pin) : pin;

  final client = PinnedTlsClient(
    expectedServerCertificateDerBase64: effectivePin,
    clientCertificateChainPath:
        mode == 'no-client-cert' ? null : '$certsDir/client-cert.pem',
    clientPrivateKeyPath:
        mode == 'no-client-cert' ? null : '$certsDir/client-key.pem',
  );

  try {
    final response = await client.get(Uri.parse('https://127.0.0.1:$port/'));
    stdout.writeln('RESULT status=${response.statusCode} body=${response.body}');
    // 负向用例若握手成功（固定失效 / 强制失效）= 红，不能因为「跑通了」算过。
    exitCode = mode == 'ok' && response.statusCode == 200 ? 0 : 1;
  } catch (error) {
    final text = '$error';
    stdout.writeln('RESULT error=$text');
    if (mode == 'ok') {
      exitCode = 1;
      return;
    }
    // 负向用例：必须命中期望错误码前缀；其它原因失败一律红。
    final expected = expectedErrorCodes[mode]!;
    if (text.contains(expected)) {
      exitCode = 0;
    } else {
      stderr.writeln('FAIL $mode 期望错误码含 "$expected"，实际: $text');
      exitCode = 1;
    }
  }
}

/// 翻转 base64 里第一个字节的一个比特，得到一个确定不匹配的值。
String _flipPin(String pin) {
  final bytes = base64Decode(pin);
  if (bytes.isEmpty) {
    throw const FormatException('DER 固定值为空');
  }
  bytes[0] = bytes[0] ^ 0x01;
  return base64Encode(bytes);
}
