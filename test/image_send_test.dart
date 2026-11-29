/// 手机发图的契约测试（上行 `send.p.images` + 压缩前置判据）
///
/// 契约真源：宿主 `remoteBridgeProtocol.parseBridgeFrame` 的 `cmd` 分支（`p` 不设字段白名单）
/// 与 `remoteBridge.parseCommand('send')` 的载荷校验；图片落盘真源在宿主 `imageIngest.ts`
/// （sha256 / mime / 尺寸只认宿主复算，手机侧只是提案）。
/// 本测试只锁手机侧三件事：
///   ① 无图时 `p` 逐字保持 `{'text': ...}`（旧帧形状不变，旧宿主兼容）；
///   ② 有图时 `p.images` 带声明字段、base64 与提案 sha 原样上行（不截断、不改写）；
///   ③ 压缩判据：超过桥帧预算即拒绝，来源/尺寸/质量都在具名常量里。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  group('send 帧携带图片提案', () {
    test('无图：p 只有 text（旧帧形状逐字不变）', () {
      final Map<String, Object?> json =
          jsonDecode(
                buildSendCommandFrame(
                  rid: 'r-1',
                  sid: 's-1',
                  text: 'hi',
                ).toWireJson(),
              )
              as Map<String, Object?>;
      final Map<String, Object?> p = json['p'] as Map<String, Object?>;
      expect(p.keys.toList(), <String>['text']);
      expect(p['text'], 'hi');
    });

    test('有图：p.images 带提案字段，顺序与位次不变', () {
      final SendCommandFrame frame = buildSendCommandFrame(
        rid: 'r-2',
        sid: 's-2',
        text: '看图',
        images: <ImageProposal>[
          ImageProposal(
            base64: 'AAAA',
            mime: 'image/jpeg',
            name: 'a.jpg',
            width: 100,
            height: 80,
            sha256: 'abc',
          ),
        ],
      );
      final Map<String, Object?> json =
          jsonDecode(frame.toWireJson()) as Map<String, Object?>;
      final Map<String, Object?> p = json['p'] as Map<String, Object?>;
      expect(p['text'], '看图');
      final List<Object?> images = p['images'] as List<Object?>;
      expect(images.length, 1);
      final Map<String, Object?> first = images.first as Map<String, Object?>;
      expect(first['base64'], 'AAAA');
      expect(first['mime'], 'image/jpeg');
      expect(first['name'], 'a.jpg');
      expect(first['width'], 100);
      expect(first['height'], 80);
      expect(first['sha256'], 'abc');
    });

    test('提案 fail-fast：base64 空 / 尺寸非正 / 未声明 mime 即拒', () {
      ImageProposal proposal({
        String base64 = 'AAAA',
        String mime = 'image/jpeg',
        int width = 10,
        int height = 10,
      }) => ImageProposal(
        base64: base64,
        mime: mime,
        name: 'a.jpg',
        width: width,
        height: height,
        sha256: 'abc',
      );
      expect(
        () => buildSendCommandFrame(
          rid: 'r',
          sid: 's',
          text: 'x',
          images: [proposal(base64: '')],
        ),
        throwsArgumentError,
      );
      expect(
        () => buildSendCommandFrame(
          rid: 'r',
          sid: 's',
          text: 'x',
          images: [proposal(width: 0)],
        ),
        throwsArgumentError,
      );
      expect(
        () => buildSendCommandFrame(
          rid: 'r',
          sid: 's',
          text: 'x',
          images: [proposal(mime: '')],
        ),
        throwsArgumentError,
      );
    });
  });

  group('压缩前置判据', () {
    test('预算常量来自桥帧上限（1MB）减文本余量，不硬编码', () {
      expect(imagePayloadBudgetBytes, lessThan(1024 * 1024));
      expect(imagePayloadBudgetBytes, greaterThan(500 * 1024));
    });

    test('超限张数即拒（与宿主 MAX_IMAGES_PER_TURN=5 同口径，不另抄魔数）', () {
      expect(maxSendImages, 5);
      expect(isImageCountAllowed(6), isFalse);
      expect(isImageCountAllowed(5), isTrue);
    });

    test('前置裁剪：单次选 7 张只留 5 张（不让 chip 显示注定被拒的图）', () {
      final List<int> picked = List<int>.generate(7, (int i) => i);
      expect(capImagesToTurnLimit(0, picked), <int>[0, 1, 2, 3, 4]);
    });

    test('前置裁剪：已有 3 张时再选 4 张只留 2 张（多次累加不突破上限）', () {
      final List<int> incoming = List<int>.generate(4, (int i) => 10 + i);
      expect(capImagesToTurnLimit(3, incoming), <int>[10, 11]);
    });

    test('前置裁剪：已满时不新增，且已超额时不再放行（不自愈假象）', () {
      expect(capImagesToTurnLimit(5, <int>[1, 2]), isEmpty);
      expect(capImagesToTurnLimit(7, <int>[1, 2]), isEmpty);
    });
  });
}
