/// ask 提交回执面测试：无响应超时、下行帧撤销、停止/审批在断线窗口的显式失败。
///
/// 对应真机「点了没反应」的剩余同族路径：宿主对 `answer` / `stop` / `confirm_answer`
/// 不回轻量 ack，只有快照 / err；链路死掉时这三条都必须给出可见反馈，不许静默。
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

/// 待答提问（构造最小合法形状）。
PendingQuestion pendingQuestion() => const PendingQuestion(
  slot: 'q1',
  question: '选哪个？',
  options: <String>['A', 'B'],
  allowCustom: true,
);

void main() {
  late Directory dir;
  late FilePairingProfileStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('memora-ack-');
    store = FilePairingProfileStore(dir);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('提交后宿主无任何下行帧 → 超时提示「PC 未响应」', () async {
    final _AckBridge bridge = _AckBridge();
    final BridgeConnectionController controller = BridgeConnectionController(
      store: store,
      answerAckTimeout: const Duration(milliseconds: 40),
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
    expect(controller.status, BridgeConnectionStatus.connected);

    // 模拟已打开会话且带待答提问（openSession 会拉快照，这里直接就位）
    final SessionView view = SessionView(
      sid: 's1',
      phase: 'waiting',
      rounds: const <Map<String, Object?>>[],
      questions: <PendingQuestion>[pendingQuestion()],
    );
    controller.activeView = view;

    final bool sent = await controller.answerQuestion(<String>['A']);
    expect(sent, isTrue);
    expect(view.error, isNull);

    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(view.error, contains('PC 未响应'));
  });

  test('超时窗口内收到下行帧 → 撤销超时提示', () async {
    final _AckBridge bridge = _AckBridge();
    final BridgeConnectionController controller = BridgeConnectionController(
      store: store,
      answerAckTimeout: const Duration(milliseconds: 80),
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
    final SessionView view = SessionView(
      sid: 's1',
      phase: 'waiting',
      rounds: const <Map<String, Object?>>[],
      questions: <PendingQuestion>[pendingQuestion()],
    );
    controller.activeView = view;

    await controller.answerQuestion(<String>['A']);
    // 宿主回应（sid 不匹配的 err 也足以证明链路活着；不覆盖本会话错误）
    bridge.emit(
      const ErrFrame(
        ch: 'cmd',
        rid: null,
        sid: 'other',
        code: 'busy',
        msg: null,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 160));
    expect(view.error, isNull);
  });

  test('断线窗口点停止 → 显式错误（不再静默）', () async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: store,
    );
    addTearDown(controller.dispose);
    await controller.loadSaved(); // 不自动连接：client 为 null 的断线窗口
    controller.activeView = SessionView(
      sid: 's1',
      phase: 'running',
      rounds: const <Map<String, Object?>>[],
    );

    final bool handed = await controller.stopSession('s1');
    expect(handed, isFalse);
    expect(controller.activeView!.error, contains('连接已断开'));
  });

  test('断线窗口点审批 → 显式错误（不再静默）', () async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: store,
    );
    addTearDown(controller.dispose);
    await controller.loadSaved();
    controller.activeView = SessionView(
      sid: 's1',
      phase: 'confirm-pending',
      rounds: const <Map<String, Object?>>[],
    );

    await controller.answerConfirm('req-1', true);
    expect(controller.activeView!.error, contains('连接已断开'));
  });
}

/// 假桥：open 成功、可注入下行帧；其余面不使用。
final class _AckBridge implements RemoteBridge {
  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

  /// 注入一帧（模拟宿主下行）。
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
