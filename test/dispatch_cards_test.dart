// 宝对话流派活卡测试（2026-11-30）
//
// 锁定五件事（与 PC `dispatchSessionCard.ts` / `processEventText.ts` 同口径）：
//  1. 契约解析：`session_list_ok` 的 `dispatchedSessions` / `runningIds` 可选键，
//     旧帧缺键降级为空（不显示派活卡 / 运行态）；
//  2. 锚点去重：身份 = `(sid, roundId)`；create 的 sid 取回执摘要，send 取 tool_start.args，
//     只有业务已受理（内核 ok + 摘要 ok:true）才算；
//  3. 同一会话两轮派活 = 两张卡各钉各轮；拼不出锚点（事件被裁剪 / 轮不在窗口）落流尾；
//  4. 点击卡片本地导航到目标会话，并带上派活原文做轮次定位；
//  5. 普通工作会话页不渲染派活卡。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/dispatch_cards.dart';
import 'package:memora_mobile/src/ui/dispatch_session_card.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 造一条工具开始事件（args 按宿主的 JSON 字符串形态下发）。
Map<String, Object?> _toolStart(
  String callId,
  String name,
  Map<String, Object?> args,
) {
  return <String, Object?>{
    'type': 'tool_start',
    'seq': 1,
    'ts': '2026-11-30T10:00:00.000Z',
    'payload': <String, Object?>{
      'toolCallId': callId,
      'name': name,
      'args': jsonEncode(args),
    },
  };
}

/// 造一条工具回执事件（`ok` = 内核执行成败，summary = 业务回执文本）。
Map<String, Object?> _toolResult(
  String callId,
  String name, {
  bool ok = true,
  String summary = '{"ok":true}',
}) {
  return <String, Object?>{
    'type': 'tool_result',
    'seq': 2,
    'ts': '2026-11-30T10:00:01.000Z',
    'payload': <String, Object?>{
      'toolCallId': callId,
      'name': name,
      'ok': ok,
      'summary': summary,
    },
  };
}

