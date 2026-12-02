/// 多档案（多 PC）切换 / 删除 / 改名的**编排**测试（用假连接，不起真 socket）。
///
/// 覆盖四件事：
///   ① 不同身份的连接串各存一条，后导入者成为激活档案；
///   ② 切换丢弃未完成配对的口令——不把 B 宿主的口令带给 A 宿主
///      （排雷点：口令只有一条内存槽，归属必须随档案走）；
///   ③ 删除当前档案：断开、激活落回首条剩余、不自动重连；
///   ④ 改备注名只动 label，身份材料与激活标记原样。
///
/// 为什么用真 FilePairingProfileStore：激活标记 / 删除回退的语义在存储层，
/// 内存桩测不出「activeFp 落盘后读回不一致」这类撕裂。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';

void main() {
  /// 一条最小合法 v2 连接串（不同 cfp = 不同身份 = 档案列表里的另一台 PC）。
  String buildLink({required String cfp, required String host}) {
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

  const String fpA = 'A';
  const String fpB = 'B';
  final String rawA = buildLink(cfp: fpA, host: '192.168.1.9');
  final String rawB = buildLink(cfp: fpB, host: '10.0.0.5');

  group('多档案控制器', () {
    late Directory directory;
    late FilePairingProfileStore store;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('memora-multi-');
      store = FilePairingProfileStore(directory);
    });

    tearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    /// 造控制器并记录每次建连的 (host, passcode)。
    ///
    /// @param failAll true = 所有连接失败（保留 pending 口令，测口令归属用）
    ({
      BridgeConnectionController controller,
      List<({String host, String? passcode})> calls,
    })
    makeController({bool failAll = false}) {
      final List<({String host, String? passcode})> calls =
          <({String host, String? passcode})>[];
      final BridgeConnectionController controller = BridgeConnectionController(
        store: store,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              calls.add((host: host, passcode: passcode));
              return _StubBridge(
                failWith: failAll ? const SocketException('不通') : null,
              );
            },
      );
      return (controller: controller, calls: calls);
    }

    test('不同身份各存一条：后导入者为激活，列表可见两台 PC', () async {
      final ({
        BridgeConnectionController controller,
        List<({String host, String? passcode})> calls,
      })
      made = makeController();
      final BridgeConnectionController controller = made.controller;

      await controller.importLinkAndConnect(rawA, label: '家里 PC');
      await controller.importLinkAndConnect(rawB, label: '公司 PC');

      expect(controller.profiles, hasLength(2));
      expect(controller.profiles[0].label, '家里 PC');
      expect(controller.profiles[1].label, '公司 PC');
      expect(controller.profile!.host, '10.0.0.5');
      // 首次配对（两条都带各自口令）：落盘后激活 = 最后导入的 B
      expect((await store.loadSet()).activeFp, '${fpB * 64}');
      // 首连成功即清口令：两次建连都带了各自的 passcode
      expect(made.calls[0].passcode, isNotNull);
      expect(made.calls[1].passcode, isNotNull);
    });

    test('切换丢弃未完成配对的口令：不把 B 的口令带给 A 的宿主', () async {
      final ({
        BridgeConnectionController controller,
        List<({String host, String? passcode})> calls,
      })
      made = makeController(failAll: true);
      final BridgeConnectionController controller = made.controller;

      // 两条都连失败：pending 口令保留（成功才会被清）
      await controller.importLinkAndConnect(rawA);
      await controller.importLinkAndConnect(rawB);
      expect(controller.status, BridgeConnectionStatus.failed);

      made.calls.clear();
      await controller.switchProfile('${fpA * 64}');

      expect(made.calls, hasLength(1));
      expect(made.calls.single.host, '192.168.1.9');
      // 排雷判据：B 的口令绝不跟着切换流向 A 的宿主
      expect(made.calls.single.passcode, isNull);
      // 切换后的连接结果如实上屏（这里 A 也不通）
      expect(controller.status, BridgeConnectionStatus.failed);
      // 激活标记随切换落盘
      expect((await store.loadSet()).activeFp, '${fpA * 64}');
      expect(controller.profile!.host, '192.168.1.9');
    });

    test('切换到已是当前档案 = 重连（点了当前项不静默）', () async {
      final ({
        BridgeConnectionController controller,
        List<({String host, String? passcode})> calls,
      })
      made = makeController();
      final BridgeConnectionController controller = made.controller;
      await controller.importLinkAndConnect(rawA);

      made.calls.clear();
      await controller.switchProfile('${fpA * 64}');

      expect(made.calls, hasLength(1));
      expect(made.calls.single.host, '192.168.1.9');
      expect(controller.status, BridgeConnectionStatus.connected);
    });

    test('切换到不存在的档案：如实报错，不改当前连接', () async {
      final ({
        BridgeConnectionController controller,
        List<({String host, String? passcode})> calls,
      })
      made = makeController();
      final BridgeConnectionController controller = made.controller;
      await controller.importLinkAndConnect(rawA);

      await controller.switchProfile('${'Z' * 64}');

      expect(controller.status, BridgeConnectionStatus.failed);
      expect(controller.error, contains('不存在'));
      expect(controller.profile!.host, '192.168.1.9');
    });

    test('删除当前档案：断开、激活落回首条、不自动重连', () async {
      final ({
        BridgeConnectionController controller,
        List<({String host, String? passcode})> calls,
      })
      made = makeController();
      final BridgeConnectionController controller = made.controller;
      await controller.importLinkAndConnect(rawA);
      await controller.importLinkAndConnect(rawB);
      expect(controller.status, BridgeConnectionStatus.connected);

      await controller.removeProfile('${fpB * 64}');

      expect(controller.profiles, hasLength(1));
      expect(controller.profile!.phoneFp, '${fpA * 64}');
      // 删除是显式动作：不静默把失败错误突然上屏，如实显示未连接
      expect(controller.status, BridgeConnectionStatus.idle);
      final PairingProfileSet set = await store.loadSet();
      expect(set.profiles, hasLength(1));
      expect(set.activeFp, '${fpA * 64}');
    });

    test('forgetProfile = 删除当前档案（多档案语义下的单条删除）', () async {
      final ({
        BridgeConnectionController controller,
        List<({String host, String? passcode})> calls,
      })
      made = makeController();
      final BridgeConnectionController controller = made.controller;
      await controller.importLinkAndConnect(rawA);
      await controller.importLinkAndConnect(rawB);

      await controller.forgetProfile();

      expect(controller.profiles, hasLength(1));
      expect(controller.profile!.phoneFp, '${fpA * 64}');
      expect((await store.loadSet()).profiles, hasLength(1));
    });

    test('改备注名：只动 label，身份材料与激活原样', () async {
      final ({
        BridgeConnectionController controller,
        List<({String host, String? passcode})> calls,
      })
      made = makeController();
      final BridgeConnectionController controller = made.controller;
      await controller.importLinkAndConnect(rawA, label: '家里 PC');
      final String fp = controller.profile!.phoneFp;
      final String keyBefore = controller.profile!.clientKeyPem;

      await controller.renameProfile(fp, '书房 PC');

      expect(controller.profile!.label, '书房 PC');
      expect(controller.profile!.clientKeyPem, keyBefore); // 材料不动
      expect((await store.loadSet()).profiles.single.label, '书房 PC');
      expect((await store.loadSet()).activeFp, fp);
    });
  });
}

