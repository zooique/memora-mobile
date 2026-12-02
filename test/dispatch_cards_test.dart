// 宝对话流派活卡测试（2026-11-30，改为「按记录贴卡」）
//
// 锁定五件事：
//  1. 契约解析：`session_list_ok` 的 `dispatchedSessions` / `runningIds` 可选键，
//     旧帧缺键降级为空（不显示派活卡 / 运行态）；
//  2. 轮锚只读宿主记录 `rounds[].dispatchedTo`；身份 = `(sid, roundId)`，
//     同一会话两轮派活 = 两张卡各钉各轮；
//  3. 过程事件被 50 条裁剪 / 不消费事件也能钉住（记录来自宿主未裁剪解析）；
//  4. 记录缺失时对齐 PC：在跑落流尾、已收场不出卡；
//  5. 点击卡片本地导航到目标会话，并带上派活原文做轮次定位；普通会话页不渲染派活卡。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/dispatch_cards.dart';
import 'package:memora_mobile/src/ui/dispatch_session_card.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 造一条派发记录（宿主 `RoundView.dispatchedTo` 的元素形状）。
Map<String, Object?> _record(
  String sid, {
  String via = 'delegate',
  String? text,
}) {
  return <String, Object?>{
    'sid': sid,
    'via': via,
    if (text != null) 'text': text,
  };
}

/// 造一轮快照轮（只填派活解析与渲染所需字段）。
///
/// `events` 默认空：派发卡不再依赖过程事件，留空正好锁住「事件被裁光也能钉住」。
Map<String, Object?> _round(
  String id, {
  List<Object?> events = const <Object?>[],
  String userText = '',
  List<Object?>? dispatchedTo,
}) {
  return <String, Object?>{
    'id': id,
    'status': 'settled',
    'userMessage': <String, Object?>{'content': userText},
    'assistantMessage': <String, Object?>{'content': '好的'},
    'processEvents': events,
    if (dispatchedTo != null) 'dispatchedTo': dispatchedTo,
  };
}

/// 造一条会话摘要（标题 = `标题 <sid>`）。
SessionSummary _session(String sid) {
  return SessionSummary(
    sessionId: sid,
    title: '标题 $sid',
    updatedAt: '2026-11-30T10:00:00.000Z',
    messageCount: 1,
    origin: 'hosted',
    lastOutcome: 'completed',
  );
}

/// 页面宿主（真实会话）。
Widget _host(
  BridgeConnectionController controller,
  String sid, {
  String? focusText,
}) {
  return MaterialApp(
    home: SessionDetailPage(
      controller: controller,
      sid: sid,
      title: sid == 'assist-1' ? 'Memora 宝' : '工作会话',
      initialFocusText: focusText,
    ),
  );
}

/// 造一帧 `session_list_ok`：助手会话固定 `assist-1`，派发清单只含 `w-1`。
///
/// `runningIds` 就是派活卡运行态的唯一来源；这里只翻转它，模拟宿主主动重推。
SessionListOkFrame _listFrame({Set<String> running = const <String>{}}) {
  return SessionListOkFrame(
    sessions: <SessionSummary>[_session('w-1')],
    archivedIds: const <String>[],
    assistantSid: 'assist-1',
    dispatchedSessions: const <DispatchedSession>[
      DispatchedSession(sid: 'w-1', title: '工作一', via: 'create'),
    ],
    runningIds: running.toList(growable: false),
  );
}

/// 建立一条已连接会话（首连的列表请求立即回假桥的 `list`）。
Future<BridgeConnectionController> _connectedController(
  _PushBridge bridge,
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
  )..profile = _testProfile();
  await controller.reconnect();
  return controller;
}

/// 连一条假端点用的最小档案（端点只用于展示，不建真 socket）。
PairingProfile _testProfile() {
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
  );
}