/// 造一轮快照轮（只填派活解析与渲染所需字段）。
Map<String, Object?> _round(
  String id, {
  List<Object?> events = const <Object?>[],
  String userText = '',
}) {
  return <String, Object?>{
    'id': id,
    'status': 'settled',
    'userMessage': <String, Object?>{'content': userText},
    'assistantMessage': <String, Object?>{'content': '好的'},
    'processEvents': events,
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
Widget _host(BridgeConnectionController controller, String sid, {String? focusText}) {
  return MaterialApp(
    home: SessionDetailPage(
      controller: controller,
      sid: sid,
      title: sid == 'assist-1' ? 'Memora 宝' : '工作会话',
      initialFocusText: focusText,
    ),
  );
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
            <String, Object?>{
              'sid': 'w-1',
              'title': '工作会话',
              'via': 'create',
            },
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

  group('锚点解析', () {
    test('create 的 sid 取回执摘要、send 的 sid 取入参，且按 (sid, roundId) 去重', () {
      final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
        _round(
          'r1',
          userText: '写第一章',
          events: <Object?>[
            _toolStart('c1', CREATE_SESSION_TOOL_NAME, <String, Object?>{
              'text': '写第一章',
            }),
            // 宿主可能重发同一条回执：同一身份只算一次
            _toolResult(
              'c1',
              CREATE_SESSION_TOOL_NAME,
              summary: '{"ok":true,"sid":"w-1"}',
            ),
            _toolResult(
              'c1',
              CREATE_SESSION_TOOL_NAME,
              summary: '{"ok":true,"sid":"w-1"}',
            ),
          ],
        ),
        _round(
          'r2',
          events: <Object?>[
            _toolStart('c2', SEND_TO_SESSION_TOOL_NAME, <String, Object?>{
              'sid': 'w-2',
              'text': '接着写',
            }),
            _toolResult('c2', SEND_TO_SESSION_TOOL_NAME),
          ],
        ),
      ];
      final List<DispatchAnchor> anchors = dispatchAnchorsFromRounds(rounds);
      expect(
        anchors.map((DispatchAnchor a) => '${a.sid}@${a.roundId}'),
        <String>['w-1@r1', 'w-2@r2'],
      );
      expect(anchors.first.text, '写第一章');
      expect(anchors.first.via, 'create');
      expect(anchors.last.via, 'delegate');
      expect(parseCreateSessionSid('{"ok":true,"sid":"2026-11-30-x"}'),
          '2026-11-30-x');
      expect(parseCreateSessionSid('{"ok":true}'), isNull);
    });

    test('业务未受理（摘要 ok:false）不出锚点——内核 ok 不等于业务受理', () {
      final List<DispatchAnchor> anchors = dispatchAnchorsFromRounds(
        <Map<String, Object?>>[
          _round(
            'r1',
            events: <Object?>[
              _toolStart('c1', SEND_TO_SESSION_TOOL_NAME, <String, Object?>{
                'sid': 'w-1',
                'text': '派活',
              }),
              _toolResult(
                'c1',
                SEND_TO_SESSION_TOOL_NAME,
                summary: '{"ok":false,"code":"E_BUSY"}',
              ),
            ],
          ),
        ],
      );
      expect(anchors, isEmpty);
    });
  });

  group('时间线排布', () {
    test('同一会话两轮派活出两张各钉各轮；无锚点会话落流尾并带运行态', () {
      final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
        _round(
          'r1',
          events: <Object?>[
            _toolStart('c1', CREATE_SESSION_TOOL_NAME, <String, Object?>{
              'text': '第一次',
            }),
            _toolResult(
              'c1',
              CREATE_SESSION_TOOL_NAME,
              summary: '{"ok":true,"sid":"w-1"}',
            ),
          ],
        ),
        _round(
          'r2',
          events: <Object?>[
            _toolStart('c2', SEND_TO_SESSION_TOOL_NAME, <String, Object?>{
              'sid': 'w-1',
              'text': '第二次',
            }),
            _toolResult('c2', SEND_TO_SESSION_TOOL_NAME),
          ],
        ),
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
      final DispatchCardItem tail =
          items.last as DispatchCardItem;
      expect(tail.card.title, 'w-2', reason: '查不到标题必须回落 sid');
      expect(tail.card.running, isTrue, reason: '运行态只认 runningIds');
      expect(tail.card.text, isNull);
    });

    test('锚点轮不在当前快照窗口（60 轮裁剪）：卡落流尾，不消失', () {
      // 只有 r9 在当前窗口；锚点属于已被裁掉的 r1。
      final List<Map<String, Object?>> rounds = <Map<String, Object?>>[
        _round('r9'),
      ];
      final List<DispatchTimelineItem> items = buildDispatchTimeline(
        rounds: rounds,
        dispatchedSessions: const <DispatchedSession>[
          DispatchedSession(sid: 'w-1', title: '', via: 'create'),
        ],
        runningIds: const <String>{},
        titleFor: (String sid) => sid,
      );
      expect(items.length, 2);
      expect(items.first, isA<DispatchRoundItem>());
      final DispatchCardItem card = items.last as DispatchCardItem;
      expect(card.card.roundId, isNull);
      expect(card.card.sid, 'w-1');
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
      final BridgeConnectionController controller =
          BridgeConnectionController(store: null);
      controller.assistantSid = 'assist-1';
      controller.sessions = <SessionSummary>[_session('w-1')];
      controller.dispatchedSessions = const <DispatchedSession>[
        DispatchedSession(sid: 'w-1', title: '工作一', via: 'create'),
      ];
      // 运行中小圆点是无限动画：本用例只验导航，故不置运行态（pumpAndSettle 才可收敛）。
      controller.runningSessionIds = const <String>{};

      await tester.pumpWidget(_host(controller, 'assist-1'));
      await tester.pump();

      // 模拟订阅快照落地：宝会话里有一轮成功 create_session。
      controller.activeView = SessionView(
        sid: 'assist-1',
        phase: 'settled',
        rounds: <Map<String, Object?>>[
          _round(
            'r1',
            userText: '帮我开个会话写第一章',
            events: <Object?>[
              _toolStart('c1', CREATE_SESSION_TOOL_NAME, <String, Object?>{
                'text': '写第一章',
              }),
              _toolResult(
                'c1',
                CREATE_SESSION_TOOL_NAME,
                summary: '{"ok":true,"sid":"w-1"}',
              ),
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
      expect(
        pages.single.initialFocusText,
        '写第一章',
        reason: '目标页必须带派活原文做轮次定位',
      );
    });

    testWidgets('普通工作会话页不渲染派活卡', (WidgetTester tester) async {
      final BridgeConnectionController controller =
          BridgeConnectionController(store: null);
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
            events: <Object?>[
              _toolStart('c1', CREATE_SESSION_TOOL_NAME, <String, Object?>{
                'text': '写第一章',
              }),
              _toolResult(
                'c1',
                CREATE_SESSION_TOOL_NAME,
                summary: '{"ok":true,"sid":"w-1"}',
              ),
            ],
          ),
        ],
      );
      controller.notifyListeners();
      await tester.pump();

      expect(find.byType(DispatchSessionCard), findsNothing);
    });
  });
}
