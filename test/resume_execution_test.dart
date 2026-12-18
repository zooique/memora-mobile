// 手机端「继续」（解暂停）出口测试（2026-12-18，台账 `REMOTE-PAUSE-RESUME-1`）
//
// 契约真源（主仓宿主，已存在，本轮不改）：
//   - `remoteCommandParse.ts` 的 `resume` 分支：业务命令（解暂停），无载荷，只按 `sid` 定址；
//     与 ctl 帧 `t:'resume'`（水位恢复）同名不同义；
//   - `remoteCommandPolicy` 的 `resume` 行：仅 `waiting-pause` 放行；`waiting-ask` → `stale_phase`；
//     `idle` / `running` / `confirm-pending` → `already_resumed`（**幂等成功**，不是错误）；
//   - `remoteCommandRouter`：`resume` 落 `handleInput({kind:'resume'})`，成功不回 ack。
//
// 相位真源：宿主 `shared/turnProjection.ts.deriveTurnState` 把暂停折成
// `{ phase:'waiting', reason:'pause', pausePending?:true }` —— 快照与状态增量下发的都是
// **原始 TurnState**，不是 `RemotePhase` 的 `waiting-pause` 词，故暂停事实必须在手机侧派生。
//
// 本测试锁定五件事：
//   1. 上行帧形状（`cmd.kind:'resume'`，不带 `p`）+ fail-fast；
//   2. `pauseFactsOf` 四组派生（真暂停 / 申请在途 / 问答挂起 / 非 waiting）；
//   3. 快照与状态增量两条路径都更新暂停事实；申请在途不给「继续」按钮；
//   4. 点继续只发帧、不做乐观相位变更；
//   5. `stale_phase` 走专用文案；`already_resumed` 按幂等成功处理（不弹错 + 重拉一次）。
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