/// 挂起宝会话页并装好「一轮带派发记录」的视图。
///
/// 必须挂载后再装视图：`initState` 的 postFrame 会补一次 `openSession`，
/// 它先把 `activeView` 重置成空视图（假桥不实现 subscribe）。
Future<void> _mountAssistantPage(
  WidgetTester tester,
  BridgeConnectionController controller,
) async {
  await tester.pumpWidget(_host(controller, 'assist-1'));
  await tester.pump();
  controller.activeView = SessionView(
    sid: 'assist-1',
    phase: 'settled',
    rounds: <Map<String, Object?>>[
      _round('r1', dispatchedTo: <Object?>[_record('w-1', text: '派活原文')]),
    ],
  );
  controller.notifyListeners();
  await tester.pump();
}

/// 可主动推帧的假桥：首连的列表请求立即回 [list]，需要模拟在途请求时可挂起。
final class _PushBridge implements RemoteBridge {
  /// 构造。
  ///
  /// @param list 立即应答的列表（首连 / 后续普通请求共用）
  _PushBridge({required this.list});

  /// 立即应答的列表。
  final SessionListOkFrame list;

  /// 是否把下一次列表请求挂起（由 [release] 完成），用于模拟「在途请求」。
  bool holdNextList = false;

  /// 下行帧流（宿主主动重推走这里）。
  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

  /// 被挂起的列表请求（没有在途请求 = null）。
  Completer<SessionListOkFrame>? _held;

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
  Future<SessionListOkFrame> requestSessionList({Duration? timeout}) {
    if (holdNextList) {
      holdNextList = false;
      final Completer<SessionListOkFrame> held =
          Completer<SessionListOkFrame>();
      _held = held;
      return held.future;
    }
    return Future<SessionListOkFrame>.value(list);
  }

  /// 模拟宿主主动重推列表帧（没有对应的上行请求）。
  void push(SessionListOkFrame frame) => _frames.add(frame);

  /// 完成被挂起的列表请求（模拟真正的应答到达）。
  Future<void> release(SessionListOkFrame reply) async {
    final Completer<SessionListOkFrame>? held = _held;
    _held = null;
    held!.complete(reply);
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<void> close() async {
    if (!_frames.isClosed) await _frames.close();
  }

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
  Future<SnapshotFrame> subscribe(String sid) => throw UnimplementedError();

  @override
  void sendRaw(String jsonText) => throw UnimplementedError();
}

void main() {
  group('契约解析', () {
    test('session_list_ok 解析派发清单与在跑集合', () {
      final WireFrame frame = parseFrame(
        jsonEncode(<String, Object?>{
          't': 'session_list_ok',
          'ch': 'ctl',
          'sessions': <Object?>[],
          'archivedIds': <Object?>[],
          'assistantSid': 'assist-1',
          'dispatchedSessions': <Object?>[
            <String, Object?>{'sid': 'w-1', 'title': '工作会话', 'via': 'create'},
          ],
          'runningIds': <Object?>['w-1'],
        }),
      );
      expect(frame, isA<SessionListOkFrame>());
      final SessionListOkFrame list = frame as SessionListOkFrame;
      expect(list.dispatchedSessions.length, 1);
      expect(list.dispatchedSessions.first.sid, 'w-1');
      expect(list.dispatchedSessions.first.title, '工作会话');
      expect(list.dispatchedSessions.first.via, 'create');
      expect(list.runningIds, <String>['w-1']);
    });

    test('旧帧没有这两个键：降级为空表而不是抛错', () {
      final WireFrame frame = parseFrame(
        jsonEncode(<String, Object?>{
          't': 'session_list_ok',
          'ch': 'ctl',
          'sessions': <Object?>[],
          'archivedIds': <Object?>[],
        }),
      );
      expect(frame, isA<SessionListOkFrame>());
      final SessionListOkFrame list = frame as SessionListOkFrame;
      expect(list.dispatchedSessions, isEmpty);
      expect(list.runningIds, isEmpty);
    });

    test('键存在但形状不符：按契约违规抛错（不静默当空表）', () {
      expect(
        () => parseFrame(
          jsonEncode(<String, Object?>{
            't': 'session_list_ok',
            'ch': 'ctl',
            'sessions': <Object?>[],
            'archivedIds': <Object?>[],
            'dispatchedSessions': <Object?>[1],
          }),
        ),
        throwsA(isA<FrameFormatException>()),
      );
      expect(
        () => parseFrame(
          jsonEncode(<String, Object?>{
            't': 'session_list_ok',
            'ch': 'ctl',
            'sessions': <Object?>[],
            'archivedIds': <Object?>[],
            'runningIds': <Object?>[1],
          }),
        ),
        throwsA(isA<FrameFormatException>()),
      );
    });
  });

  group('锚点解析（只读宿主记录）', () {
    test('从 dispatchedTo 读出 sid/roundId/text/via，并按 (sid, roundId) 去重', () {
      final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
        _round(
          'r1',
          dispatchedTo: <Object?>[
            _record('w-1', via: 'create', text: '写第一章'),
            // 宿主可能重发同一条记录：同一身份只算一次
            _record('w-1', via: 'create', text: '写第一章'),
          ],
        ),
        _round('r2', dispatchedTo: <Object?>[_record('w-2', text: '接着写')]),
      ];
      final List<DispatchAnchor> anchors = dispatchAnchorsFromRounds(rounds);
      expect(
        anchors.map((DispatchAnchor a) => '${a.sid}@${a.roundId}'),
        <String>['w-1@r1', 'w-2@r2'],
      );
      expect(anchors.first.text, '写第一章');
      expect(anchors.first.via, 'create');
      expect(anchors.last.via, 'delegate');
    });

    test('记录形状不符 / 缺 sid 逐条跳过，不拖垮同轮其它记录', () {
      final List<DispatchAnchor> anchors = dispatchAnchorsFromRounds(
        <Map<String, Object?>>[
          _round(
            'r1',
            dispatchedTo: <Object?>[
              1,
              <String, Object?>{'via': 'create'},
              _record('w-1'),
            ],
          ),
        ],
      );
      expect(anchors.length, 1);
      expect(anchors.single.sid, 'w-1');
      expect(anchors.single.text, '');
      expect(anchors.single.via, 'delegate', reason: 'via 缺省按 delegate 透传');
    });
  });

