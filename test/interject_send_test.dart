// 手机端运行中发送（插话）测试（2026-11-30）
//
// 契约真源（主仓宿主）：
//   - `remoteCommandParse.ts` 的 `interject` 分支：载荷只取 `p.text`，空正文按写坏断连；
//   - `remoteCommandPolicy.ts` 的真值表：`interject` 只放行 `running` / `confirm-pending`，
//     其余相位回 `stale_phase`；
//   - `remoteCommandRouter.routeInterjectCommand`：`queued` / `queued-unpersisted` → `ok`，
//     `rejected-limit` → `busy`，`not-running` → `not_running`，`not-here` → `no_session`；
//   - `remoteBridge.handleCommand`：受理**不回 ack**，只回推该会话更新；拒绝才回 `err`。
//
// 本测试锁定手机侧可离线验证的五件事：
//   1. 上行帧形状（`cmd` + `kind:'interject'` + `sid` + `p.text`）；
//   2. 运行中空输入 = 工作会话停止键（宝会话无停止键）；有文本 = 发送键；
//   3. 运行中发送走 `interject`（宝会话同样可发），非运行态仍走普通 `send`；
//   4. 五种返回码的界面反应：`ok` 静默、`not_running` / `stale_phase` 专用文案、
//      `no_session` / `forbidden` 沿用既有翻译；
//   5. 不做乐观插入：插话后轮次列表不变，相位仍由宿主帧决定。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 发送键锚点（与停止键分开，避免按图标找时互相干扰）。
const ValueKey<String> _sendKey = ValueKey<String>('session-send-button');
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

