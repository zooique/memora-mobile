/// 多端点回退的**编排**测试（用假连接，不起真 socket）。
///
/// 覆盖四件事：
///   ① 主端点网络失败 → 次端点成功，并把命中的端点提升为首选且落盘；
///   ② 证书身份不符（TLS 握手）→ 立即失败，**不换端点**（安全不变量优先于连通率）；
///   ③ 全失败 → 上屏文案列出所有已尝试地址；
///   ④ 总预算生效 → 前一个端点吃光预算后，不再发起下一个；
/// 另加两条运行期事实：
///   ⑤ 已连接后帧流报错（socket 静默断掉）→ 状态如实变「连接失败」；
///   ⑥ 回前台重连只在该动手时动手（已连接 / 连接中不重复发起）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/transport/remote_timeouts.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';

void main() {
  group('多端点回退', () {
    test('主端点 socket 失败 → 次端点成功并提升为首选（落盘）', () async {
      final _MemoryStore store = _MemoryStore();
      final List<String> attempts = <String>[];
      // 主端点网络不可达；次端点正常
      final _FakeBridge primary = _FakeBridge(
        failWith: const SocketException('主端点不通'),
      );
      final _FakeBridge secondary = _FakeBridge();
      final BridgeConnectionController controller = BridgeConnectionController(
        store: store,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              final String text = '$host:$port';
              attempts.add(text);
              return text == '192.168.1.9:41234' ? primary : secondary;
            },
      )..profile = _profileWithBackup();

      await controller.reconnect();

      expect(controller.status, BridgeConnectionStatus.connected);
      // 命中的次端点被提升为首选：档案顺序是唯一真源，不另存 lastGood
      expect(controller.profile!.endpoint, '10.0.0.5:41234');
      expect(attempts, <String>['192.168.1.9:41234', '10.0.0.5:41234']);
      expect(store.saved, isNotNull);
      expect(store.saved!.endpoint, '10.0.0.5:41234');
    });

    test('证书身份不符（TLS 握手失败）→ 立即失败，不换端点', () async {
      final List<String> attempts = <String>[];
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              attempts.add('$host:$port');
              return _FakeBridge(failWith: HandshakeException('服务端证书不匹配'));
            },
      )..profile = _profileWithBackup();

      await controller.reconnect();

      expect(controller.status, BridgeConnectionStatus.failed);
      // 只试了首选：换地址成功会掩盖「这个地址后面不是同一台 PC」
      expect(attempts, <String>['192.168.1.9:41234']);
      expect(controller.error, contains('证书校验失败'));
    });

    test('全部端点失败 → 文案列出所有已尝试地址', () async {
      final List<String> attempts = <String>[];
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              attempts.add('$host:$port');
              return _FakeBridge(failWith: const SocketException('不通'));
            },
      )..profile = _profileWithBackup();

      await controller.reconnect();

      expect(controller.status, BridgeConnectionStatus.failed);
      expect(attempts.length, 2);
      expect(controller.error, contains('192.168.1.9:41234'));
      expect(controller.error, contains('10.0.0.5:41234'));
      // 网络失败不把原因归到某一个地址（失败可能来自附加端点）
      expect(controller.error, contains('连不上 PC'));
    });

    test('总预算生效：前一个端点吃光预算后不再尝试下一个', () async {
      final List<String> attempts = <String>[];
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        // 总预算压到 30ms，首个端点故意花 80ms 才失败
        endpointTotalBudget: const Duration(milliseconds: 30),
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              attempts.add('$host:$port');
              return _FakeBridge(
                failWith: const SocketException('不通'),
                openDelay: const Duration(milliseconds: 80),
              );
            },
      )..profile = _profileWithBackup();

      await controller.reconnect();

      expect(controller.status, BridgeConnectionStatus.failed);
      // 预算已耗尽 ⇒ 第二个端点根本不该被拨
      expect(attempts, <String>['192.168.1.9:41234']);
    });

    test('首次配对：连接阶段 4s、批准阶段独立 2min，hello 超时不换端点', () async {
      final List<String> attempts = <String>[];
      final _FakeBridge bridge = _FakeBridge(
        failWith: HandshakeTimeoutException('批准超时'),
      );
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              attempts.add('$host:$port');
              return bridge;
            },
      );

      await controller.importLinkAndConnect(_pairingLinkWithBackup());

      // 已连上这台 PC、只是没等到批准：换端点只会再弹一次窗
      expect(attempts, <String>['192.168.1.9:41234']);
      // 建连仍受 4 秒约束，hello 等待用独立的批准时限
      expect(bridge.lastConnectTimeout, isNotNull);
      expect(
        bridge.lastConnectTimeout!,
        lessThanOrEqualTo(remoteConnectPhaseTimeout),
      );
      expect(bridge.lastHelloTimeout, remoteApprovalPhaseTimeout);
      expect(controller.status, BridgeConnectionStatus.failed);
      expect(controller.error, contains('等待配对批准'));
    });

    test('首配批准超时后「重新连接」用同一口令重试（不走无口令死路）', () async {
      // 首配失败后档案已落盘但不含口令：若重连走无口令 hello，宿主只能回 bad_passcode。
      // 口令在宿主登记成功前不会被消费，所以「重新连接」应当带同一条串里的口令。
      final List<String?> passcodes = <String?>[];
      final _FakeBridge timedOut = _FakeBridge(
        failWith: HandshakeTimeoutException('批准超时'),
      );
      final _FakeBridge ok = _FakeBridge();
      int calls = 0;
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              passcodes.add(passcode);
              final _FakeBridge bridge = calls == 0 ? timedOut : ok;
              calls += 1;
              return bridge;
            },
      );

      await controller.importLinkAndConnect(_pairingLinkWithBackup());
      expect(controller.status, BridgeConnectionStatus.failed);

      await controller.reconnect();
      expect(controller.status, BridgeConnectionStatus.connected);
      expect(passcodes, <String?>['123456', '123456']);
      // 重试仍走首次配对的批准时限（不是 4 秒连接时限）
      expect(ok.lastHelloTimeout, remoteApprovalPhaseTimeout);

      // 配对成功后口令已无用：再重连不再携带
      await controller.reconnect();
      expect(passcodes.last, isNull);
    });

    test('宿主明确拒绝口令（bad_passcode）→ 清掉待用口令，重连不再携带', () async {
      final List<String?> passcodes = <String?>[];
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              passcodes.add(passcode);
              return _FakeBridge(
                failWith: const BridgeErrorException(
                  phase: 'handshake',
                  code: 'bad_passcode',
                  message: null,
                ),
              );
            },
      );

      await controller.importLinkAndConnect(_pairingLinkWithBackup());
      expect(controller.status, BridgeConnectionStatus.failed);
      expect(controller.error, contains('配对码无效或已过期'));

      // 已被拒绝的口令重试没有意义：清掉后重连按「需重新导入」处理
      await controller.reconnect();
      expect(passcodes, <String?>['123456', null]);
    });
  });

  group('运行期连接事实', () {
    test('已连接后帧流报错 → 状态如实变失败（不永远显示已连接）', () async {
      final _FakeBridge bridge = _FakeBridge();
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) => bridge,
      )..profile = _profileWithBackup();

      await controller.reconnect();
      expect(controller.status, BridgeConnectionStatus.connected);

      // 模拟 socket 静默断开：BridgeClient 把错误送进帧流
      bridge.emitError(const SocketException('桥连接已关闭'));
      await Future<void>.delayed(Duration.zero);

      expect(controller.status, BridgeConnectionStatus.failed);
      expect(controller.error, isNotNull);
    });

    test('回到前台：已连接不重连，失败才重连', () async {
      final List<String> attempts = <String>[];
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) {
              attempts.add('$host:$port');
              return _FakeBridge();
            },
      )..profile = _profileWithBackup();

      controller.status = BridgeConnectionStatus.connected;
      await controller.reconnectIfNeededOnResume();
      expect(attempts, isEmpty);

      controller.status = BridgeConnectionStatus.failed;
      await controller.reconnectIfNeededOnResume();
      expect(attempts, isNotEmpty);
      expect(controller.status, BridgeConnectionStatus.connected);
    });
  });
}