  group('时间线排布', () {
    test('同一会话两轮记录出两张各钉各轮；无记录会话在跑才落流尾', () {
      final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
        _round(
          'r1',
          dispatchedTo: <Object?>[_record('w-1', via: 'create', text: '第一次')],
        ),
        _round('r2', dispatchedTo: <Object?>[_record('w-1', text: '第二次')]),
        _round('r3'),
      ];
      final List<DispatchTimelineItem> items = buildDispatchTimeline(
        rounds: rounds,
        dispatchedSessions: const <DispatchedSession>[
          DispatchedSession(sid: 'w-1', title: '工作一', via: 'delegate'),
          DispatchedSession(sid: 'w-2', title: '', via: 'delegate'),
        ],
        runningIds: <String>{'w-2'},
        // 会话列表里只有 w-1；w-2 必须回落 sid（不空着、不编名字）
        titleFor: (String sid) => sid == 'w-1' ? '工作一' : sid,
      );
      final List<String> described = items.map((DispatchTimelineItem item) {
        if (item is DispatchCardItem) {
          return 'card:${item.card.sid}@${item.card.roundId ?? 'tail'}';
        }
        final DispatchRoundItem round = item as DispatchRoundItem;
        return 'round:${rounds[round.roundIndex]['id']}';
      }).toList();
      expect(described, <String>[
        'round:r1',
        'card:w-1@r1',
        'round:r2',
        'card:w-1@r2',
        'round:r3',
        'card:w-2@tail',
      ]);
      final DispatchCardItem tail = items.last as DispatchCardItem;
      expect(tail.card.title, 'w-2', reason: '查不到标题必须回落 sid');
      expect(tail.card.running, isTrue, reason: '运行态只认 runningIds');
      expect(tail.card.text, isNull);
    });

    test('记录缺失且已收场：不出卡（与 PC 一致，不凭存在性编卡）', () {
      final List<DispatchTimelineItem> items = buildDispatchTimeline(
        rounds: <Map<String, Object?>>[_round('r1'), _round('r2')],
        dispatchedSessions: const <DispatchedSession>[
          DispatchedSession(sid: 'w-1', title: '工作一', via: 'create'),
        ],
        runningIds: const <String>{},
        titleFor: (String sid) => sid,
      );
      expect(items.whereType<DispatchCardItem>(), isEmpty);
      expect(items.length, 2, reason: '只剩两轮，无卡');
    });

    test('过程事件被裁光（processEvents 为空）仍按记录钉住触发轮', () {
      // 核心回归：此前锚点靠事件解析，事件被裁就失去轮锚；现在只看宿主记录。
      final List<DispatchTimelineItem> items = buildDispatchTimeline(
        rounds: <Map<String, Object?>>[
          _round('r1', dispatchedTo: <Object?>[_record('w-1', text: '派活原文')]),
          _round('r2'),
        ],
        dispatchedSessions: const <DispatchedSession>[
          DispatchedSession(sid: 'w-1', title: '工作一', via: 'delegate'),
        ],
        runningIds: const <String>{},
        titleFor: (String sid) => '工作一',
      );
      final List<DispatchCardItem> cards = items
          .whereType<DispatchCardItem>()
          .toList();
      expect(cards.length, 1);
      expect(cards.single.card.roundId, 'r1');
      expect(cards.single.card.text, '派活原文');
    });
  });

  test('roundIndexForText：逐字匹配目标轮用户气泡，找不到返回 -1', () {
    final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
      _round('r1', userText: '第一句'),
      _round('r2', userText: '派活原文'),
    ];
    expect(roundIndexForText(rounds, '派活原文'), 1);
    expect(roundIndexForText(rounds, '派活'), -1, reason: '不做模糊匹配');
    expect(roundIndexForText(rounds, ''), -1);
  });

  group('宝会话页渲染', () {
    testWidgets('派活卡出现在触发轮后，点击本地导航并带上派活原文', (WidgetTester tester) async {
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
      );
      controller.assistantSid = 'assist-1';
      controller.sessions = <SessionSummary>[_session('w-1')];
      controller.dispatchedSessions = const <DispatchedSession>[
        DispatchedSession(sid: 'w-1', title: '工作一', via: 'create'),
      ];
      // 运行中小圆点是无限动画：本用例只验导航，故不置运行态（pumpAndSettle 才可收敛）。
      controller.runningSessionIds = const <String>{};

      await tester.pumpWidget(_host(controller, 'assist-1'));
      await tester.pump();

      // 模拟订阅快照落地：宝会话里有一轮带派发记录。
      controller.activeView = SessionView(
        sid: 'assist-1',
        phase: 'settled',
        rounds: <Map<String, Object?>>[
          _round(
            'r1',
            userText: '帮我开个会话写第一章',
            dispatchedTo: <Object?>[
              _record('w-1', via: 'create', text: '写第一章'),
            ],
          ),
        ],
      );
      controller.notifyListeners();
      await tester.pump();

      expect(find.byType(DispatchSessionCard), findsOneWidget);
      // 标题按 sid 查会话列表，不拿派发清单里的 title 冒充另一份事实。
      expect(find.text('标题 w-1'), findsOneWidget);

      // 点卡面文字而非组件外框：外框是整行的 Padding，中心点可能落在 Material 之外。
      await tester.tap(find.text('标题 w-1'));
      await tester.pumpAndSettle();

      // 新路由压栈后，下面的宝会话页被 Navigator 置为 offstage，只应看到目标页。
      final List<SessionDetailPage> pages = tester
          .widgetList<SessionDetailPage>(find.byType(SessionDetailPage))
          .toList();
      expect(pages.length, 1, reason: '应压入目标会话详情页');
      expect(pages.single.sid, 'w-1');
      expect(pages.single.initialFocusText, '写第一章', reason: '目标页必须带派活原文做轮次定位');
    });

    testWidgets('普通工作会话页不渲染派活卡', (WidgetTester tester) async {
      final BridgeConnectionController controller = BridgeConnectionController(
        store: null,
      );
      controller.assistantSid = 'assist-1';
      controller.sessions = <SessionSummary>[_session('w-1')];
      controller.dispatchedSessions = const <DispatchedSession>[
        DispatchedSession(sid: 'w-1', title: '工作一', via: 'create'),
      ];

      await tester.pumpWidget(_host(controller, 'w-1'));
      await tester.pump();

      controller.activeView = SessionView(
        sid: 'w-1',
        phase: 'settled',
        rounds: <Map<String, Object?>>[
          _round(
            'r1',
            dispatchedTo: <Object?>[
              _record('w-1', via: 'create', text: '写第一章'),
            ],
          ),
        ],
      );
      controller.notifyListeners();
      await tester.pump();

      expect(find.byType(DispatchSessionCard), findsNothing);
    });
  });

  // 宿主会在派活清单 / 运行集合变化时主动重推 `session_list_ok`（没有对应的
  // `session_list` 请求帧）。四条用例锁住消费侧口径：
  //   ① 主动帧到达即落盘并 notify，已渲染的派活卡运行态立刻变；
  //   ② `runningIds` 清空后卡不再转圈（运行态只认宿主，不残留旧值）；
  //   ③ 无在途请求时收到列表帧不报错；
  //   ④ 有在途 `requestSessionList` 时，主动帧不被当作该请求的应答。
  group('主动列表帧（非请求触发）', () {
    testWidgets('主动列表帧到达后派活卡 running 立即变', (WidgetTester tester) async {
      final _PushBridge bridge = _PushBridge(list: _listFrame());
      final BridgeConnectionController controller = await _connectedController(
        bridge,
      );

      await _mountAssistantPage(tester, controller);
      expect(find.byType(DispatchSessionCard), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      bridge.push(_listFrame(running: <String>{'w-1'}));
      // 广播流投递是异步事件：pump 两次让「投递 → 控制器落盘 → 页面重建」走完
      await tester.pump();
      await tester.pump();

      expect(controller.runningSessionIds, <String>{'w-1'});
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('runningIds 被清空后派活卡不再转圈', (WidgetTester tester) async {
      final _PushBridge bridge = _PushBridge(
        list: _listFrame(running: <String>{'w-1'}),
      );
      final BridgeConnectionController controller = await _connectedController(
        bridge,
      );

      await _mountAssistantPage(tester, controller);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // 宿主那边任务已结束：重推的列表帧不再包含该 sid
      bridge.push(_listFrame());
      await tester.pump();
      await tester.pump();

      expect(controller.runningSessionIds, isEmpty);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    test('无在途请求时收到列表帧：落盘不报错', () async {
      final _PushBridge bridge = _PushBridge(list: _listFrame());
      final BridgeConnectionController controller = await _connectedController(
        bridge,
      );
      expect(controller.runningSessionIds, isEmpty);

      bridge.push(_listFrame(running: <String>{'w-1'}));
      await Future<void>.delayed(Duration.zero);

      expect(controller.runningSessionIds, <String>{'w-1'});
      // 只是旁听更新：连接状态与错误面都不该被这帧改写
      expect(controller.status, BridgeConnectionStatus.connected);
      expect(controller.error, isNull);
    });

    test('有在途 requestSessionList 时，主动帧不被当作该请求的应答', () async {
      final _PushBridge bridge = _PushBridge(list: _listFrame());
      final BridgeConnectionController controller = await _connectedController(
        bridge,
      );
      bridge.holdNextList = true;
      bool refreshed = false;
      final Future<void> refresh = controller.refreshSessions().whenComplete(
        () => refreshed = true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(refreshed, isFalse, reason: '回执未到，请求不应提前完成');

      bridge.push(_listFrame(running: <String>{'w-1'}));
      await Future<void>.delayed(Duration.zero);
      // 主动帧只走分发层：数据立即落盘，但不兑现任何在途请求
      expect(controller.runningSessionIds, <String>{'w-1'});
      expect(refreshed, isFalse, reason: '主动帧不是任何在途请求的应答');

      // 真正的应答随后到达：最终事实以它为准
      await bridge.release(_listFrame());
      await refresh;
      expect(refreshed, isTrue);
      expect(controller.runningSessionIds, isEmpty);
    });
  });
}
