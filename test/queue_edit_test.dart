// 手机端待发送队列编辑测试（2026-12-16，台账 `REMOTE-QUEUE-UI-1`）
//
// 契约真源（主仓宿主，S3 已落地）：
//   - `remoteCommandParse.ts`：`remove_queued_input` 只认 `p.index`（非负整数），
//     `clear_queued_inputs` 忽略一切载荷；
//   - `remoteCommandRouter.routeQueueEdit`：五相位恒放行、位置越界 → `stale_phase`、
//     端口未注入 → `forbidden`、无会话 → `no_session`；
//   - `remoteBridge`：受理**不回 ack**，改 `repushIfSubscribed()` 推一次该会话。
//
// 本测试锁定手机侧可离线验证的五件事：
//   1. 上行帧形状（`p.index` / 清空不带 `p`）+ fail-fast；
//   2. 读面整份替换（快照缺键 = 空队列；delta 空数组 = 已清空）；
//   3. 非当前会话的队列帧被丢弃（不串会话）；
//   4. **不做乐观删除**：点撤回后界面不变，等服务端回推；
//   5. `stale_phase` 走专用文案 + 立即重拉快照（重发同一帧只会再越界一次）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 配对档案（控制器只读它取端点 / 身份，不真的建 TLS）。
const PairingProfile _profile = PairingProfile(
  host: '192.168.1.9',
  port: 41234,
  serverCertDerBase64: 'AAA',
  phoneFp: 'AAAA',
  deviceName: '测试机',
  clientCertPem: '-----BEGIN CERTIFICATE-----\nAA\n-----END CERTIFICATE-----',
  clientKeyPem: '-----BEGIN PRIVATE KEY-----\nAA\n-----END PRIVATE KEY-----',
  pairedAt: 0,
);

/// 页面宿主。
Widget _host(BridgeConnectionController controller, String sid) {
  return MaterialApp(
    home: SessionDetailPage(controller: controller, sid: sid, title: '工作会话'),
  );
}

/// 造一条队列 delta 帧（`p.kind:'queue'`，整份替换）。
WireFrame _queueDelta({
  required String sid,
  required List<Map<String, Object?>> items,
}) {
  return parseFrame(
    jsonEncode(<String, Object?>{
      't': 'evt',
      'ch': 'events',
      'sid': sid,
      'seq': 1,
      'kind': 'delta',
      'p': <String, Object?>{'kind': 'queue', 'items': items},
    }),
  );
}

/// 造一条快照帧；[items] 为 null 时**不带** `queuedInputs` 键（与宿主可选口径一致）。
WireFrame _snapshotFrame({
  required String sid,
  List<Map<String, Object?>>? items,
}) {
  return parseFrame(
    jsonEncode(<String, Object?>{
      't': 'evt',
      'ch': 'events',
      'sid': sid,
      'seq': 0,
      'kind': 'snapshot',
      'p': <String, Object?>{
        'state': <String, Object?>{'phase': 'running'},
        'pendingQueue': <Object?>[],
        'rounds': <Object?>[],
        if (items != null) 'queuedInputs': items,
      },
    }),
  );
}

/// 造一条命令错误帧。
WireFrame _errFrame({
  required String rid,
  required String sid,
  required String code,
}) {
  return parseFrame(
    jsonEncode(<String, Object?>{
      't': 'err',
      'ch': 'cmd',
      'rid': rid,
      'sid': sid,
      'code': code,
    }),
  );
}

