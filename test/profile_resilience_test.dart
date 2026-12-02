/// 档案健壮性测试：原子写、坏档回退旧档、启动自动重连的一次性重试。
///
/// 对应真机反馈「关闭 App 后怎么都连不上」的三条放大器：
///   - 写盘非原子 → 进程被杀可留下截断 JSON；
///   - 坏档直接返回空集 → 用户无感知丢档（表现为「未导入」）；
///   - 冷启动网络未就绪 → 首次必败且无自动重试。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';

/// 一条最小合法 v2 连接串（身份材料只要求形如 PEM 的文本）。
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

/// 旧单档案 JSON（迁移与坏档回退的输入）。
Map<String, Object?> legacyJson() => <String, Object?>{
  'host': '192.168.1.9',
  'port': 41234,
  'serverCertDerBase64': 'AAAA',
  'phoneFp': 'ABCD1234',
  'deviceName': 'legacy-phone',
  'clientCertPem':
      '-----BEGIN CERTIFICATE-----\nX\n-----END CERTIFICATE-----\n',
  'clientKeyPem': '-----BEGIN PRIVATE KEY-----\nY\n-----END PRIVATE KEY-----\n',
  'pairedAt': 1,
};

void main() {
  late Directory dir;
  late FilePairingProfileStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('memora-resilience-');
    store = FilePairingProfileStore(dir);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  File legacyFile() => File('${dir.path}${Platform.pathSeparator}profile.json');
  File profilesFile() =>
      File('${dir.path}${Platform.pathSeparator}profiles.json');
  File tempFile() =>
      File('${dir.path}${Platform.pathSeparator}profiles.json.tmp');

  group('原子写', () {
    test('saveFromLink 后不留 .tmp，且档案完整可读回', () async {
      await store.saveFromLink(
        PairingLink.parse(buildLink()),
        deviceName: 'phone',
      );
      expect(await tempFile().exists(), isFalse);
      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles, hasLength(1));
      expect(set.profiles.single.deviceName, 'phone');
    });
  });

  group('坏档回退', () {
    test('profiles.json 截断 + 存在旧档 → 用旧档恢复并修复主文件', () async {
      await legacyFile().writeAsString(jsonEncode(legacyJson()));
      await profilesFile().writeAsString('{"version":1,"profiles":[');
      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles.single.deviceName, 'legacy-phone');
      // 自愈：主文件已被迁移重写，旧档已删，再次读取仍正常
      expect(await profilesFile().exists(), isTrue);
      expect(await legacyFile().exists(), isFalse);
      final PairingProfileSet again = await store.loadSet();
      expect(again.profiles.single.deviceName, 'legacy-phone');
    });

    test('profiles.json 结构不认识 + 存在旧档 → 同样回退恢复', () async {
      await legacyFile().writeAsString(jsonEncode(legacyJson()));
      await profilesFile().writeAsString(
        jsonEncode(<String, Object?>{'version': 99, 'profiles': <Object?>[]}),
      );
      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles.single.deviceName, 'legacy-phone');
    });

    test('坏档且无旧档 → 空集（降级，不抛错拖死启动）', () async {
      await profilesFile().writeAsString('{bad json');
      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles, isEmpty);
    });
  });

  group('启动自动重连重试', () {
    test('首次失败 → 延迟重试一次 → 成功', () async {
      await store.saveFromLink(
        PairingLink.parse(buildLink()),
        deviceName: 'phone',
      );
      int attempts = 0;
      final BridgeConnectionController controller = BridgeConnectionController(
        store: store,
        autoRetryDelay: const Duration(milliseconds: 20),
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              attempts += 1;
              return _Bridge(failOpen: attempts == 1);
            },
      );
      addTearDown(controller.dispose);

      await controller.loadSaved(autoConnect: true);
      expect(controller.status, BridgeConnectionStatus.failed);
      expect(attempts, 1);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(attempts, 2);
      expect(controller.status, BridgeConnectionStatus.connected);
    });

    test('dispose 会取消待触发的重试（不留后台动作）', () async {
      await store.saveFromLink(
        PairingLink.parse(buildLink()),
        deviceName: 'phone',
      );
      int attempts = 0;
      final BridgeConnectionController controller = BridgeConnectionController(
        store: store,
        autoRetryDelay: const Duration(milliseconds: 50),
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              attempts += 1;
              return _Bridge(failOpen: true);
            },
      );

      await controller.loadSaved(autoConnect: true);
      expect(attempts, 1);
      controller.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      // dispose 后定时器被取消，不会发起第二次连接
      expect(attempts, 1);
    });

    test('awaitingFirstPairing：首配成功后为 false，失败后仍为 true', () async {
      final BridgeConnectionController okController =
          BridgeConnectionController(
            store: store,
            sessionFactory:
                ({
                  required String host,
                  required int port,
                  required PairingProfile profile,
                  required String? passcode,
                }) => _Bridge(failOpen: false),
          );
      addTearDown(okController.dispose);
      await okController.importLinkAndConnect(buildLink());
      expect(okController.status, BridgeConnectionStatus.connected);
      expect(okController.awaitingFirstPairing, isFalse);

      final BridgeConnectionController failController =
          BridgeConnectionController(
            store: store,
            sessionFactory:
                ({
                  required String host,
                  required int port,
                  required PairingProfile profile,
                  required String? passcode,
                }) => _Bridge(failOpen: true),
          );
      addTearDown(failController.dispose);
      await failController.importLinkAndConnect(buildLink());
      expect(failController.status, BridgeConnectionStatus.failed);
      // 首配失败后口令保留（重连要用同一条串重试），UI 应继续提示「在 PC 点允许」
      expect(failController.awaitingFirstPairing, isTrue);
    });

    test('未连接时提交回答不静默：写全局提示', () async {
      final BridgeConnectionController controller = BridgeConnectionController(
        store: store,
      );
      addTearDown(controller.dispose);
      await controller.loadSaved();
      final bool ok = await controller.answerQuestion(<String>['x']);
      expect(ok, isFalse);
      expect(controller.notice, isNotNull);
    });
  });
}

