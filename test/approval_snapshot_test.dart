// 审批卡与快照相位的帧序列回归（2026-12-17，2026-12-18 补待裁决计数）
//
// 被锁的行为：快照的相位来自内核 `TurnState` 四值（`idle` / `running` / `waiting` / `settled`），
// 宿主 `RemotePhase` 的 `confirm-pending` **永远不在其中**。旧实现拿 `!= 'confirm-pending'`
// 判「旧审批卡已失效」，条件恒真 ⇒ 任何一次快照落地（含审批态插话 / 队列编辑引发的宿主重推）
// 都会把仍在等裁决的卡和角标一起清掉。现口径分两档：
//   - 新宿主下发 `pendingConfirmCount`（恒写，含 0）：0 = 精确清卡并清角标；正数 = 只校角标，不造卡；
//   - 旧宿主没有该键（null）：退回相位判据，只有 `settled` / `idle` 能自证「不可能还有待裁决」。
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
///
/// [pendingConfirmCount] 传 `null` = 复刻旧宿主（载荷里没有该键）。
WireFrame snapshotFrame({
  required String sid,
  required String phase,
  int? pendingConfirmCount,
}) {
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
        if (pendingConfirmCount != null)
          'pendingConfirmCount': pendingConfirmCount,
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

  group('宿主下发待裁决计数（新宿主恒写，含 0）', () {
    test('计数为 0 → 运行中也清卡（相位不再是唯一判据）', () async {
      final (BridgeConnectionController controller, _SnapBridge bridge) =
          await connect();
      final SessionView view = SessionView(
        sid: 's1',
        phase: 'running',
        rounds: const <Map<String, Object?>>[],
      )..attention.add(attention(sid: 's1'));
      controller.activeView = view;

      bridge.emit(
        snapshotFrame(sid: 's1', phase: 'running', pendingConfirmCount: 0),
      );
      await Future<void>.delayed(Duration.zero);

      expect(view.attention, isEmpty);
    });

    test('计数为正 → 保留卡（不凭空造卡，角标按宿主计数校正）', () async {
      final (BridgeConnectionController controller, _SnapBridge bridge) =
          await connect();
      controller.sessions = <SessionSummary>[
        const SessionSummary(
          sessionId: 's1',
          title: 's1',
          updatedAt: '2026-12-18T10:00:00Z',
          messageCount: 3,
          origin: 'user',
          lastOutcome: 'running',
        ),
      ];
      final SessionView view = SessionView(
        sid: 's1',
        phase: 'running',
        rounds: const <Map<String, Object?>>[],
      )..attention.add(attention(sid: 's1'));
      controller.activeView = view;

      bridge.emit(
        snapshotFrame(sid: 's1', phase: 'running', pendingConfirmCount: 2),
      );
      await Future<void>.delayed(Duration.zero);

      // 快照没有 requestId，只能保留既有卡、把角标校成真实计数（不补造第二张）
      expect(view.attention, hasLength(1));
      expect(view.attention.single.requestId, 'req-1');
      expect(
        controller.sessions
            .where((SessionSummary item) => item.sessionId == 's1')
            .single
            .pendingConfirmCount,
        2,
      );
    });

    test('计数为 0 → 列表角标一并清掉', () async {
      final (BridgeConnectionController controller, _SnapBridge bridge) =
          await connect();
      controller.sessions = <SessionSummary>[
        const SessionSummary(
          sessionId: 's1',
          title: 's1',
          updatedAt: '2026-12-18T10:00:00Z',
          messageCount: 3,
          origin: 'user',
          lastOutcome: 'complete',
          pendingConfirmCount: 3,
        ),
      ];
      final SessionView view = SessionView(
        sid: 's1',
        phase: 'running',
        rounds: const <Map<String, Object?>>[],
      );
      controller.activeView = view;

      bridge.emit(
        snapshotFrame(sid: 's1', phase: 'running', pendingConfirmCount: 0),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.sessions.single.pendingConfirmCount, isNull);
    });

    test('旧宿主无该键 → 扣住相位判据，运行中不清卡', () async {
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
    });

    test('列表帧带 0 → 清掉当前会话的旧审批卡（PC 端已裁决的证据）', () async {
      final (BridgeConnectionController controller, _SnapBridge bridge) =
          await connect();
      final SessionView view = SessionView(
        sid: 's1',
        phase: 'running',
        rounds: const <Map<String, Object?>>[],
      )..attention.add(attention(sid: 's1'));
      controller.activeView = view;
      controller.sessions = <SessionSummary>[
        const SessionSummary(
          sessionId: 's1',
          title: 's1',
          updatedAt: '2026-12-18T10:00:00Z',
          messageCount: 3,
          origin: 'user',
          lastOutcome: 'running',
          pendingConfirmCount: 0,
        ),
      ];

      bridge.emit(
        parseFrame(
          jsonEncode(<String, Object?>{
            't': 'session_list_ok',
            'archivedIds': <Object?>[],
            'sessions': <Object?>[
              <String, Object?>{
                'sessionId': 's1',
                'title': 's1',
                'updatedAt': '2026-12-18T10:00:00Z',
                'pendingConfirmCount': 0,
              },
            ],
          }),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(view.attention, isEmpty);
    });
  });

  group('status 增量带的是内核四值相位（没有 confirm-pending）', () {
    WireFrame statusFrame({required String sid, required String phase}) {
      return parseFrame(
        jsonEncode(<String, Object?>{
          't': 'evt',
          'ch': 'events',
          'sid': sid,
          'seq': 5,
          'kind': 'delta',
          'p': <String, Object?>{
            'kind': 'status',
            'state': <String, Object?>{'phase': phase},
          },
        }),
      );
    }

    test('running 的 status 不得清卡（旧判据条件恒真，卡会中途消失）', () async {
      final (BridgeConnectionController controller, _SnapBridge bridge) =
          await connect();
      final SessionView view = SessionView(
        sid: 's1',
        phase: 'running',
        rounds: const <Map<String, Object?>>[],
      )..attention.add(attention(sid: 's1'));
      controller.activeView = view;

      bridge.emit(statusFrame(sid: 's1', phase: 'running'));
      await Future<void>.delayed(Duration.zero);

      expect(view.attention, hasLength(1));
    });

    test('status 也不改主页角标（它说不出「还有几条待裁决」）', () async {
      final (BridgeConnectionController controller, _SnapBridge bridge) =
          await connect();
      controller.sessions = <SessionSummary>[
        const SessionSummary(
          sessionId: 's1',
          title: 's1',
          updatedAt: '2026-12-18T10:00:00Z',
          messageCount: 3,
          origin: 'user',
          lastOutcome: 'running',
          pendingConfirmCount: 2,
        ),
      ];

      bridge.emit(statusFrame(sid: 's1', phase: 'running'));
      await Future<void>.delayed(Duration.zero);

      expect(controller.sessions.single.pendingConfirmCount, 2);
    });

    test('收场（settled）status 才清卡', () async {
      final (BridgeConnectionController controller, _SnapBridge bridge) =
          await connect();
      final SessionView view = SessionView(
        sid: 's1',
        phase: 'running',
        rounds: const <Map<String, Object?>>[],
      )..attention.add(attention(sid: 's1'));
      controller.activeView = view;

      bridge.emit(statusFrame(sid: 's1', phase: 'settled'));
      await Future<void>.delayed(Duration.zero);

      expect(view.attention, isEmpty);
    });
  });

  group('pendingConfirmCount 解析', () {
    SnapshotFrame parse(int? value) {
      return SnapshotFrame.fromEnvelope(<String, Object?>{
        't': 'evt',
        'ch': 'events',
        'sid': 's1',
        'seq': 0,
        'kind': 'snapshot',
        'p': <String, Object?>{
          'state': <String, Object?>{'phase': 'running'},
          'pendingQueue': <Object?>[],
          'queuedInputs': <Object?>[],
          'rounds': <Object?>[],
          if (value != null) 'pendingConfirmCount': value,
        },
      });
    }

    test('缺键 → null（旧宿主，与 0 语义不同）', () {
      expect(parse(null).pendingConfirmCount, isNull);
    });

    test('0 与正数原样透出', () {
      expect(parse(0).pendingConfirmCount, 0);
      expect(parse(5).pendingConfirmCount, 5);
    });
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
}