void main() {
  group('上行帧契约', () {
    test('remove_queued_input：cmd 封套 + p.index（宿主只认这一个载荷键）', () {
      final String json = buildRemoveQueuedInputFrame(
        rid: 'r-1',
        sid: 's-1',
        index: 1,
      ).toWireJson();
      final Map<String, Object?> decoded =
          jsonDecode(json) as Map<String, Object?>;
      expect(decoded['t'], 'cmd');
      expect(decoded['ch'], 'cmd');
      expect(decoded['kind'], 'remove_queued_input');
      expect(decoded['sid'], 's-1');
      expect(decoded['p'], <String, Object?>{'index': 1});
    });

    test('clear_queued_inputs：不带 p（宿主忽略载荷，写空对象只会造载荷语义的假象）', () {
      final String json = buildClearQueuedInputsFrame(
        rid: 'r-2',
        sid: 's-1',
      ).toWireJson();
      final Map<String, Object?> decoded =
          jsonDecode(json) as Map<String, Object?>;
      expect(decoded['kind'], 'clear_queued_inputs');
      expect(decoded.containsKey('p'), isFalse);
    });

    test('rid / sid 空、index 负数 fail-fast（宿主会判坏帧断连）', () {
      expect(
        () => buildRemoveQueuedInputFrame(rid: '', sid: 's-1', index: 0),
        throwsArgumentError,
      );
      expect(
        () => buildRemoveQueuedInputFrame(rid: 'r-1', sid: '', index: 0),
        throwsArgumentError,
      );
      expect(
        () => buildRemoveQueuedInputFrame(rid: 'r-1', sid: 's-1', index: -1),
        throwsArgumentError,
      );
      expect(
        () => buildClearQueuedInputsFrame(rid: '', sid: 's-1'),
        throwsArgumentError,
      );
    });
  });

  group('读面整份替换', () {
    testWidgets('快照 2 条 → delta 1 条 → delta 空（空数组表示已清空）', (
      WidgetTester tester,
    ) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'text': '第一条'},
          <String, Object?>{'id': 2, 'text': '第二条'},
        ],
      );
      final controller = await _boot(tester, bridge, 'work-1');
      expect(controller.activeView!.queuedInputs, hasLength(2));

      bridge.emit(
        _queueDelta(
          sid: 'work-1',
          items: <Map<String, Object?>>[
            <String, Object?>{'id': 7, 'text': '只剩这条'},
          ],
        ),
      );
      await tester.pump();
      expect(controller.activeView!.queuedInputs, hasLength(1));
      expect(controller.activeView!.queuedInputs.single.text, '只剩这条');

      bridge.emit(
        _queueDelta(sid: 'work-1', items: const <Map<String, Object?>>[]),
      );
      await tester.pump();
      expect(controller.activeView!.queuedInputs, isEmpty);
      // 空队列整条不渲染（不显示「0 条」空壳）
      expect(
        find.byKey(const ValueKey<String>('session-queued-input-bar')),
        findsNothing,
      );
    });

    testWidgets('非当前会话的队列帧被丢弃（不串会话）', (WidgetTester tester) async {
      final _QueueBridge bridge = _QueueBridge();
      final controller = await _boot(tester, bridge, 'work-1');

      bridge.emit(
        _queueDelta(
          sid: 'other',
          items: <Map<String, Object?>>[
            <String, Object?>{'id': 9, 'text': '别人的队列'},
          ],
        ),
      );
      await tester.pump();

      expect(controller.activeView!.queuedInputs, isEmpty);
    });

    testWidgets('快照缺 queuedInputs 键 = 清空（不是沿用旧值）', (WidgetTester tester) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'text': '旧条目'},
        ],
      );
      final controller = await _boot(tester, bridge, 'work-1');
      expect(controller.activeView!.queuedInputs, hasLength(1));

      // 服务端把队列清空后推一份**不带该键**的快照：同一视图上必须被清空。
      // 不能改用 `openSession` 重拉来测——那条路会新建 SessionView（初值本来就是空表），
      // 就算把实现改成「有值才覆盖」也会绿（变异不咬 = 假测试）。
      bridge.emit(_snapshotFrame(sid: 'work-1'));
      await tester.pump();

      expect(controller.activeView!.queuedInputs, isEmpty);
    });
  });

  group('离线与连点', () {
    testWidgets('离线点撤回：不发帧，但给出可见文案（不许静默）', (WidgetTester tester) async {
      // 不建桥 = `_client` 为 null，等价于断线；视图先由 openSession 建出来
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
        sessionFactory:
            ({
              required String host,
              required int port,
              required PairingProfile profile,
              required String? passcode,
            }) => _QueueBridge(),
      )..profile = _profile;
      await tester.pumpWidget(_host(controller, 'work-1'));
      // 页面首帧后会自己发一次 openSession（此时 client 为 null ⇒ 只写入「还没有连上 PC」）
      await tester.pumpAndSettle();

      expect(await controller.removeQueuedInput(0), isFalse);
      await tester.pump();
      expect(controller.activeView!.error, offlineQueueEditNotice);
      expect(find.text(offlineQueueEditNotice), findsOneWidget);

      expect(await controller.clearQueuedInputs(), isFalse);
      await tester.pump();
      expect(controller.activeView!.error, offlineQueueEditNotice);
    });

    testWidgets('连点撤回：第一笔未落定前第二笔不发（只出一帧）', (WidgetTester tester) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'text': '第一条'},
        ],
      );
      final controller = await _boot(tester, bridge, 'work-1');

      expect(await controller.removeQueuedInput(0), isTrue);
      expect(await controller.removeQueuedInput(0), isFalse);
      expect(bridge.sent, hasLength(1));
      expect(controller.activeView!.error, queueEditInFlightNotice);

      // 服务端回推即视为落定：在途标记清掉，下一次能正常发
      bridge.emit(_snapshotFrame(sid: 'work-1'));
      await tester.pump();
      expect(await controller.clearQueuedInputs(), isTrue);
      expect(bridge.sent, hasLength(2));
    });

    testWidgets('stale 后重拉失败：失败原因不被「正在刷新…」覆盖', (WidgetTester tester) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'text': '第一条'},
        ],
      );
      final controller = await _boot(tester, bridge, 'work-1');

      await tester.tap(
        find.byKey(const ValueKey<String>('session-queue-remove-0')),
      );
      await tester.pump();
      final String rid =
          (jsonDecode(bridge.sent.single) as Map<String, Object?>)['rid']!
              as String;

      bridge.subscribeError = const _FakeReloadFailure();
      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'stale_phase'));
      await tester.pumpAndSettle();

      final String? shown = controller.activeView!.error;
      expect(shown, isNotNull);
      expect(shown, contains(queueStalePhaseNotice));
      expect(shown, contains('刷新未成功'));
      expect(shown, contains('测试用重拉失败'));
    });
  });

  group('界面与回执', () {
    // 判据①（位置即下标）：条目按快照序渲染、撤回按下标而非 id。
    // 故意让 id 序与列表序相反（id 2 排在 id 1 前面）——若实现按 id 重排，
    // 行内文本与下标断言同时错位，变异才咬得住。
    testWidgets('判据①：按快照序渲染，撤回发列表下标（不按 id 重排）', (
      WidgetTester tester,
    ) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 2, 'text': '快照第一条（id 2）'},
          <String, Object?>{'id': 1, 'text': '快照第二条（id 1）'},
        ],
      );
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        'work-1',
      );
      // 渲染序 = 快照序：item-0 行里必须是快照第一条的文本
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('session-queue-item-0')),
          matching: find.text('快照第一条（id 2）'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('session-queue-item-1')),
          matching: find.text('快照第二条（id 1）'),
        ),
        findsOneWidget,
      );
      expect(controller.activeView!.queuedInputs.first.id, 2);

      // 撤第二行发 index=1：上行 `remove_queued_input` 的 index 是服务端列表下标，
      // 若实现把 id 当地址，这里发出去的会是 0（错删另一条）
      await tester.tap(
        find.byKey(const ValueKey<String>('session-queue-remove-1')),
      );
      await tester.pump();
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['p'], <String, Object?>{'index': 1});
    });

    // 判据④（上屏之前不得放出任何编辑入口）：空队列时清空键 / 撤回键必须一起缺席，
    // 不许出现「看得见入口、看不见队列」的窗口。
    testWidgets('判据④：空队列不放任何编辑入口（入口与上屏同一笔）', (
      WidgetTester tester,
    ) async {
      final _QueueBridge bridge = _QueueBridge();
      await _boot(tester, bridge, 'work-1');

      expect(
        find.byKey(const ValueKey<String>('session-queued-input-bar')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('session-queue-clear')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('session-queue-remove-0')),
        findsNothing,
      );
    });

    testWidgets('有队列时渲染每条 + 清空键；点撤回发 p.index，界面不乐观删除', (
      WidgetTester tester,
    ) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'text': '第一条'},
          <String, Object?>{'id': 2, 'text': '第二条'},
        ],
      );
      final controller = await _boot(tester, bridge, 'work-1');

      expect(
        find.byKey(const ValueKey<String>('session-queued-input-bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('session-queue-item-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('session-queue-clear')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('session-queue-remove-0')),
      );
      await tester.pump();

      expect(bridge.sent, hasLength(1));
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'remove_queued_input');
      expect(sent['sid'], 'work-1');
      expect(sent['p'], <String, Object?>{'index': 0});
      // 不乐观删除：界面仍两条，等服务端回推
      expect(controller.activeView!.queuedInputs, hasLength(2));

      // 服务端回推：队列变一条
      bridge.emit(
        _queueDelta(
          sid: 'work-1',
          items: <Map<String, Object?>>[
            <String, Object?>{'id': 2, 'text': '第二条'},
          ],
        ),
      );
      await tester.pump();
      expect(controller.activeView!.queuedInputs, hasLength(1));
      expect(
        find.byKey(const ValueKey<String>('session-queue-item-1')),
        findsNothing,
      );
    });

    testWidgets('点清空发无载荷帧', (WidgetTester tester) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'text': '第一条'},
        ],
      );
      await _boot(tester, bridge, 'work-1');

      await tester.tap(
        find.byKey(const ValueKey<String>('session-queue-clear')),
      );
      await tester.pump();

      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'clear_queued_inputs');
      expect(sent.containsKey('p'), isFalse);
    });

    testWidgets('stale_phase：专用文案 + 立即重拉快照（不重发同一帧）', (
      WidgetTester tester,
    ) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'text': '第一条'},
        ],
      );
      final controller = await _boot(tester, bridge, 'work-1');
      final int subscribedBefore = bridge.subscribeCount;

      await tester.tap(
        find.byKey(const ValueKey<String>('session-queue-remove-0')),
      );
      await tester.pump();
      final String rid =
          (jsonDecode(bridge.sent.single) as Map<String, Object?>)['rid']!
              as String;

      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'stale_phase'));
      await tester.pumpAndSettle();

      expect(controller.activeView!.error, queueStalePhaseNotice);
      expect(find.text(queueStalePhaseNotice), findsOneWidget);
      // 只重拉一次快照，且**没有**因为越界而重发撤回帧
      expect(bridge.subscribeCount, subscribedBefore + 1);
      expect(bridge.sent, hasLength(1));
    });

    testWidgets('非 stale_phase 的拒绝走既有翻译，不触发重拉', (WidgetTester tester) async {
      final _QueueBridge bridge = _QueueBridge(
        initialQueue: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'text': '第一条'},
        ],
      );
      final controller = await _boot(tester, bridge, 'work-1');
      final int subscribedBefore = bridge.subscribeCount;

      await tester.tap(
        find.byKey(const ValueKey<String>('session-queue-remove-0')),
      );
      await tester.pump();
      final String rid =
          (jsonDecode(bridge.sent.single) as Map<String, Object?>)['rid']!
              as String;

      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'forbidden'));
      await tester.pumpAndSettle();

      expect(
        controller.activeView!.error,
        describeRemoteCode('forbidden', null),
      );
      expect(bridge.subscribeCount, subscribedBefore);
    });
  });
}

