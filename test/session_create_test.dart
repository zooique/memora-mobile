/// 手机直接新建会话的契约测试（`session_create` / `session_created` / `role_list`）
///
/// 契约真源：宿主 `remoteBridgeProtocol.ts` 的 `SessionCreateFrame` / `SessionCreatedFrame`
/// 与 `remoteBridge.handleSessionCreate`。本测试只锁「手机侧拼帧 / 解帧」这几件事：
///   - 上行 `rid` 必填、`title` / `role` 空串归一为「未给」；
///   - 下行三字段必填，缺 `sid` 即契约违规（不许静默降级成空 sid）；
///   - `role` / `role_list_ok` 是**可选**信息：缺省合法，但一旦有值必须原样接住。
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
      expect(
        buildSessionCreateFrame(rid: 'c-2', title: ' 整理周报 ').title,
        '整理周报',
      );
      expect(
        buildSessionCreateFrame(rid: 'c-3', title: '周报').toWireJson(),
        contains('"title":"周报"'),
      );
    });

    test('rid 空串 fail-fast（宿主会判坏帧断连）', () {
      expect(() => buildSessionCreateFrame(rid: ''), throwsArgumentError);
    });

    test('role：有值才输出键，空串 / 纯空白归一为未给（宿主走默认 → 兜底包）', () {
      final String withRole = buildSessionCreateFrame(
        rid: 'c-1',
        role: ' 共鸣小说家 ',
      ).toWireJson();
      expect(withRole, contains('"role":"共鸣小说家"'));
      expect(
        buildSessionCreateFrame(rid: 'c-2', role: '').toWireJson(),
        isNot(contains('role')),
      );
      expect(buildSessionCreateFrame(rid: 'c-3', role: '   ').role, isNull);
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
      // 旧宿主不回带角色名：缺省合法（手机按「不知道」处理，不猜）
      expect(created.role, isNull);
    });

    test('role 为宿主实际落成值：有则接住（手机不得用自己选的名字回填）', () {
      final SessionCreatedFrame created =
          parseFrame(
                '{"t":"session_created","ch":"ctl","rid":"c-1","sid":"s-1","title":"新会话","role":"严谨工程师"}',
              )
              as SessionCreatedFrame;
      expect(created.role, '严谨工程师');
    });

    test('缺 sid 即契约违规（不静默降级成空身份）', () {
      expect(
        () => parseFrame(
          '{"t":"session_created","ch":"ctl","rid":"c-1","title":"新会话"}',
        ),
        throwsA(isA<FrameFormatException>()),
      );
    });
  });

  group('role_list / role_list_ok', () {
    test('上行带 rid，空串 fail-fast（与其它请求帧同口径）', () {
      expect(
        buildRoleListFrame(rid: 'rl-1').toWireJson(),
        contains('"t":"role_list"'),
      );
      expect(
        buildRoleListFrame(rid: 'rl-1').toWireJson(),
        contains('"rid":"rl-1"'),
      );
      expect(() => buildRoleListFrame(rid: ''), throwsArgumentError);
    });

    test('列表 + 默认名解析；displayName 缺省回落 name（宿主通常已回落，这里只兜底）', () {
      final RoleListOkFrame list =
          parseFrame(
                '{"t":"role_list_ok","ch":"ctl","rid":"rl-1","defaultName":"共鸣小说家",'
                '"packs":[{"name":"共鸣小说家","displayName":"共鸣小说家","description":"写小说"},'
                '{"name":"严谨工程师"}]}',
              )
              as RoleListOkFrame;
      expect(list.rid, 'rl-1');
      expect(list.defaultName, '共鸣小说家');
      expect(list.packs, hasLength(2));
      expect(list.packs[0].description, '写小说');
      expect(list.packs[1].displayName, '严谨工程师');
      expect(list.packs[1].description, '');
    });

    test('单条坏数据跳过，不拖垮整张列表（否则用户连「不指定」都没得选）', () {
      final RoleListOkFrame list =
          parseFrame(
                '{"t":"role_list_ok","ch":"ctl","packs":[{"displayName":"无名字"},'
                '{"name":"正常包","displayName":"正常包"}]}',
              )
              as RoleListOkFrame;
      expect(list.packs, hasLength(1));
      expect(list.packs.single.name, '正常包');
      expect(list.rid, isNull);
      expect(list.defaultName, isNull);
    });

    test('缺 packs 即契约违规（宿主构造点恒带这个键）', () {
      expect(
        () => parseFrame('{"t":"role_list_ok","ch":"ctl"}'),
        throwsA(isA<FrameFormatException>()),
      );
    });
  });
}
