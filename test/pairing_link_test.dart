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
    test('主仓镜像样本（v2）：字段齐全，base64url 还原无损', () {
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
      // v2 新增：客户端身份三件套必须无损还原（PEM 含换行）
      expect(link.clientKeyPem, input['clientKeyPem']);
      expect(link.clientCertPem, input['clientCertPem']);
      expect(link.clientFingerprint, input['clientFingerprint']);
      // 附加候选（hp）：与主仓镜像逐项一致，且主端点排在最前
      final List<Map<String, Object?>> expectedExtras =
          (input['extraEndpoints']! as List<Object?>)
              .cast<Map<String, Object?>>();
      expect(link.extraEndpoints.length, expectedExtras.length);
      for (int i = 0; i < expectedExtras.length; i++) {
        expect(link.extraEndpoints[i].host, expectedExtras[i]['host']);
        expect(link.extraEndpoints[i].port, expectedExtras[i]['port']);
      }
      expect(link.endpoints.first.host, link.host);
      expect(link.endpoints.first.port, link.port);
    });

    test('hp 附加候选：去重（含与主端点重复）、坏项整条拒绝', () {
      final String base = fixtureLink();
      final PairingLink link = PairingLink.parse(
        '$base&hp=${Uri.encodeQueryComponent('10.0.0.5:41234,10.0.0.5:41234,h:1,home.example.com:5890')}',
      );
      // 自身重复被去掉、与主端点重复（h:1）被去掉
      expect(
        link.extraEndpoints.map((PairingEndpoint e) => e.text).toList(),
        <String>['10.0.0.5:41234', 'home.example.com:5890'],
      );
      expect(
        () => PairingLink.parse(
          '$base&hp=${Uri.encodeQueryComponent('no-port')}',
        ),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse(
          '$base&hp=${Uri.encodeQueryComponent('10.0.0.5:0')}',
        ),
        throwsFormatException,
      );
    });

    test('非法输入一律拒绝（fail-closed，不猜默认值）', () {
      expect(
        () => PairingLink.parse('https://example.com'),
        throwsFormatException,
      );
      // v1 已废弃：没有客户端身份，无法做到「一次授权永久重连」
      expect(
        () => PairingLink.parse('memora-pair://v1?h=1&p=1&pin=AA&c=1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v2?h=1&p=1&c=1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v2?h=1&p=0&pin=AA&c=1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v2?h=1&p=1&pin=A&c=1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('memora-pair://v2?h=1&p=1&pin=AA&c=1&e=abc'),
        throwsFormatException,
      );
      // 缺客户端身份三件套中的任意一件都必须拒绝
      expect(
        () => PairingLink.parse('memora-pair://v2?h=1&p=1&pin=AA&c=1'),
        throwsFormatException,
      );
    });

    test('过期判定：带过去时刻 → true；不带有效期 → 不判过期', () {
      final String base = fixtureLink();
      expect(PairingLink.parse('$base&e=0').isExpired, isTrue);
      expect(PairingLink.parse(base).isExpired, isFalse);
    });
  });
}

/// 一条最小合法 v2 连接串（字段值只用 ASCII，避免手写样本与 fixture 混淆）。
String fixtureLink() {
  final String key = base64Url
      .encode(
        utf8.encode(
          '-----BEGIN PRIVATE KEY-----\nAA==\n-----END PRIVATE KEY-----\n',
        ),
      )
      .replaceAll('=', '');
  final String cert = base64Url
      .encode(
        utf8.encode(
          '-----BEGIN CERTIFICATE-----\nAA==\n-----END CERTIFICATE-----\n',
        ),
      )
      .replaceAll('=', '');
  final String fp = 'A' * 64;
  return 'memora-pair://v2?h=h&p=1&pin=AA&c=123&ck=$key&cc=$cert&cfp=$fp';
}