final class _FakeReloadFailure implements Exception {
  const _FakeReloadFailure();

  @override
  String toString() => '测试用重拉失败';
}

/// 建一条「已连接 + 当前会话」的控制器并挂上页面。
Future<BridgeConnectionController> _boot(
  WidgetTester tester,
  _QueueBridge bridge,
  String sid,
) async {
  final BridgeConnectionController controller = BridgeConnectionController(
    store: null,
    sessionFactory:
        ({
          required String host,
          required int port,
          required PairingProfile profile,
          required String? passcode,
        }) => bridge,
  )..profile = _profile;
  await controller.reconnect();
  await tester.pumpWidget(_host(controller, sid));
  await tester.pumpAndSettle();
  return controller;
}

/// 假桥：`subscribe` 按 [queue] 回快照并计数（重拉判据靠它），`sendRaw` 记录上行帧。
final class _QueueBridge implements RemoteBridge {
  _QueueBridge({List<Map<String, Object?>>? initialQueue})
    : queue = initialQueue ?? <Map<String, Object?>>[];

  /// 下一次 `subscribe` 返回的快照里的队列（测试可改）。
  List<Map<String, Object?>> queue;

  /// `subscribe` 被调用次数（判据③「必须重拉」证据）。
  int subscribeCount = 0;

  /// 已发出的上行帧原文。
  final List<String> sent = <String>[];

  /// 下一次 `subscribe` 抛错（锁「重拉失败时文案不许被覆盖」）。
  Object? subscribeError;

  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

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
  Future<SnapshotFrame> subscribe(String sid) async {
    subscribeCount += 1;
    final Object? failure = subscribeError;
    if (failure != null) throw failure;
    return parseFrame(
          jsonEncode(<String, Object?>{
            't': 'evt',
            'ch': 'events',
            'sid': sid,
            'seq': 0,
            'kind': 'snapshot',
            'p': <String, Object?>{
              'state': <String, Object?>{'phase': 'running'},
              'pendingQueue': <Object?>[],
              'rounds': <Object?>[],
              // 只有非空才带该键：与宿主 `queuedInputs?` 的可选口径一致
              if (queue.isNotEmpty) 'queuedInputs': queue,
            },
          }),
        )
        as SnapshotFrame;
  }

  @override
  void sendRaw(String jsonText) => sent.add(jsonText);

  /// 模拟宿主动推一帧。
  void emit(WireFrame frame) => _frames.add(frame);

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
}
