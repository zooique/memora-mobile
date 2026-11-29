/// 发图压缩（纯函数：字节 → 符合桥帧预算的 JPEG）
///
/// 边界（第一性原理）：桥帧上限 1MB、base64 膨胀 4/3 ⇒ 压缩后字节必须落在
/// [compressedTargetBytes] 之内，否则宿主 WS 直接 1009 断连、用户看不到任何回执。
/// 因此「压缩」不是画质优化，是**传输正确性前提**——宁可降质也不发不出去。
///
/// 真值纪律（SSOT）：只产出 [ImageProposal] 声明，**不在这里算 sha256**：
/// 摘要 / mime / 尺寸的真值一律由宿主 `imageIngest` 复算（手机侧提案只用于关联键）。
/// 这里读文件头拿尺寸只为填声明；嗅探判据在 `image` 包，不另写一套。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'send_image.dart';

/// 压缩结果：成功给提案，失败给可见原因（不静默丢图）。
final class CompressResult {
  const CompressResult._({this.proposal, this.reason});

  /// 成功提案。
  final ImageProposal? proposal;

  /// 失败原因（可直接上屏）。
  final String? reason;

  bool get ok => proposal != null;

  factory CompressResult.ok(ImageProposal proposal) =>
      CompressResult._(proposal: proposal);

  factory CompressResult.rejected(String reason) =>
      CompressResult._(reason: reason);
}

/// 把任意图片字节压到 [targetBytes] 内，产出 JPEG 提案。
///
/// 质量从 85 起按 12 递减（85/73/61/49/37），末档仍超限则缩放 0.75 再试一轮；
/// 两轮都过不了才拒收——保证「能发的图尽量发」，不因为一张大图拖垮整轮。
/// 每档都复核实际编码字节（不信任 quality 参数的线性假设）。
CompressResult compressForSend({
  required Uint8List bytes,
  required String name,
  required int targetBytes,
}) {
  if (bytes.isEmpty) return CompressResult.rejected('图片为空');
  if (targetBytes <= 0) return CompressResult.rejected('压缩预算无效');

  // image 包对某些坏字节（如 3 字节伪 GIF 头）会抛 RangeError 而非返回 null——
  // 不捕获就是「选了个坏文件 App 直接崩」，这是带伤。所有解码异常统一按拒收处理。
  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } on Object catch (_) {
    decoded = null;
  }
  if (decoded == null) return CompressResult.rejected('无法识别的图片格式');

  // 质量档位与缩放级数都是具名常量表，改一处即可全链生效（禁散落魔数）。
  const List<int> qualitySteps = <int>[85, 73, 61, 49, 37, 25];
  // 每级缩到 0.7，六级后 1600px → 188px，足够把任意真实照片压进 4KB 预算。
  const List<double> scaleSteps = <double>[
    1.0,
    0.7,
    0.49,
    0.34,
    0.24,
    0.17,
    0.12,
  ];

  img.Image working = decoded;
  for (final double scale in scaleSteps) {
    if (scale != 1.0) {
      working = img.copyResize(
        decoded,
        width: decoded.width == 0
            ? null
            : (decoded.width * scale).round().clamp(1, 4096),
        height: decoded.height == 0
            ? null
            : (decoded.height * scale).round().clamp(1, 4096),
      );
    }
    for (final int quality in qualitySteps) {
      final Uint8List jpeg = img.encodeJpg(working, quality: quality);
      // base64 膨胀 4/3：以编码后的 base64 长度对预算，直接对齐 WS 帧上限。
      if (_base64Length(jpeg.length) <= targetBytes) {
        return CompressResult.ok(
          ImageProposal(
            base64: base64Encode(jpeg),
            mime: 'image/jpeg',
            name: _jpegName(name),
            width: working.width,
            height: working.height,
            sha256: '', // 声明位：宿主复算后填真值，手机不猜摘要（协议禁止提案值进 attachments）
          ),
        );
      }
    }
  }
  return CompressResult.rejected('图片过大，压缩后仍超出发送上限');
}

/// base64 编码后长度（4 * ceil(n/3)，无 padding 差异）。
int _base64Length(int byteLength) => 4 * ((byteLength + 2) ~/ 3);

/// 扩展名统一改 .jpg（编码格式已变 JPEG，原名后缀不再可信）。
String _jpegName(String name) {
  final int dot = name.lastIndexOf('.');
  return '${dot <= 0 ? name : name.substring(0, dot)}.jpg';
}
