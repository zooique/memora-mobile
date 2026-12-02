/// 配对档案持久化测试 —— 多 PC 档案在本地的**真源**。
///
/// 用系统临时目录（不碰用户 APPDATA），验证七件事：
///   ① 往返无损：PEM / pin / 指纹 / 地址 / 备注名全部原样读回；
///   ② 坏 JSON 与「没有档案」同处理（不抛错）；
///   ③ clear 幂等且清空后为空集；
///   ④ App 生成的连接串能被档案层直接消费（解析层与持久层不脱节）；
///   ⑤ 旧单档案文件（`profile.json`）自动迁移为 `profiles.json`（写成才删旧）；
///   ⑥ 多档案共存：不同指纹各占一条，激活标记与删除回退可持久；
///   ⑦ 备注名（label）随档案往返，同身份再导入不冲掉旧名。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  /// 一条最小合法 v2 连接串（PEM 含换行，验证 base64url 往返）。
  ///
  /// @param cfp 客户端证书指纹（不同值 = 不同身份 = 档案列表里的另一台 PC）
  /// @param host PC 地址（区分不同机器的端点）
  String buildLink({String cfp = 'A', String host = '192.168.1.9'}) {
    String enc(String text) =>
        base64Url.encode(utf8.encode(text)).replaceAll('=', '');
    final String key = enc(
      '-----BEGIN PRIVATE KEY-----\nAAECAwQ=\n-----END PRIVATE KEY-----\n',
    );
    final String cert = enc(
      '-----BEGIN CERTIFICATE-----\nBQYHCAk=\n-----END CERTIFICATE-----\n',
    );
    return 'memora-pair://v2?h=$host&p=41234&pin=-_--7wECAwQ&c=123456'
        '&fp=ABCD-1234&ck=$key&cc=$cert&cfp=${cfp * 64}';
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

    test('saveFromLink → loadSet 往返无损', () async {
      final PairingLink link = PairingLink.parse(buildLink());
      final PairingProfile saved = await store.saveFromLink(
        link,
        deviceName: '测试机',
      );

      expect(saved.endpoint, '192.168.1.9:41234');
      expect(saved.phoneFp, link.clientFingerprint);

      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles, hasLength(1));
      expect(set.activeFp, link.clientFingerprint);
      final PairingProfile loaded = set.active!;
      expect(loaded.host, link.host);
      expect(loaded.port, link.port);
      expect(loaded.serverCertDerBase64, link.serverCertDerBase64);
      expect(loaded.phoneFp, link.clientFingerprint);
      expect(loaded.clientCertPem, link.clientCertPem);
      expect(loaded.clientKeyPem, link.clientKeyPem);
    });

    test('坏 JSON 与没有档案同处理（空集，不抛错）', () async {
      await File(
        '${directory.path}${Platform.pathSeparator}'
        '${FilePairingProfileStore.profilesFileName}',
      ).writeAsString('{not-json');
      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles, isEmpty);
      expect(set.activeFp, isNull);
    });

    test('clear 幂等：重复调用不抛，清空后为空集', () async {
      await store.saveFromLink(
        PairingLink.parse(buildLink()),
        deviceName: '测试机',
      );
      await store.clear();
      await store.clear();
      expect((await store.loadSet()).profiles, isEmpty);
    });

    test('档案缺私钥字段 = 该条被跳过（fail-closed，不猜默认值）', () async {
      final PairingLink link = PairingLink.parse(buildLink());
      final PairingProfile full = await store.saveFromLink(
        link,
        deviceName: '测试机',
      );
      final Map<String, Object?> broken = full.toJson()
        ..remove('clientKeyPem');
      await File(
        '${directory.path}${Platform.pathSeparator}'
        '${FilePairingProfileStore.profilesFileName}',
      ).writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'activeFp': full.phoneFp,
          'profiles': <Object?>[broken],
        }),
      );
      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles, isEmpty);
      expect(set.activeFp, isNull); // 悬空激活被兜底成 null（条目列表已空）
    });

    test('附加候选端点往返无损；条目缺该键按空列表兼容', () async {
      final PairingLink link = PairingLink.parse(
        '${buildLink()}&hp=${Uri.encodeQueryComponent('10.0.0.5:41234,home.example.com:5890')}',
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

      final PairingProfileSet set = await store.loadSet();
      expect(
        set.active!.endpoints.map((PairingEndpoint e) => e.text).toList(),
        <String>[
          '192.168.1.9:41234',
          '10.0.0.5:41234',
          'home.example.com:5890',
        ],
      );

      // 条目缺 extraEndpoints 键：仍能加载（零迁移）
      final Map<String, Object?> legacy = set.active!.toJson()
        ..remove('extraEndpoints');
      await File(
        '${directory.path}${Platform.pathSeparator}'
        '${FilePairingProfileStore.profilesFileName}',
      ).writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'activeFp': set.activeFp,
          'profiles': <Object?>[legacy],
        }),
      );
      final PairingProfileSet migrated = await store.loadSet();
      expect(migrated.active, isNotNull);
      expect(migrated.active!.extraEndpoints, isEmpty);
      expect(migrated.active!.endpoint, '192.168.1.9:41234');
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
      // 材料原样：换首选不等于换身份
      expect(promoted.serverCertDerBase64, saved.serverCertDerBase64);
      expect(promoted.clientKeyPem, saved.clientKeyPem);
      expect(promoted.phoneFp, saved.phoneFp);

      await store.save(promoted);
      final PairingProfileSet reloaded = await store.loadSet();
      expect(reloaded.active!.endpoint, '10.0.0.5:41234');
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

    test('旧单档案 profile.json 自动迁移：单条列表 + 激活 + 旧文件删除', () async {
      // 模拟旧版落盘：新结构不存在、只有旧结构文件，逼出迁移路径
      final PairingProfileSet before = await store.loadSet();
      expect(before.profiles, isEmpty);
      final PairingProfile saved = await store.saveFromLink(
        PairingLink.parse(buildLink()),
        deviceName: '测试机',
      );
      final File legacyFile = File(
        '${directory.path}${Platform.pathSeparator}'
        '${FilePairingProfileStore.legacyProfileFileName}',
      );
      final File newFile = File(
        '${directory.path}${Platform.pathSeparator}'
        '${FilePairingProfileStore.profilesFileName}',
      );
      await legacyFile.writeAsString(jsonEncode(saved.toJson()));
      await newFile.delete(); // 让新结构不存在，逼出迁移路径

      final PairingProfileSet migrated = await store.loadSet();
      expect(migrated.profiles, hasLength(1));
      expect(migrated.activeFp, saved.phoneFp);
      expect(migrated.active!.endpoint, saved.endpoint);
      // 迁移写成功才删旧文件：旧文件应已消失，新文件应已生成
      expect(await legacyFile.exists(), isFalse);
      expect(await newFile.exists(), isTrue);
    });

    test('多档案共存：不同指纹各占一条，后导入者为激活', () async {
      await store.saveFromLink(
        PairingLink.parse(buildLink(cfp: 'A', host: '192.168.1.9')),
        deviceName: '手机',
        label: '家里 PC',
      );
      await store.saveFromLink(
        PairingLink.parse(buildLink(cfp: 'B', host: '10.0.0.5')),
        deviceName: '手机',
        label: '公司 PC',
      );

      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles, hasLength(2));
      expect(set.profiles[0].label, '家里 PC');
      expect(set.profiles[1].label, '公司 PC');
      expect(set.activeFp, 'B' * 64);
      expect(set.active!.host, '10.0.0.5');
    });

    test('同身份再导入：材料刷新且空 label 不冲掉旧备注名', () async {
      final String raw = buildLink(cfp: 'A');
      await store.saveFromLink(
        PairingLink.parse(raw),
        deviceName: '手机',
        label: '家里 PC',
      );
      final PairingProfile again = await store.saveFromLink(
        PairingLink.parse(raw),
        deviceName: '手机2',
      );
      expect(again.label, '家里 PC'); // 返回值与落盘一致
      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles, hasLength(1)); // 同指纹不新增条目
      expect(set.active!.label, '家里 PC');
      expect(set.active!.deviceName, '手机2'); // 材料按新导入刷新
    });

    test('remove：删激活落回首条，删非激活不影响激活', () async {
      await store.saveFromLink(
        PairingLink.parse(buildLink(cfp: 'A')),
        deviceName: '手机',
      );
      await store.saveFromLink(
        PairingLink.parse(buildLink(cfp: 'B')),
        deviceName: '手机',
      );
      // 删激活（B）→ 激活落到 A
      await store.remove('B' * 64);
      PairingProfileSet set = await store.loadSet();
      expect(set.profiles, hasLength(1));
      expect(set.activeFp, 'A' * 64);

      // 幂等：再删不存在的指纹不抛、状态不变
      await store.remove('B' * 64);
      set = await store.loadSet();
      expect(set.profiles, hasLength(1));
      expect(set.activeFp, 'A' * 64);
    });

    test('setActive 持久化激活切换；指纹不存在静默忽略', () async {
      await store.saveFromLink(
        PairingLink.parse(buildLink(cfp: 'A')),
        deviceName: '手机',
      );
      await store.saveFromLink(
        PairingLink.parse(buildLink(cfp: 'B')),
        deviceName: '手机',
      );
      await store.setActive('A' * 64);
      expect((await store.loadSet()).activeFp, 'A' * 64);

      await store.setActive('Z' * 64); // 不存在：不写成悬空
      expect((await store.loadSet()).activeFp, 'A' * 64);
    });

    test('迟到写：save 一条已删除的档案不复活条目', () async {
      final PairingProfile saved = await store.saveFromLink(
        PairingLink.parse(buildLink(cfp: 'A')),
        deviceName: '手机',
      );
      await store.remove(saved.phoneFp);
      await store.save(saved); // 迟到的端点提升回写
      expect((await store.loadSet()).profiles, isEmpty);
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
