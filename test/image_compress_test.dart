/// 发图压缩的行为测试（真字节 → 提案，不 mock）
///
/// 判据：压缩后 base64 必须落在预算内（否则 WS 1009 断连），
/// 声明 mime 恒 JPEG、尺寸随缩放变、空/坏字节如实拒收不静默丢图。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:memora_mobile/src/contract/image_compress.dart';

Uint8List _jpeg({int width = 640, int height = 480}) =>
    img.encodeJpg(img.Image(width: width, height: height));

void main() {
  group('压缩到桥帧预算内', () {
    test('真 JPEG → 提案：base64 不超预算、mime 恒 JPEG、尺寸如实', () {
      final CompressResult result = compressForSend(
        bytes: _jpeg(),
        name: 'photo.PNG',
        targetBytes: 64 * 1024,
      );
      expect(result.ok, isTrue, reason: result.reason);
      expect(result.proposal!.mime, 'image/jpeg');
      expect(result.proposal!.name, 'photo.jpg');
      expect(
        base64.decode(result.proposal!.base64).length,
        lessThanOrEqualTo(64 * 1024),
      );
      expect(result.proposal!.width, 640);
      expect(result.proposal!.height, 480);
      expect(result.proposal!.sha256, ''); // 声明位：宿主复算，手机不猜
    });

    test('极小预算仍产出提案（降质 + 缩放直到达标）', () {
      final CompressResult result = compressForSend(
        bytes: _jpeg(width: 1600, height: 1200),
        name: 'big.jpg',
        targetBytes: 4 * 1024,
      );
      expect(result.ok, isTrue, reason: result.reason);
      expect(
        base64.decode(result.proposal!.base64).length,
        lessThanOrEqualTo(4 * 1024),
      );
      expect(result.proposal!.width, lessThanOrEqualTo(1600));
    });

    test('坏字节 / 空字节如实拒收（不静默丢图、不谎报成功）', () {
      expect(
        compressForSend(
          bytes: Uint8List(0),
          name: 'x.jpg',
          targetBytes: 1000,
        ).ok,
        isFalse,
      );
      expect(
        compressForSend(
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
          name: 'x.jpg',
          targetBytes: 1000,
        ).reason,
        isNotEmpty,
      );
    });
  });
}
