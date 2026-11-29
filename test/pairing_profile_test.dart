/// 配对档案持久化测试 —— 一次授权后重启仍能重连的**本地真源**。
///
/// 用系统临时目录（不碰用户 APPDATA），验证四件事：
///   ① 往返无损：PEM / pin / 指纹 / 地址全部原样读回；
///   ② 坏 JSON 与「没有档案」同处理（不抛错）；
///   ③ clear 幂等且清空后 load 为 null；
///   ④ App 生成的连接串能被档案层直接消费（解析层与持久层不脱节）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  /// 一条最小合法 v2 连接串（PEM 含换行，验证 base64url 往返）。
  String buildLink() {
    String enc(String text) =>
        base64Url.encode(utf8.encode(text)).replaceAll('=', '');
    final String key = enc(
      '-----BEGIN PRIVATE KEY-----\nAAECAwQ=\n-----END PRIVATE KEY-----\n',
    );
    final String cert = enc(
      '-----BEGIN CERTIFICATE-----\nBQYHCAk=\n-----END CERTIFICATE-----\n',
    );
    return 'memora-pair://v2?h=192.168.1.9&p=41234&pin=-_--7wECAwQ&c=123456'
        '&fp=ABCD-1234&ck=$key&cc=$cert&cfp=${'A' * 64}';
  }

  group('FilePairingProfileStore', () {
    late Directory directory;
    late FilePairingProfileStore store;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('memora-profile-');
      store = FilePairingProfileStore(directory);
    });

    tearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    test('saveFromLink → load 往返无损', () async {
      final PairingLink link = PairingLink.parse(buildLink());
      final PairingProfile saved = await store.saveFromLink(
        link,
        deviceName: '测试机',
      );

      expect(saved.endpoint, '192.168.1.9:41234');
      expect(saved.phoneFp, link.clientFingerprint);

      final PairingProfile? loaded = await store.load();
      expect(loaded, isNotNull);
      expect(loaded!.host, link.host);
      expect(loaded.port, link.port);
      expect(loaded.serverCertDerBase64, link.serverCertDerBase64);
      expect(loaded.phoneFp, link.clientFingerprint);
      expect(loaded.clientCertPem, link.clientCertPem);
      expect(loaded.clientKeyPem, link.clientKeyPem);
    });

    test('坏 JSON 与没有档案同处理（null，不抛错）', () async {
      await File(
        '${directory.path}${Platform.pathSeparator}profile.json',
      ).writeAsString('{not-json');
      expect(await store.load(), isNull);
    });

    test('clear 幂等：重复调用不抛，清空后 load 为 null', () async {
      await store.saveFromLink(
        PairingLink.parse(buildLink()),
        deviceName: '测试机',
      );
      await store.clear();
      await store.clear();
      expect(await store.load(), isNull);
    });

    test('档案缺私钥字段 = 不可用（fail-closed，不猜默认值）', () async {
      final PairingLink link = PairingLink.parse(buildLink());
      final PairingProfile full = await store.saveFromLink(
        link,
        deviceName: '测试机',
      );
      final Map<String, Object?> json = full.toJson()..remove('clientKeyPem');
      await File(
        '${directory.path}${Platform.pathSeparator}profile.json',
      ).writeAsString(jsonEncode(json));
      expect(await store.load(), isNull);
    });

    test('附加候选端点往返无损；旧档案（无该键）按空列表兼容', () async {
      final String base = buildLink();
      final PairingLink link = PairingLink.parse(
        '$base&hp=${Uri.encodeQueryComponent('10.0.0.5:41234,home.example.com:5890')}',
      );
      final PairingProfile saved = await store.saveFromLink(
        link,
        deviceName: '测试机',
      );
      expect(
        saved.endpoints.map((PairingEndpoint e) => e.text).toList(),
        <String>[
          '192.168.1.9:41234',
          '10.0.0.5:41234',
          'home.example.com:5890',
        ],
      );

      final PairingProfile? loaded = await store.load();
      expect(loaded, isNotNull);
      expect(
        loaded!.endpoints.map((PairingEndpoint e) => e.text).toList(),
        <String>[
          '192.168.1.9:41234',
          '10.0.0.5:41234',
          'home.example.com:5890',
        ],
      );

      // 旧档案：把 extraEndpoints 键删掉后仍能加载（零迁移）
      final Map<String, Object?> legacy = loaded.toJson()
        ..remove('extraEndpoints');
      await File(
        '${directory.path}${Platform.pathSeparator}profile.json',
      ).writeAsString(jsonEncode(legacy));
      final PairingProfile? migrated = await store.load();
      expect(migrated, isNotNull);
      expect(migrated!.extraEndpoints, isEmpty);
      expect(migrated.endpoint, '192.168.1.9:41234');
    });

    test('命中端点提升为首选：重排其余端点并落盘（材料不变）', () async {
      final PairingLink link = PairingLink.parse(
        '${buildLink()}&hp=${Uri.encodeQueryComponent('10.0.0.5:41234,home.example.com:5890')}',
      );
      final PairingProfile saved = await store.saveFromLink(
        link,
        deviceName: '测试机',
      );
      final PairingProfile promoted = saved.promotedTo(
        host: '10.0.0.5',
        port: 41234,
      );
      expect(promoted.endpoint, '10.0.0.5:41234');
      expect(
        promoted.endpoints.map((PairingEndpoint e) => e.text).toList(),
        <String>[
          '10.0.0.5:41234',
          '192.168.1.9:41234',
          'home.example.com:5890',
        ],
      );
      // 材料原样：换首选不等于换身份
      expect(promoted.serverCertDerBase64, saved.serverCertDerBase64);
      expect(promoted.clientKeyPem, saved.clientKeyPem);
      expect(promoted.phoneFp, saved.phoneFp);

      await store.save(promoted);
      final PairingProfile? reloaded = await store.load();
      expect(reloaded!.endpoint, '10.0.0.5:41234');
    });

    test('已是首选时提升为空操作（不产生无谓写盘）', () async {
      final PairingProfile saved = await store.saveFromLink(
        PairingLink.parse(buildLink()),
        deviceName: '测试机',
      );
      expect(
        identical(saved.promotedTo(host: saved.host, port: saved.port), saved),
        isTrue,
      );
    });
  });

  test('无持久化目录时如实返回 null（不落临时目录）', () {
    // 测试环境是 Windows 开发宿主：APPDATA 存在 ⇒ 能解析出目录；
    // 这里断言的是「返回 null 或一个绝对路径」，绝不返回相对路径 / 空路径。
    // 移动端由 main.dart 注入 path_provider 目录，故本函数在测试平台上同步返回。
    final Directory? resolved = resolveDefaultProfileDirectory();
    if (resolved != null) {
      expect(resolved.path, isNotEmpty);
      expect(resolved.isAbsolute, isTrue);
    }
  });
}