/// 造一条状态增量帧（`p.kind:'status'`，`state` 是原始 `TurnState`）。
WireFrame _statusDelta({
  required String sid,
  required Map<String, Object?> state,
}) {
  return parseFrame(
    jsonEncode(<String, Object?>{
      't': 'evt',
      'ch': 'events',
      'sid': sid,
      'seq': 1,
      'kind': 'delta',
      'p': <String, Object?>{'kind': 'status', 'state': state},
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
    test('resume：cmd 封套 + 无载荷（宿主 `p` 一律忽略）', () {
      final String json = buildResumeExecutionCommandFrame(
        rid: 'r-1',
        sid: 's-1',
      ).toWireJson();
      final Map<String, Object?> decoded =
          jsonDecode(json) as Map<String, Object?>;
      expect(decoded['t'], 'cmd');
      expect(decoded['ch'], 'cmd');
      expect(decoded['kind'], 'resume');
      expect(decoded['sid'], 's-1');
      expect(decoded['rid'], 'r-1');
      expect(decoded.containsKey('p'), isFalse);
    });

    test('rid / sid 空 fail-fast（宿主会判坏帧断连）', () {
      expect(
        () => buildResumeExecutionCommandFrame(rid: '', sid: 's-1'),
        throwsArgumentError,
      );
      expect(
        () => buildResumeExecutionCommandFrame(rid: 'r-1', sid: ''),
        throwsArgumentError,
      );
    });
  });

  group('暂停事实派生（pauseFactsOf）', () {
    test('reason=pause 且无 pausePending ⇒ 真挂起', () {
      final ({bool paused, bool pausePending}) facts = pauseFactsOf(
        <String, Object?>{'phase': 'waiting', 'reason': 'pause'},
      );
      expect(facts.paused, isTrue);
      expect(facts.pausePending, isFalse);
    });

    test('带 pausePending ⇒ 申请在途，不算可继续', () {
      final ({bool paused, bool pausePending}) facts = pauseFactsOf(
        <String, Object?>{
          'phase': 'waiting',
          'reason': 'pause',
          'pausePending': true,
        },
      );
      expect(facts.paused, isFalse);
      expect(facts.pausePending, isTrue);
    });

    test('reason=ask 是问答挂起，不是暂停', () {
      final ({bool paused, bool pausePending}) facts = pauseFactsOf(
        <String, Object?>{
          'phase': 'waiting',
          'reason': 'ask',
          'questions': <Object?>[],
        },
      );
      expect(facts.paused, isFalse);
      expect(facts.pausePending, isFalse);
    });

    test('非 waiting 相位一律不是暂停', () {
      for (final String phase in <String>['idle', 'running', 'settled']) {
        final ({bool paused, bool pausePending}) facts = pauseFactsOf(
          <String, Object?>{'phase': phase},
        );
        expect(facts.paused, isFalse, reason: phase);
        expect(facts.pausePending, isFalse, reason: phase);
      }
    });
  });

  group('暂停事实随帧更新', () {
    testWidgets('快照 reason=pause ⇒ 相位条显示已暂停 + 出「继续」', (
      WidgetTester tester,
    ) async {
      final _ResumeBridge bridge = _ResumeBridge(
        state: <String, Object?>{'phase': 'waiting', 'reason': 'pause'},
      );
      final controller = await _boot(tester, bridge, 'work-1');

      expect(controller.activeView!.paused, isTrue);
      expect(controller.activeView!.canResume, isTrue);
      expect(find.text('已暂停'), findsOneWidget);
      // 「继续」的措辞不能与「等待输入」混同——用户得知道它在停着、且能推进
      expect(find.text('继续'), findsOneWidget);
    });

    testWidgets('状态增量退出暂停：paused → false，按钮消失', (WidgetTester tester) async {
      final _ResumeBridge bridge = _ResumeBridge(
        state: <String, Object?>{'phase': 'waiting', 'reason': 'pause'},
      );
      final controller = await _boot(tester, bridge, 'work-1');
      expect(find.text('继续'), findsOneWidget);

      bridge.emit(
        _statusDelta(
          sid: 'work-1',
          state: <String, Object?>{'phase': 'running'},
        ),
      );
      await tester.pumpAndSettle();

      expect(controller.activeView!.paused, isFalse);
      expect(find.text('继续'), findsNothing);
      expect(find.text('生成中'), findsOneWidget);
    });

    testWidgets('pausePending 时显示「正在暂停…」且不给继续按钮', (WidgetTester tester) async {
      final _ResumeBridge bridge = _ResumeBridge(
        state: <String, Object?>{
          'phase': 'waiting',
          'reason': 'pause',
          'pausePending': true,
        },
      );
      final controller = await _boot(tester, bridge, 'work-1');

      expect(controller.activeView!.canResume, isFalse);
      expect(find.text('正在暂停…'), findsOneWidget);
      // 申请在途时点继续只会撞 already_resumed，按不动的按钮比不给更糟
      expect(find.text('继续'), findsNothing);
    });

    testWidgets('非当前会话的状态增量不改本会话暂停事实', (WidgetTester tester) async {
      final _ResumeBridge bridge = _ResumeBridge(
        state: <String, Object?>{'phase': 'waiting', 'reason': 'pause'},
      );
      final controller = await _boot(tester, bridge, 'work-1');

      bridge.emit(
        _statusDelta(
          sid: 'other',
          state: <String, Object?>{'phase': 'running'},
        ),
      );
      await tester.pumpAndSettle();

      expect(controller.activeView!.paused, isTrue);
    });
  });

  group('继续的出口与回执', () {
    testWidgets('点继续发 cmd.kind:resume，且不做乐观相位变更', (WidgetTester tester) async {
      final _ResumeBridge bridge = _ResumeBridge(
        state: <String, Object?>{'phase': 'waiting', 'reason': 'pause'},
      );
      final controller = await _boot(tester, bridge, 'work-1');

      await tester.tap(find.text('继续'));
      await tester.pump();

      expect(bridge.sent, hasLength(1));
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'resume');
      expect(sent['sid'], 'work-1');
      expect(sent.containsKey('p'), isFalse);
      // 宿主成功不回 ack：界面等相位帧，不许自己先改成运行中
      expect(controller.activeView!.paused, isTrue);
      expect(find.text('继续'), findsOneWidget);
    });

    testWidgets('stale_phase：换成「先回答问题」专用文案', (WidgetTester tester) async {
      final _ResumeBridge bridge = _ResumeBridge(
        state: <String, Object?>{'phase': 'waiting', 'reason': 'pause'},
      );
      final controller = await _boot(tester, bridge, 'work-1');

      await tester.tap(find.text('继续'));
      await tester.pump();
      final String rid =
          (jsonDecode(bridge.sent.single) as Map<String, Object?>)['rid']!
              as String;

      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'stale_phase'));
      await tester.pumpAndSettle();

      expect(controller.activeView!.error, resumeStalePhaseNotice);
      expect(find.text(resumeStalePhaseNotice), findsOneWidget);
      // 相位不对不靠重拉解决（重拉也还是 waiting-ask），只提示
      expect(bridge.subscribeCount, 1);
    });

    testWidgets('already_resumed：按幂等成功处理，不弹错但重拉一次纠正视图', (
      WidgetTester tester,
    ) async {
      final _ResumeBridge bridge = _ResumeBridge(
        state: <String, Object?>{'phase': 'waiting', 'reason': 'pause'},
      );
      final controller = await _boot(tester, bridge, 'work-1');

      await tester.tap(find.text('继续'));
      await tester.pump();
      final String rid =
          (jsonDecode(bridge.sent.single) as Map<String, Object?>)['rid']!
              as String;

      // PC 那边其实已经不在暂停态：宿主把快照改成 running 再回 already_resumed
      bridge.state = <String, Object?>{'phase': 'running'};
      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'already_resumed'));
      await tester.pumpAndSettle();

      expect(bridge.subscribeCount, 2);
      expect(controller.activeView!.error, isNull);
      expect(controller.activeView!.paused, isFalse);
      expect(find.text('生成中'), findsOneWidget);
    });
  });
}

/// 建一条「已连接 + 当前会话」的控制器并挂上页面。
Future<BridgeConnectionController> _boot(
  WidgetTester tester,
  _ResumeBridge bridge,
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

/// 假桥：`subscribe` 按 [state] 回快照并计数（重拉判据靠它），`sendRaw` 记录上行帧。
final class _ResumeBridge implements RemoteBridge {
  _ResumeBridge({required this.state});

  /// 下一次 `subscribe` 返回的快照里的 `TurnState`（测试可改）。
  Map<String, Object?> state;

  /// `subscribe` 被调用次数（`already_resumed` 的「静默重拉」判据）。
  int subscribeCount = 0;

  /// 已发出的上行帧原文。
  final List<String> sent = <String>[];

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
    return parseFrame(
          jsonEncode(<String, Object?>{
            't': 'evt',
            'ch': 'events',
            'sid': sid,
            'seq': 0,
            'kind': 'snapshot',
            'p': <String, Object?>{
              'state': state,
              'pendingQueue': <Object?>[],
              'rounds': <Object?>[],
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
