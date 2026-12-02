/// blob 帧（`blob_get` / `blob_data`）契约测试
///
/// 判据真源：宿主 `remoteBridgeProtocol.ts` 的 `BlobGetFrame` / `BlobDataFrame` /
/// `buildBlobDataFrame` 与方案 §6.9（blob 契约）。
/// 这里只锁手机侧构造与解析，不复制宿主字段表。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/src/contract/frame.dart';

void main() {
  group('blob_get 上行构造', () {
    test('带 mime：JSON 含 t / rid / ref / mime', () {
      final String json = buildBlobGetFrame(
        rid: 'b-1',
        ref: 'a' * 64,
        mime: 'image/png',
      ).toWireJson();
      expect(jsonDecode(json), <String, Object?>{
        't': 'blob_get',
        'rid': 'b-1',
        'ref': 'a' * 64,
        'mime': 'image/png',
      });
    });

    test('无 mime：省略字段（不写空串）', () {
      final String json = buildBlobGetFrame(rid: 'b-2', ref: 'x').toWireJson();
      expect(jsonDecode(json), <String, Object?>{
        't': 'blob_get',
        'rid': 'b-2',
        'ref': 'x',
      });
    });

    test('rid / ref 空串 fail-fast（错误停在手机侧）', () {
      expect(() => buildBlobGetFrame(rid: '', ref: 'x'), throwsArgumentError);
      expect(() => buildBlobGetFrame(rid: 'b', ref: ''), throwsArgumentError);
    });
  });

  group('blob_data 下行解析', () {
    test('字段完整即解析，decodeChunk 还原原始字节', () {
      final List<int> raw = <int>[0x89, 0x50, 0x4e, 0x47];
      final WireFrame frame = parseFrame(
        jsonEncode(<String, Object?>{
          't': 'blob_data',
          'ch': 'blob',
          'rid': 'b-1',
          'ref': 'sha',
          'seq': 0,
          'total': 2,
          'base64': base64.encode(raw),
        }),
      );
      expect(frame, isA<BlobDataFrame>());
      final BlobDataFrame blob = frame as BlobDataFrame;
      expect(blob.rid, 'b-1');
      expect(blob.ref, 'sha');
      expect(blob.seq, 0);
      expect(blob.total, 2);
      expect(blob.decodeChunk(), raw);
    });

    test('缺 seq / total / base64 或 seq>=total 即契约违规', () {
      Map<String, Object?> base = <String, Object?>{
        't': 'blob_data',
        'rid': 'b',
        'ref': 'sha',
        'seq': 0,
        'total': 1,
        'base64': '',
      };
      expect(() => parseFrame(jsonEncode(base)), returnsNormally);

      final Map<String, Object?> noSeq = Map<String, Object?>.from(base)
        ..remove('seq');
      expect(
        () => parseFrame(jsonEncode(noSeq)),
        throwsA(isA<FrameFormatException>()),
      );
      final Map<String, Object?> noTotal = Map<String, Object?>.from(base)
        ..remove('total');
      expect(
        () => parseFrame(jsonEncode(noTotal)),
        throwsA(isA<FrameFormatException>()),
      );
      final Map<String, Object?> noB64 = Map<String, Object?>.from(base)
        ..remove('base64');
      expect(
        () => parseFrame(jsonEncode(noB64)),
        throwsA(isA<FrameFormatException>()),
      );
      final Map<String, Object?> badSeq = Map<String, Object?>.from(base)
        ..['seq'] = 1;
      expect(
        () => parseFrame(jsonEncode(badSeq)),
        throwsA(isA<FrameFormatException>()),
      );
    });
  });
}
