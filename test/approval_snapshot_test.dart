// 审批卡与快照相位的帧序列回归（2026-12-17）
//
// 被锁的行为：快照的相位来自内核 `TurnState` 四值（`idle` / `running` / `waiting` / `settled`），
// 宿主 `RemotePhase` 的 `confirm-pending` **永远不在其中**。旧实现拿 `!= 'confirm-pending'`
// 判「旧审批卡已失效」，条件恒真 ⇒ 任何一次快照落地（含审批态插话 / 队列编辑引发的宿主重推）
// 都会把仍在等裁决的卡和角标一起清掉。现口径：只有 `settled` / `idle` 能自证「不可能还有待裁决」。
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
      base64UrlEncode(utf8.encode(text)).replaceAll('=', '');
  final String key = enc(
    '-----BEGIN PRIVATE KEY-----\nAAECAwQ=\n-----END PRIVATE KEY-----\n',
  );
  final String cert = enc(
    '-----BEGIN CERTIFICATE-----\nBQYHCAk=\n-----END CERTIFICATE-----\n',
  );
  return 'memora-pair://v2?h=192.168.1.9&p=41234&pin=-_--7wECAwQ&c=123456'
      '&fp=ABCD-1234&ck=$key&cc=$cert&cfp=${'A' * 64}';
}

/// 造一条快照帧（`p.state.phase` 为内核四值之一）。
WireFrame snapshotFrame({required String sid, required String phase}) {
  return parseFrame(
    jsonEncode(<String, Object?>{
      't': 'evt',
      'ch': 'events',
      'sid': sid,
      'seq': 0,
      'kind': 'snapshot',
      'p': <String, Object?>{
        'state': <String, Object?>{'phase': phase},
        'pendingQueue': <Object?>[],
        'queuedInputs': <Object?>[],
        'rounds': <Object?>[],
      },
    }),
  );
}

/// 待裁决审批卡（`requestId` 是回执定址凭据，必填）。
ConfirmAttentionFrame attention({required String sid, String rid = 'req-1'}) =>
    ConfirmAttentionFrame(sid: sid, requestId: rid, label: '写文件');

void main() {
  late Directory dir;
  late FilePairingProfileStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('memora-btn-attn-');
    store = FilePairingProfileStore(dir);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<(BridgeConnectionController, _SnapBridge)> connect() async {
    final _SnapBridge bridge = _SnapBridge();
    final BridgeConnectionController controller = BridgeConnectionController(
      store: store,
      sessionFactory:
          ({
            required String host,
            required int port,
            required PairingProfile profile,
            required String? passcode,
          }) => bridge,
    );
    addTearDown(controller.dispose);
    await controller.importLinkAndConnect(buildLink());
    return (controller, bridge);
  }

  test('进行中快照不清审批卡（旧实现条件恒真，卡会被误清）', () async {
    final (BridgeConnectionController controller, _SnapBridge bridge) =
        await connect();
    final SessionView view = SessionView(
      sid: 's1',
      phase: 'running',
      rounds: const <Map<String, Object?>>[],
    )..attention.add(attention(sid: 's1'));
    controller.activeView = view;

    bridge.emit(snapshotFrame(sid: 's1', phase: 'running'));
    await Future<void>.delayed(Duration.zero);

    expect(view.attention, hasLength(1));
    expect(view.attention.single.requestId, 'req-1');
  });

  test('等待提问（waiting）快照同样保守保留', () async {
    final (BridgeConnectionController controller, _SnapBridge bridge) =
        await connect();
    final SessionView view = SessionView(
      sid: 's1',
      phase: 'waiting',
      rounds: const <Map<String, Object?>>[],
    )..attention.add(attention(sid: 's1'));
    controller.activeView = view;

    bridge.emit(snapshotFrame(sid: 's1', phase: 'waiting'));
    await Future<void>.delayed(Duration.zero);

    expect(view.attention, hasLength(1));
  });

  test('收场快照（settled）证明无待裁决 → 清卡（保留原清理意图）', () async {
    final (BridgeConnectionController controller, _SnapBridge bridge) =
        await connect();
    final SessionView view = SessionView(
      sid: 's1',
      phase: 'running',
      rounds: const <Map<String, Object?>>[],
    )..attention.add(attention(sid: 's1'));
    controller.activeView = view;

    bridge.emit(snapshotFrame(sid: 's1', phase: 'settled'));
    await Future<void>.delayed(Duration.zero);

    expect(view.attention, isEmpty);
  });

  test('空闲快照（idle）同样清卡', () async {
    final (BridgeConnectionController controller, _SnapBridge bridge) =
        await connect();
    final SessionView view = SessionView(
      sid: 's1',
      phase: 'running',
      rounds: const <Map<String, Object?>>[],
    )..attention.add(attention(sid: 's1'));
    controller.activeView = view;

    bridge.emit(snapshotFrame(sid: 's1', phase: 'idle'));
    await Future<void>.delayed(Duration.zero);

    expect(view.attention, isEmpty);
  });
}

/// 假桥：open 成功、可注入下行帧；其余面不使用。
final class _SnapBridge implements RemoteBridge {
  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

  void emit(WireFrame frame) => _frames.add(frame);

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
  void sendRaw(String jsonText) {}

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
  Future<FsDirFrame> requestFsList({
    required int root,
    required String path,
  }) => throw UnimplementedError();

  @override
  Future<FsFileFrame> requestFsRead({
    required int root,
    required String path,
  }) => throw UnimplementedError();

  @override
  Future<Uint8List> requestBlob({required String ref, String? mime}) =>
      throw UnimplementedError();
}
