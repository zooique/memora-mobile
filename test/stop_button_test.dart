// 手机端工作会话「停止」入口测试（2026-11-30）
//
// 契约真源（主仓宿主）：
//   - `remoteBridgeProtocol.ts` 的 `CmdFrame`：`p` 可省略，`stop` 无业务载荷；
//   - `remoteCommandParse.ts` 的 `stop` 分支：只看 `sid`，载荷一律忽略；
//   - `remoteCommandRouter.routeStopCommand`：`stop` 列恒放行，`settled` 幂等成功、
//     `not-here` → `no_session`；宿主成功**不回 ack**，只推一次相位更新。
//
// 本测试锁定手机侧可离线验证的五件事：
//   1. 上行帧形状（`cmd` + `kind:'stop'` + `sid`，不带 `p`）；
//   2. 相位 → 按钮显隐矩阵（唯一判据 = 订阅来的 `view.phase`）；
//   3. 三种宿主反应：`ok` 静默等相位、`no_session` 本窗口文案、`forbidden` 既有权限文案；
//   4. 本地防连点（同一轮只发一次，相位变化 / 3s 兜底后恢复）；
//   5. 形态门：停止键只出现在工作会话；宝会话（`_sid == assistantSid`）恒不显示——
//      宿主宝形态是脱手模型（`turnUiState` 的 assistant 分支无停止语义），手机不分叉。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 停止键的锚点（按 key 找，避免和多处 `Icons.stop` 混淆）。
const ValueKey<String> _stopKey = ValueKey<String>('session-stop-button');

/// 配对档案（连接控制器只读它取端点 / 身份，测试不真的建 TLS）。
const PairingProfile _profile = PairingProfile(
  host: '192.168.1.9',
  port: 41234,
  serverCertDerBase64: 'AAA',
  phoneFp: 'AAAA',
  deviceName: '测试机',
  clientCertPem: '-----BEGIN CERTIFICATE-----\nAA\n-----END CERTIFICATE-----\n',
  clientKeyPem: '-----BEGIN PRIVATE KEY-----\nAA\n-----END PRIVATE KEY-----\n',
  pairedAt: 0,
);

/// 页面宿主（真实会话；标题按 sid 粗分，不影响停止判据）。
Widget _host(BridgeConnectionController controller, String sid) {
  return MaterialApp(
    home: SessionDetailPage(
      controller: controller,
      sid: sid,
      title: sid == 'assist-1' ? 'Memora 宝' : '工作会话',
    ),
  );
}

/// 造一条状态增量帧（宿主 `buildStatusDeltaFrame` 的形状）。
WireFrame _statusDelta(String sid, String phase) {
  return parseFrame(
    jsonEncode(<String, Object?>{
      't': 'evt',
      'ch': 'events',
      'sid': sid,
      'seq': 1,
      'kind': 'delta',
      'p': <String, Object?>{
        'kind': 'status',
        'state': <String, Object?>{'phase': phase},
      },
    }),
  );
}

