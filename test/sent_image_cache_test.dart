/// 本地发图留影缓存测试（纯 Dart：键算法 / miss / 窗口淘汰）
///
/// 判据真源：宿主 `imageIngest` 对提案字节算 sha256 产出 `ImageRef.sha256`。
/// 本测试只锁手机侧缓存行为——摘要算法一致性由「同字节同函数」保证，不在此重复验证 crypto。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

String _shaOf(String encoded) =>
    sha256.convert(base64.decode(encoded)).toString();

ImageProposal _proposal(String base64) => ImageProposal(
  base64: base64,
  mime: 'image/jpeg',
  name: 'a.jpg',
  width: 10,
  height: 8,
  sha256: '', // 声明位恒空：缓存层自己算摘要，不碰提案字段
);

void main() {
  group('本地发图留影', () {
    test('按宿主同算法摘要命中，取回字节与提案逐字一致', () {
      final SentImageCache cache = SentImageCache();
      const String encoded = 'AAAA'; // 3 个零字节的合法 base64
      cache.remember(_proposal(encoded));

      final Uint8List? bytes = cache.bytesFor(_shaOf(encoded));
      expect(bytes, isNotNull);
      expect(bytes, base64.decode(encoded));
    });

    test('未留影的摘要 miss（不造空图、不猜字节）', () {
      expect(SentImageCache().bytesFor('0' * 64), isNull);
    });

    test('坏 base64 提案跳过：不污染缓存、不抛给发送流程', () {
      final SentImageCache cache = SentImageCache();
      expect(
        () => cache.remember(_proposal('!!!not-base64!!!')),
        returnsNormally,
      );
      expect(cache.length, 0);
    });

    test('超出留影窗口按插入顺序淘汰最旧', () {
      final SentImageCache cache = SentImageCache();
      for (int i = 0; i <= maxSentImagePreviews; i++) {
        cache.remember(_proposal(base64.encode(List<int>.filled(4, i))));
      }
      expect(cache.length, maxSentImagePreviews);
      expect(
        cache.bytesFor(_shaOf(base64.encode(List<int>.filled(4, 0)))),
        isNull,
      );
      expect(
        cache.bytesFor(
          _shaOf(base64.encode(List<int>.filled(4, maxSentImagePreviews))),
        ),
        isNotNull,
      );
    });

    test('同一张重发刷新位次：淘汰次旧而非刚重发的那张', () {
      final SentImageCache cache = SentImageCache();
      for (int i = 0; i < maxSentImagePreviews; i++) {
        cache.remember(_proposal(base64.encode(List<int>.filled(4, i))));
      }
      final String first = base64.encode(List<int>.filled(4, 0));
      final String second = base64.encode(List<int>.filled(4, 1));
      cache.remember(_proposal(first)); // 重发最旧的一张
      cache.remember(_proposal(base64.encode(List<int>.filled(4, 200)))); // 再进一张新的

      expect(cache.bytesFor(_shaOf(first)), isNotNull);
      expect(cache.bytesFor(_shaOf(second)), isNull);
    });

    test('clear 后全部 miss（进程重启的等价形态）', () {
      final SentImageCache cache = SentImageCache();
      const String encoded = 'AAAA';
      cache.remember(_proposal(encoded));
      cache.clear();
      expect(cache.bytesFor(_shaOf(encoded)), isNull);
    });
  });
}