/// 一条带一个附加端点的档案（首选 `192.168.1.9`，备用 `10.0.0.5`）。
PairingProfile _profileWithBackup() {
  return const PairingProfile(
    host: '192.168.1.9',
    port: 41234,
    serverCertDerBase64: 'AAA',
    phoneFp: 'AAAA',
    deviceName: '测试机',
    clientCertPem:
        '-----BEGIN CERTIFICATE-----\nAA\n-----END CERTIFICATE-----\n',
    clientKeyPem:
        '-----BEGIN PRIVATE KEY-----\nAA\n-----END PRIVATE KEY-----\n',
    pairedAt: 0,
    extraEndpoints: <PairingEndpoint>[
      PairingEndpoint(host: '10.0.0.5', port: 41234),
    ],
  );
}

/// 内存档案存储（只关心「命中端点有没有落盘」）。
final class _MemoryStore implements PairingProfileStore {
  /// 最近一次写入的档案。
  PairingProfile? saved;

  @override
  Future<PairingProfileSet> loadSet() async {
    final PairingProfile? current = saved;
    if (current == null) return PairingProfileSet.empty;
    return PairingProfileSet(
      profiles: <PairingProfile>[current],
      activeFp: current.phoneFp,
    );
  }

  @override
  Future<PairingProfile> saveFromLink(
    PairingLink link, {
    required String deviceName,
    String label = '',
  }) {
    throw UnimplementedError('回退测试不走导入路径');
  }

