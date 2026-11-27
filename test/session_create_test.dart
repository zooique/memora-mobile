/// 手机直接新建会话的契约测试（`session_create` / `session_created`）
///
/// 契约真源：宿主 `remoteBridgeProtocol.ts` 的 `SessionCreateFrame` / `SessionCreatedFrame`
/// 与 `remoteBridge.handleSessionCreate`。本测试只锁「手机侧拼帧 / 解帧」这两件事：
///   - 上行 `rid` 必填、`title` 空串归一为「未给」；
///   - 下行三字段必填，缺 `sid` 即契约违规（不许静默降级成空 sid）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  group('session_create 上行帧', () {
    test('无标题时不输出 title 键（不把空串当用户意图）', () {
      final String json = buildSessionCreateFrame(rid: 'c-1').toWireJson();
      expect(json, contains('"t":"session_create"'));
      expect(json, contains('"rid":"c-1"'));
      expect(json, isNot(contains('title')));
    });

    test('纯空白标题归一为未给；正常标题去首尾空白', () {
      expect(buildSessionCreateFrame(rid: 'c-1', title: '   ').title, isNull);
      expect(buildSessionCreateFrame(rid: 'c-2', title: ' 整理周报 ').title, '整理周报');
      expect(buildSessionCreateFrame(rid: 'c-3', title: '周报').toWireJson(), contains('"title":"周报"'));
    });

    test('rid 空串 fail-fast（宿主会判坏帧断连）', () {
      expect(() => buildSessionCreateFrame(rid: ''), throwsArgumentError);
    });
  });

  group('session_created 下行帧', () {
    test('三字段齐全即解析成功（sid 由宿主显式下发）', () {
      final WireFrame frame = parseFrame(
        '{"t":"session_created","ch":"ctl","rid":"c-1","sid":"2026-11-28-sabc","title":"新会话 09:30"}',
      );
      expect(frame, isA<SessionCreatedFrame>());
      final SessionCreatedFrame created = frame as SessionCreatedFrame;
      expect(created.rid, 'c-1');
      expect(created.sid, '2026-11-28-sabc');
      expect(created.title, '新会话 09:30');
    });

    test('缺 sid 即契约违规（不静默降级成空身份）', () {
      expect(
        () => parseFrame('{"t":"session_created","ch":"ctl","rid":"c-1","title":"新会话"}'),
        throwsA(isA<FrameFormatException>()),
      );
    });
  });
}
