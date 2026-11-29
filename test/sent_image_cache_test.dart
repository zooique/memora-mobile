/// 本地图片字节缓存测试（纯 Dart：键算法 / miss / 字节 LRU 淘汰）
///
/// 判据真源：宿主 `imageIngest` 对图片字节算 sha256 产出 `ImageRef.sha256`。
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

/// 一张 1MiB 的假字节（内容全 0 即可，只关心占用大小；按需填首字节区分不同条目）。
Uint8List _oneMiB(int seed) {
  final Uint8List bytes = Uint8List(1024 * 1024);
  bytes[0] = seed & 0xff;
  return bytes;
}

void main() {
  group('本地发图留影（remember 提案）', () {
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

    test('clear 后全部 miss（进程重启的等价形态）', () {
      final SentImageCache cache = SentImageCache();
      const String encoded = 'AAAA';
      cache.remember(_proposal(encoded));
      cache.clear();
      expect(cache.bytesFor(_shaOf(encoded)), isNull);
      expect(cache.totalBytes, 0);
    });
  });

  group('字节 LRU 淘汰（按总字节 32MB 封顶）', () {
    test('超总字节上限按插入顺序淘汰最旧，总占用不越界', () {
      final SentImageCache cache = SentImageCache();
      // 33 张 1MiB = 33MiB > 32MiB：应淘汰最旧的 1 张，留下 32 张
      final int count = (maxSentImageCacheBytes ~/ (1024 * 1024)) + 1;
      for (int i = 0; i < count; i++) {
        cache.rememberBytes('s$i', _oneMiB(i));
      }
      expect(cache.length, count - 1);
      expect(cache.totalBytes, lessThanOrEqualTo(maxSentImageCacheBytes));
      expect(cache.bytesFor('s0'), isNull); // 最旧被逐出
      expect(cache.bytesFor('s${count - 1}'), isNotNull); // 最新保留
    });

    test('命中刷新 LRU 位次：访问过的图不会被下一次写入优先淘汰', () {
      final SentImageCache cache = SentImageCache();
      final int fill = maxSentImageCacheBytes ~/ (1024 * 1024); // 填满到恰好 32MiB
      for (int i = 0; i < fill; i++) {
        cache.rememberBytes('s$i', _oneMiB(i));
      }
      // 访问最旧的 s0 → 移到末尾；再进一张新的，应淘汰「次旧」的 s1
      expect(cache.bytesFor('s0'), isNotNull);
      cache.rememberBytes('sNew', _oneMiB(255));

      expect(cache.bytesFor('s0'), isNotNull); // 刚访问过，保留
      expect(cache.bytesFor('s1'), isNull); // 次旧被逐出
      expect(cache.totalBytes, lessThanOrEqualTo(maxSentImageCacheBytes));
    });

    test('重复写入同一 sha 不重复计字节', () {
      final SentImageCache cache = SentImageCache();
      cache.rememberBytes('dup', _oneMiB(1));
      final int once = cache.totalBytes;
      cache.rememberBytes('dup', _oneMiB(2));
      expect(cache.length, 1);
      expect(cache.totalBytes, once);
    });
  });
}