/// 造一条命令错误帧（宿主 `err` 封套）。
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
  group('stop 上行帧契约', () {
    test('cmd 封套 + sid 定址 + 无业务载荷（宿主 p 可省略）', () {
      final String json = buildStopCommandFrame(
        rid: 'r-1',
        sid: 's-1',
      ).toWireJson();
      final Map<String, Object?> decoded =
          jsonDecode(json) as Map<String, Object?>;
      expect(decoded['t'], 'cmd');
      expect(decoded['ch'], 'cmd');
      expect(decoded['rid'], 'r-1');
      expect(decoded['sid'], 's-1');
      expect(decoded['kind'], 'stop');
      // 宿主 `parseCommand('stop', p)` 忽略载荷；手机不造「第二套停止条件」的假象
      expect(decoded.containsKey('p'), isFalse);
    });

    test('rid / sid 空串 fail-fast（宿主会判坏帧断连）', () {
      expect(
        () => buildStopCommandFrame(rid: '', sid: 's-1'),
        throwsArgumentError,
      );
      expect(
        () => buildStopCommandFrame(rid: 'r-1', sid: ''),
        throwsArgumentError,
      );
    });
  });

  group('相位 → 停止键显隐矩阵（只认 view.phase）', () {
    // 为什么把 waiting-ask / waiting-pause 也算可停：快照词表只有 waiting，
    // 状态增量词表会拆成这两个；同一逻辑态不能因帧来源不同而显隐不同。
    const Map<String, bool> cases = <String, bool>{
      'running': true,
      'waiting': true,
      'waiting-ask': true,
      'waiting-pause': true,
      'confirm-pending': false, // 宿主停不彻底，审批条目会挂到回答 / 30 分钟超时
      'idle': false,
      'settled': false,
      'loading': false, // 未知相位不猜可停
    };

    for (final MapEntry<String, bool> item in cases.entries) {
      testWidgets('phase=${item.key} → 停止键${item.value ? '显示' : '隐藏'}', (
        WidgetTester tester,
      ) async {
        final BridgeConnectionController controller =
            BridgeConnectionController(store: null);
        await tester.pumpWidget(_host(controller, 's-1'));
        await tester.pump();

        controller.activeView = SessionView(
          sid: 's-1',
          phase: item.key,
          rounds: <Map<String, Object?>>[],
        );
        controller.notifyListeners();
        await tester.pump();

        expect(
          find.byKey(_stopKey),
          item.value ? findsOneWidget : findsNothing,
        );
        // 停止键占用发送位：可停时发送图标必须让位，反之仍在（按原判据禁用）
        expect(
          find.byIcon(Icons.send),
          item.value ? findsNothing : findsOneWidget,
        );
      });
    }
  });

  group('点击停止：三种宿主反应', () {
    testWidgets('ok：静默不弹提示、不乐观改相位，相位帧到达后按钮消失', (WidgetTester tester) async {
      final _StopBridge bridge = _StopBridge();
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        's-1',
      );

      await tester.tap(find.byKey(_stopKey));
      await tester.pump();

      // 只发一帧 stop，且没有成功提示 / 红色错误条
      expect(bridge.sent, hasLength(1));
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'stop');
      expect(sent['sid'], 's-1');
      expect(controller.activeView!.phase, 'running', reason: '不乐观改相位，真源仍是宿主帧');
      expect(controller.activeView!.error, isNull);

      // 宿主受理后推 settled：按钮随相位消失，发送键回归
      bridge.emit(_statusDelta('s-1', 'settled'));
      await tester.pump();
      expect(find.byKey(_stopKey), findsNothing);
      expect(find.byIcon(Icons.send), findsOneWidget);
    });

    testWidgets('no_session：提示「本窗口没有这个会话在运行」', (WidgetTester tester) async {
      final _StopBridge bridge = _StopBridge();
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        's-1',
      );

      await tester.tap(find.byKey(_stopKey));
      await tester.pump();
      final String rid =
          (jsonDecode(bridge.sent.single) as Map<String, Object?>)['rid']!
              as String;

      bridge.emit(_errFrame(rid: rid, sid: 's-1', code: 'no_session'));
      await tester.pump();

      expect(controller.activeView!.error, stopNoSessionNotice);
      expect(find.text(stopNoSessionNotice), findsOneWidget);
      // 没有把相位改成已停：会话是否还在跑仍由宿主帧决定
      expect(controller.activeView!.phase, 'running');
    });

    testWidgets('forbidden：沿用既有权限文案', (WidgetTester tester) async {
      final _StopBridge bridge = _StopBridge();
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        's-1',
      );

      await tester.tap(find.byKey(_stopKey));
      await tester.pump();
      final String rid =
          (jsonDecode(bridge.sent.single) as Map<String, Object?>)['rid']!
              as String;

      bridge.emit(_errFrame(rid: rid, sid: 's-1', code: 'forbidden'));
      await tester.pump();

      final String expected = describeRemoteCode('forbidden', null);
      expect(controller.activeView!.error, expected);
      expect(find.text(expected), findsOneWidget);
    });
  });

  group('连点防抖', () {
    testWidgets('同一轮只发一次；3s 兜底后可重试', (WidgetTester tester) async {
      final _StopBridge bridge = _StopBridge();
      await _boot(tester, bridge, 's-1');

      await tester.tap(find.byKey(_stopKey));
      await tester.pump();
      // 第一次点击后按钮暂时禁用（本地标记），第二次点击不得再发帧
      final IconButton button = tester.widget<IconButton>(find.byKey(_stopKey));
      expect(button.onPressed, isNull);

      await tester.tap(find.byKey(_stopKey), warnIfMissed: false);
      await tester.pump();
      expect(bridge.sent, hasLength(1));

      // 宿主不推相位时的兜底：3s 后恢复可点（相位仍可停）
      await tester.pump(const Duration(seconds: 4));
      await tester.tap(find.byKey(_stopKey));
      await tester.pump();
      expect(bridge.sent, hasLength(2));
    });
  });

  group('形态门：停止键只属于工作会话', () {
    // 宿主 `turnUiState.deriveButtonSemantics` 的 assistant 分支恒 `pause:null`：
    // 宝形态是「发送即脱手」的微信心智，没有停止入口。手机必须同语义，不能按相位一律出停止键。
    const List<String> stoppablePhases = <String>[
      'running',
      'waiting',
      'waiting-ask',
      'waiting-pause',
    ];

    for (final String phase in stoppablePhases) {
      testWidgets('宝会话 phase=$phase：无停止键，发送位仍在（不可发时禁用）', (
        WidgetTester tester,
      ) async {
        final BridgeConnectionController controller =
            BridgeConnectionController(store: null);
        // 先声明助手会话指针，再挂页面：页面按 `_sid == assistantSid` 判形态
        controller.assistantSid = 'assist-1';
        await tester.pumpWidget(_host(controller, 'assist-1'));
        await tester.pump();

        controller.activeView = SessionView(
          sid: 'assist-1',
          phase: phase,
          rounds: <Map<String, Object?>>[],
        );
        controller.notifyListeners();
        await tester.pump();

        expect(find.byKey(_stopKey), findsNothing, reason: '宝会话不渲染停止键');
        // 发送位保留（运行中不可发 → 禁用，但语义仍是发送，不是停止）
        expect(find.byIcon(Icons.send), findsOneWidget);
        final IconButton sendButton = tester.widget<IconButton>(
          find.ancestor(
            of: find.byIcon(Icons.send),
            matching: find.byType(IconButton),
          ),
        );
        expect(sendButton.onPressed, isNull);
      });
    }

    // 工作会话同一相位仍出停止键：防止「宝不显示」被误改成「都不显示」
    for (final String phase in stoppablePhases) {
      testWidgets('工作会话 phase=$phase：仍渲染停止键', (WidgetTester tester) async {
        final BridgeConnectionController controller =
            BridgeConnectionController(store: null);
        // assistantSid 指向另一条会话 ⇒ 本页是工作会话
        controller.assistantSid = 'assist-1';
        await tester.pumpWidget(_host(controller, 'work-1'));
        await tester.pump();

        controller.activeView = SessionView(
          sid: 'work-1',
          phase: phase,
          rounds: <Map<String, Object?>>[],
        );
        controller.notifyListeners();
        await tester.pump();

        expect(find.byKey(_stopKey), findsOneWidget);
        expect(find.byIcon(Icons.send), findsNothing);
      });
    }
  });

  group('工作会话停止帧', () {
    testWidgets('work-1：停止帧带本会话 sid', (WidgetTester tester) async {
      final _StopBridge bridge = _StopBridge();
      await _boot(tester, bridge, 'work-1');

      expect(find.byKey(_stopKey), findsOneWidget);
      await tester.tap(find.byKey(_stopKey));
      await tester.pump();

      expect(bridge.sent, hasLength(1));
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'stop');
      expect(sent['sid'], 'work-1');
    });
  });
}

/// 建一条「已连接 + 当前会话 running」的控制器，并挂上页面。
Future<BridgeConnectionController> _boot(
  WidgetTester tester,
  _StopBridge bridge,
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

/// 假桥：open / 列表直接成功，`subscribe` 回一份 running 快照，`sendRaw` 记录上行帧。
///
/// 只实现停止链路实际用到的面；其余能力抛 [UnimplementedError]（与本测试无关）。
final class _StopBridge implements RemoteBridge {
  /// 已发出的上行帧原文（组装顺序）。
  final List<String> sent = <String>[];

  /// 下行帧流（测试用它注入 err / status 帧，模拟宿主反应）。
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