/// 假桥：open 按构造参数成功 / 失败，其余能力不参与本测试。
final class _StubBridge implements RemoteBridge {
  /// 构造。
  ///
  /// @param failWith open 时抛出的异常；null = 握手成功
  _StubBridge({this.failWith});

  /// open 要抛的异常（null = 成功）。
  final Object? failWith;

  /// 下行帧流（本测试只用其存在性，不注入帧）。
  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

  @override
  Stream<WireFrame> get frames => _frames.stream;

  @override
  Future<HelloOkFrame> open({
    Duration? connectTimeout,
    Duration? helloTimeout,
  }) async {
    final Object? failure = failWith;
    if (failure != null) throw failure;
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
  Future<SessionCreatedFrame> createSession({String? title, String? role}) {
    throw UnimplementedError();
  }

  @override
  Future<RoleListOkFrame> requestRoleList() {
    throw UnimplementedError();
  }

  @override
  Future<FsRootsFrame> requestFsRoots() {
    throw UnimplementedError();
  }

  @override
  Future<FsDirFrame> requestFsList({required int root, required String path}) {
    throw UnimplementedError();
  }

  @override
  Future<FsFileFrame> requestFsRead({required int root, required String path}) {
    throw UnimplementedError();
  }

  @override
  Future<Uint8List> requestBlob({required String ref, String? mime}) {
    throw UnimplementedError();
  }

  @override
  Future<SnapshotFrame> subscribe(String sid) {
    throw UnimplementedError();
  }

  @override
  void sendRaw(String jsonText) {
    throw UnimplementedError();
  }
}
