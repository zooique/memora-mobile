/// 配对连接串解析测试 —— 样本唯一来源 = 主仓生成器镜像（禁止手写第二份样本）。
///
/// 样本路径 `test/fixtures/remote/pairing.link.json` 由主仓
/// `hosts/memora-vscode` 的 `npm run fixtures:gen` 产出并镜像；手改会导致主仓
/// `fixtures:check` 红。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  group('PairingLink.parse', () {
    test('主仓镜像样本：字段齐全，且 base64url 还原为标准 base64', () {
      final Map<String, Object?> fixture =
          jsonDecode(
                File(
                  'test/fixtures/remote/pairing.link.json',
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      final Map<String, Object?> input =
          fixture['input']! as Map<String, Object?>;
      final PairingLink link = PairingLink.parse(fixture['link']! as String);

      expect(link.host, input['address']);
      expect(link.port, input['port']);
      // 样本的 DER base64 含 `+` `/`：解出后必须与输入逐字相等（含 padding）
      expect(link.serverCertDerBase64, input['certDerBase64']);
      expect(link.passcode, input['code']);
      expect(link.shortFp, input['shortFp']);
      expect(link.expiresAt!.millisecondsSinceEpoch, input['expiresAt']);
      expect(link.isExpired, isFalse);
    });

    test('非法输入一律拒绝（fail-closed，不猜默认值）', () {
      expect(
        () => PairingLink.parse('https://example.com'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v2?h=1&p=1&pin=AA&c=1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v1?h=1&p=1&c=1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v1?h=1&p=0&pin=AA&c=1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v1?h=1&p=1&pin=A&c=1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v1?h=1&p=1&pin=AA&c=1&e=abc'),
        throwsFormatException,
      );
    });

    test('过期判定：带过去时刻 → true；不带有效期 → 不判过期', () {
      expect(
        PairingLink.parse(
          'memora-pair://v1?h=h&p=1&pin=AA&c=123&e=0',
        ).isExpired,
        isTrue,
      );
      expect(
        PairingLink.parse('memora-pair://v1?h=h&p=1&pin=AA&c=123').isExpired,
        isFalse,
      );
    });
  });
}