/// 假桥：open 可失败一次；其余只满足成功建连的最小面。
final class _Bridge implements RemoteBridge {
  _Bridge({required this.failOpen});

  /// true = open 抛 SocketException（模拟冷启动时网络未就绪）。
  final bool failOpen;

  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

  @override
  Stream<WireFrame> get frames => _frames.stream;

  @override
  Future<HelloOkFrame> open({
    Duration? connectTimeout,
    Duration? helloTimeout,
  }) async {
    if (failOpen) throw const SocketException('network not ready');
    return const HelloOkFrame(
      serverTime: 0,
      pcId: 'test-pc',
      caps: <String>[],
      maxFrame: 1048576,
      credit: 0,
      assistantSid: null,
    );
  }

  @override
  Future<SessionListOkFrame> requestSessionList({Duration? timeout}) async {
    return const SessionListOkFrame(
      sessions: <SessionSummary>[],
      archivedIds: <String>[],
      assistantSid: null,
    );
  }

  @override
  Future<void> close() async {
    if (!_frames.isClosed) await _frames.close();
  }

  @override
  Future<SnapshotFrame> subscribe(String sid) => throw UnimplementedError();

  @override
  Future<SessionCreatedFrame> createSession({String? title, String? role}) =>
      throw UnimplementedError();

  @override
  Future<RoleListOkFrame> requestRoleList() => throw UnimplementedError();

  @override
  Future<FsRootsFrame> requestFsRoots() => throw UnimplementedError();

  @override
  Future<FsDirFrame> requestFsList({required int root, required String path}) =>
      throw UnimplementedError();

  @override
  Future<FsFileFrame> requestFsRead({
    required int root,
    required String path,
  }) => throw UnimplementedError();

  @override
  Future<Uint8List> requestBlob({required String ref, String? mime}) =>
      throw UnimplementedError();

  @override
  void sendRaw(String jsonText) => throw UnimplementedError();
}
