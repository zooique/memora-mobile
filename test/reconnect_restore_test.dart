/// 断线重连后详情页自动恢复测试（用假连接，不起真 socket）。
///
/// 钉住的判据：订阅是**连接级**的（宿主 `conn.subs` 随连接销毁），
/// 重连成功后若详情页仍开着，必须重新 `sub` 拉全量快照——否则页面
/// 冻结在断线时刻的数据，用户以为「连上了但没反应」。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';

void main() {
  /// 一条最小合法 v2 连接串（断线场景不关心身份，固定一份即可）。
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

  test('断线重连后详情页开着 → 自动重新订阅拉快照（不冻结）', () async {
    final List<_StubBridge> bridges = <_StubBridge>[];
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
      sessionFactory:
          ({
            required String host,
            required int port,
            required PairingProfile profile,
            required String? passcode,
          }) {
            final _StubBridge bridge = _StubBridge();
            bridges.add(bridge);
            return bridge;
          },
    );

    // 首连 + 打开会话（订阅 #1）
    await controller.importLinkAndConnect(buildLink());
    expect(controller.status, BridgeConnectionStatus.connected);
    await controller.openSession('s1');
    expect(bridges.single.subscribeCalls, 1);
    expect(controller.activeView?.sid, 's1');

    // 断线：帧流错误 → 状态如实改成失败
    await bridges.single.failLink();
    expect(controller.status, BridgeConnectionStatus.failed);

    // 重连：新连接必须重新订阅（订阅是连接级的）→ 快照到达 → 视图仍在
    await controller.reconnect();
    expect(controller.status, BridgeConnectionStatus.connected);
    // openSession 是 unawaited：等一拍让订阅与快照走完
    await Future<void>.delayed(Duration.zero);
    expect(bridges.last.subscribeCalls, 1); // 新桥收到订阅
    expect(controller.activeView?.sid, 's1');
    expect(controller.activeView?.error, isNull); // 快照覆盖后无错误残留
  });

  test('断线后用户点了别的会话 → 重连不得把旧会话覆盖回来', () async {
    final List<_StubBridge> bridges = <_StubBridge>[];
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
      sessionFactory:
          ({
            required String host,
            required int port,
            required PairingProfile profile,
            required String? passcode,
          }) {
            final _StubBridge bridge = _StubBridge();
            bridges.add(bridge);
            return bridge;
          },
    );

    await controller.importLinkAndConnect(buildLink());
    await controller.openSession('s1');
    await bridges.single.failLink(); // 断线瞬间记下 s1

    // 断线状态下用户显式点了 s2：恢复标记必须被这次显式操作覆盖
    await controller.openSession('s2');
    expect(controller.activeView?.sid, 's2');

    await controller.reconnect();
    await Future<void>.delayed(Duration.zero);
    // 重连成功不许把 s1 自动拉回来——用户的选择优先于断线快照
    expect(controller.activeView?.sid, 's2');
    // 但订阅是连接级的：视图还在就必须补订阅，否则页面停在「还没连上 PC」错误态
    expect(bridges.last.subscribeCalls, 1);
    expect(controller.activeView?.error, isNull);
  });

  test('重连时详情页没开 → 不自动订阅（不制造无人消费的快照）', () async {
    final List<_StubBridge> bridges = <_StubBridge>[];
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
      sessionFactory:
          ({
            required String host,
            required int port,
            required PairingProfile profile,
            required String? passcode,
          }) {
            final _StubBridge bridge = _StubBridge();
            bridges.add(bridge);
            return bridge;
          },
    );

    await controller.importLinkAndConnect(buildLink());
    await bridges.single.failLink();
    await controller.reconnect();
    await Future<void>.delayed(Duration.zero);

    expect(controller.status, BridgeConnectionStatus.connected);
    expect(bridges.last.subscribeCalls, 0); // 没开详情页就不该有订阅
    expect(controller.activeView, isNull);
  });
}

/// 假桥：记录订阅次数、可注入帧流错误；其余能力不参与本测试。
final class _StubBridge implements RemoteBridge {
  /// 订阅被调用的次数。
  int subscribeCalls = 0;

  /// 下行帧流（本测试只用它的错误注入）。
  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

  /// 断线：往帧流里抛错误（控制器的 onError → 状态改失败）。
  Future<void> failLink() async {
    _frames.addError(const SocketException('link down'));
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Stream<WireFrame> get frames => _frames.stream;

  @override
  Future<HelloOkFrame> open({
    Duration? connectTimeout,
    Duration? helloTimeout,
  }) async {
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
  Future<SnapshotFrame> subscribe(String sid) async {
    subscribeCalls += 1;
    return SnapshotFrame(
      sid: sid,
      seq: 0,
      state: const <String, Object?>{'phase': 'idle'},
      phase: 'idle',
      pendingQueue: const <String>[],
      // 排队读面（S3）：缺键 = 空队列；与 pendingQueue 同款必填，构造点显式给空
      queuedInputs: const <QueuedInputItem>[],
      rounds: const <Map<String, Object?>>[],
      questions: const <PendingQuestion>[],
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
  void sendRaw(String jsonText) {
    throw UnimplementedError();
  }
}