  @override
  Future<void> save(PairingProfile profile) async {
    saved = profile;
  }

  @override
  Future<void> remove(String phoneFp) async {
    if (saved?.phoneFp == phoneFp) saved = null;
  }

  @override
  Future<void> setActive(String phoneFp) async {}

  @override
  Future<void> clear() async {
    saved = null;
  }
}

/// 假桥连接：按构造参数决定 open 成功 / 失败与耗时，其余能力不参与本测试。
final class _FakeBridge implements RemoteBridge {
  /// 构造。
  ///
  /// @param failWith  open 时抛出的异常；null = 握手成功
  /// @param openDelay open 前的故意耗时（用来测总预算）
  _FakeBridge({this.failWith, this.openDelay = Duration.zero});

  /// open 要抛的异常（null = 成功）。
  final Object? failWith;

  /// open 的故意耗时。
  final Duration openDelay;

  /// 最近一次 open 收到的连接阶段时限（断言「没把批准阶段塞进 4 秒」）。
  Duration? lastConnectTimeout;

  /// 最近一次 open 收到的 hello 等待时限（首次配对必须 = 批准时限）。
  Duration? lastHelloTimeout;

  /// 下行帧流（测试里只用来注入一次连接错误）。
  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

  @override
  Stream<WireFrame> get frames => _frames.stream;

  @override
  Future<HelloOkFrame> open({
    Duration? connectTimeout,
    Duration? helloTimeout,
  }) async {
    lastConnectTimeout = connectTimeout;
    lastHelloTimeout = helloTimeout;
    if (openDelay > Duration.zero) {
      await Future<void>.delayed(openDelay);
    }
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

  /// 模拟连接层把错误送进帧流（socket 静默断开）。
  void emitError(Object error) => _frames.addError(error);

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

/// 一条最小合法 v2 连接串（含一个附加端点；用于走真实的首次配对路径）。
String _pairingLinkWithBackup() {
  String enc(String text) =>
      base64Url.encode(utf8.encode(text)).replaceAll('=', '');
  final String key = enc(
    '-----BEGIN PRIVATE KEY-----\nAAECAwQ=\n-----END PRIVATE KEY-----\n',
  );
  final String cert = enc(
    '-----BEGIN CERTIFICATE-----\nBQYHCAk=\n-----END CERTIFICATE-----\n',
  );
  return 'memora-pair://v2?h=192.168.1.9&p=41234&pin=-_--7wECAwQ&c=123456'
      '&fp=ABCD-1234&ck=$key&cc=$cert&cfp=${'A' * 64}'
      '&hp=10.0.0.5:41234';
}
