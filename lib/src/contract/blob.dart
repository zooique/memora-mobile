/// 图片字节 blob 帧（phone ↔ host）—— `blob_get` / `blob_data`
///
/// 契约真源（按优先级）：
///   ① 宿主实现：`remoteBridgeProtocol.ts` 的 `BlobGetFrame` / `BlobDataFrame`、
///      `buildBlobDataFrame` 与 `remoteBridge.handleBlobGet`；
///   ② 方案 §6.9（blob 契约）与台账 `BLOB-CHANNEL-CONTRACT-1`。
///
/// 边界：
///   - `ref` 是 `ImageRef.sha256`（封闭取值域），**不是路径**——路径拼接与安全判据全在宿主；
///   - 分片按 `seq` 独立 base64 编码，客户端**逐片解码再拼接**，不是把 base64 字符串相连；
///   - 失败走 `err{ch:'blob', rid, msg}`（固定码 `forbidden`），页面显示 `msg`。
part of 'frame.dart';

/// 取图片字节请求（`blob_get`）。
final class BlobGetRequestFrame extends WireFrame {
  const BlobGetRequestFrame({required this.rid, required this.ref, this.mime});

  /// 请求 id（回执 / 错误按它配对；可能同时取多张图）。
  final String rid;

  /// 图片摘要（`ImageRef.sha256`）。
  final String ref;

  /// 图片 MIME（决定扩展名；null = 未指定）。
  final String? mime;

  String toWireJson() => jsonEncode(<String, Object?>{
    't': 'blob_get',
    'rid': rid,
    'ref': ref,
    if (mime != null && mime!.isNotEmpty) 'mime': mime,
  });
}

/// 构造一条 `blob_get` 上行帧。
///
/// 两条 fail-fast 与宿主解析同口径（发出去也会被拒，错误应停在手机侧）：
/// `rid` / `ref` 非空。
BlobGetRequestFrame buildBlobGetFrame({
  required String rid,
  required String ref,
  String? mime,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (ref.isEmpty) throw ArgumentError.value(ref, 'ref', '不能为空');
  final String trimmedMime = (mime ?? '').trim();
  return BlobGetRequestFrame(
    rid: rid,
    ref: ref,
    mime: trimmedMime.isEmpty ? null : trimmedMime,
  );
}

/// 图片字节分片应答（`blob_data`）。
final class BlobDataFrame extends WireFrame {
  const BlobDataFrame({
    required this.rid,
    required this.ref,
    required this.seq,
    required this.total,
    required this.base64,
  });

  /// 从封套构造；缺字段 / 序号越界即契约违规（宿主 `buildBlobDataFrame` 恒带且自校验）。
  factory BlobDataFrame.fromEnvelope(Map<String, Object?> envelope) {
    final Object? seq = envelope['seq'];
    final Object? total = envelope['total'];
    final Object? base64 = envelope['base64'];
    if (seq is! int || seq < 0) {
      throw const FrameFormatException('字段 seq 缺失或不是非负整数');
    }
    if (total is! int || total < 1) {
      throw const FrameFormatException('字段 total 缺失或不是正整数');
    }
    if (seq >= total) {
      throw const FrameFormatException('字段 seq 不得大于等于 total');
    }
    if (base64 is! String) {
      throw const FrameFormatException('字段 base64 缺失或不是字符串');
    }
    return BlobDataFrame(
      rid: _requireString(envelope, 'rid'),
      ref: _requireString(envelope, 'ref'),
      seq: seq,
      total: total,
      base64: base64,
    );
  }

  /// 与上行同值。
  final String rid;

  /// 图片摘要（与上行 `ref` 同值，据此确认归属）。
  final String ref;

  /// 分片序号（0 起）。
  final int seq;

  /// 分片总数。
  final int total;

  /// 本片原始字节的 base64。
  final String base64;

  /// 解码本片字节（坏 base64 抛 [FormatException]，调用方按坏片处理）。
  Uint8List decodeChunk() => base64Decode(base64);
}