/// 页面宿主。
Widget _host(BridgeConnectionController controller, String sid) {
  return MaterialApp(
    home: SessionDetailPage(
      controller: controller,
      sid: sid,
      title: sid == 'assist-1' ? 'Memora 宝' : '工作会话',
    ),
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
  group('interject 上行帧契约', () {
    test('cmd 封套 + sid 定址 + p.text（宿主只认这一个载荷键）', () {
      final String json = buildInterjectCommandFrame(
        rid: 'r-1',
        sid: 's-1',
        text: '  补充  ',
      ).toWireJson();
      final Map<String, Object?> decoded =
          jsonDecode(json) as Map<String, Object?>;
      expect(decoded['t'], 'cmd');
      expect(decoded['ch'], 'cmd');
      expect(decoded['rid'], 'r-1');
      expect(decoded['sid'], 's-1');
      expect(decoded['kind'], 'interject');
      // 正文原样搬运：宿主 `toInputMessage` 不 trim，手机也不该擅自改用户文本
      expect(decoded['p'], <String, Object?>{'text': '  补充  '});
    });

    test('rid / sid / 纯空白正文 fail-fast（宿主会判坏帧断连）', () {
      expect(
        () => buildInterjectCommandFrame(rid: '', sid: 's-1', text: '补充'),
        throwsArgumentError,
      );
      expect(
        () => buildInterjectCommandFrame(rid: 'r-1', sid: '', text: '补充'),
        throwsArgumentError,
      );
      expect(
        () => buildInterjectCommandFrame(rid: 'r-1', sid: 's-1', text: '  \n'),
        throwsArgumentError,
      );
    });
  });

  group('运行中输入语义', () {
    testWidgets('工作会话空输入 → 停止键、发送键让位，输入框仍可编辑', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        'work-1',
      );

      expect(find.byKey(_stopKey), findsOneWidget);
      expect(find.byKey(_sendKey), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
      expect(controller.activeView!.phase, 'running');
    });

    testWidgets('工作会话有文本 → 发送键（停止键让位）', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      await _boot(tester, bridge, 'work-1');

      await tester.enterText(find.byType(TextField), '补充一句');
      await tester.pump();

      expect(find.byKey(_sendKey), findsOneWidget);
      expect(find.byKey(_stopKey), findsNothing);
      final IconButton send = tester.widget<IconButton>(find.byKey(_sendKey));
      expect(send.onPressed, isNotNull);
    });

    testWidgets('宝会话运行中：无停止键，空输入发送禁用、有文本可发', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      await _boot(tester, bridge, 'assist-1', assistantSid: 'assist-1');

      expect(find.byKey(_stopKey), findsNothing);
      expect(find.byKey(_sendKey), findsOneWidget);
      expect(
        tester.widget<IconButton>(find.byKey(_sendKey)).onPressed,
        isNull,
        reason: '空输入没有可插话的正文',
      );

      await tester.enterText(find.byType(TextField), '宝，补充一句');
      await tester.pump();
      expect(
        tester.widget<IconButton>(find.byKey(_sendKey)).onPressed,
        isNotNull,
      );
    });

    testWidgets('工作会话运行中发送 → interject 帧，不乐观插入轮次', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        'work-1',
      );

      await _sendText(tester, bridge, '补充一句');

      expect(bridge.sent, hasLength(1));
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'interject');
      expect(sent['sid'], 'work-1');
      expect(sent['p'], <String, Object?>{'text': '补充一句'});

      // 输入清空后回到「空输入 = 停止」；相位与轮次都不由手机乐观改写
      expect(controller.activeView!.phase, 'running');
      expect(controller.activeView!.rounds, isEmpty);
      expect(controller.activeView!.error, isNull);
      expect(find.byKey(_stopKey), findsOneWidget);
    });

    testWidgets('宝会话运行中发送走 interject 帧', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      await _boot(tester, bridge, 'assist-1', assistantSid: 'assist-1');

      await _sendText(tester, bridge, '宝，补充一句');

      expect(bridge.sent, hasLength(1));
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'interject');
      expect(sent['sid'], 'assist-1');
      // 宝会话没有停止键：发完仍是发送位（空输入禁用）
      expect(find.byKey(_stopKey), findsNothing);
      expect(find.byKey(_sendKey), findsOneWidget);
    });

    testWidgets('审批等待态允许补充：输入可编辑，有文本走 interject 而非 send',
        (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'confirm-pending');
      await _boot(tester, bridge, 'work-1');

      final TextField field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isTrue);
      expect(find.textContaining('审批后随本轮处理'), findsOneWidget);
      // 该相没有可停的彻底出口，空文本只保留禁用发送位，不冒充停止。
      expect(find.byKey(_stopKey), findsNothing);
      expect(
        tester.widget<IconButton>(find.byKey(_sendKey)).onPressed,
        isNull,
      );

      await _sendText(tester, bridge, '先别删，换个方式');

      expect(bridge.sent, hasLength(1));
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'interject');
      expect(sent['p'], <String, Object?>{'text': '先别删，换个方式'});
    });

    testWidgets('非运行态（idle）有文本仍走普通 send', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'idle');
      await _boot(tester, bridge, 'work-1');

      await _sendText(tester, bridge, '普通消息');

      expect(bridge.sent, hasLength(1));
      final Map<String, Object?> sent =
          jsonDecode(bridge.sent.single) as Map<String, Object?>;
      expect(sent['kind'], 'send');
      expect(sent['sid'], 'work-1');
      expect(sent['p'], <String, Object?>{'text': '普通消息'});
    });
  });

  group('五种返回码的界面反应（拒绝按 rid 认领）', () {
    testWidgets('ok：不弹提示、不改相位、不插入轮次', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        'work-1',
      );

      await _sendText(tester, bridge, '补充一句');

      expect(controller.activeView!.error, isNull);
      expect(find.byType(SnackBar), findsNothing);
      expect(controller.activeView!.phase, 'running');
      expect(controller.activeView!.rounds, isEmpty);
    });

    testWidgets('not_running：提示会话已不在运行、请重新输入', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        'work-1',
      );

      final String rid = await _sendText(tester, bridge, '补充一句');
      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'not_running'));
      await tester.pump();

      final String expected = describeRemoteCode('not_running', null);
      expect(expected, contains('不在运行'));
      expect(expected, contains('重新输入'));
      expect(controller.activeView!.error, expected);
      expect(find.text(expected), findsOneWidget);
      // 不偷偷改发 send：只发过原本那一条 interject
      expect(bridge.sent, hasLength(1));
    });

    testWidgets('stale_phase：按「当前相位不允许插话」提示', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        'work-1',
      );

      final String rid = await _sendText(tester, bridge, '补充一句');
      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'stale_phase'));
      await tester.pump();

      expect(controller.activeView!.error, interjectStalePhaseNotice);
      expect(interjectStalePhaseNotice, contains('当前相位不允许插话'));
      expect(find.text(interjectStalePhaseNotice), findsOneWidget);
    });

    testWidgets('no_session：沿用既有文案', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        'work-1',
      );

      final String rid = await _sendText(tester, bridge, '补充一句');
      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'no_session'));
      await tester.pump();

      final String expected = describeRemoteCode('no_session', null);
      expect(controller.activeView!.error, expected);
      expect(find.text(expected), findsOneWidget);
    });

    testWidgets('forbidden：走既有权限文案', (WidgetTester tester) async {
      final _InterjectBridge bridge = _InterjectBridge(phase: 'running');
      final BridgeConnectionController controller = await _boot(
        tester,
        bridge,
        'work-1',
      );

      final String rid = await _sendText(tester, bridge, '补充一句');
      bridge.emit(_errFrame(rid: rid, sid: 'work-1', code: 'forbidden'));
      await tester.pump();

      final String expected = describeRemoteCode('forbidden', null);
      expect(controller.activeView!.error, expected);
      expect(find.text(expected), findsOneWidget);
    });
  });
}

/// 在输入框写入文本并点发送键，返回本次上行帧的 rid。
Future<String> _sendText(
  WidgetTester tester,
  _InterjectBridge bridge,
  String text,
) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.pump();
  await tester.tap(find.byKey(_sendKey));
  await tester.pump();
  return (jsonDecode(bridge.sent.single) as Map<String, Object?>)['rid']!
      as String;
}

/// 建一条「已连接 + 当前会话指定相位」的控制器，并挂上页面。
Future<BridgeConnectionController> _boot(
  WidgetTester tester,
  _InterjectBridge bridge,
  String sid, {
  String? assistantSid,
}) async {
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
  if (assistantSid != null) controller.assistantSid = assistantSid;
  await tester.pumpWidget(_host(controller, sid));
  await tester.pumpAndSettle();
  return controller;
}

/// 假桥：open / 列表直接成功，`subscribe` 按构造相位回快照，`sendRaw` 记录上行帧。
///
/// 只实现本测试实际用到的面；其余能力抛 [UnimplementedError]。
final class _InterjectBridge implements RemoteBridge {
  _InterjectBridge({required this.phase});

  /// `subscribe` 返回快照里的相位。
  final String phase;

  /// 已发出的上行帧原文（组装顺序）。
  final List<String> sent = <String>[];

  /// 下行帧流（测试用它注入 err 帧，模拟宿主拒绝）。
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
              'state': <String, Object?>{'phase': phase},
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
