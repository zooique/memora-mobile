/// 手机发图的提案形状与前置判据
///
/// 契约真源：
///   - 宿主 `remoteBridgeProtocol.ts` 的 `cmd` 分支（`p` 不设字段白名单 ⇒ 加字段 0 差值）；
///   - 宿主 `shared/imageValidation.ts` 的 `MAX_IMAGE_BYTES`（5MB）与
///     `shared/imageTurnLimits.ts` 的 `MAX_IMAGES_PER_TURN`（5）——**此处只镜像判据，不另造数**：
///     手机侧预算取桥帧上限（1MB）减余量，是传输约束；张数与宿主一致是 UX 前置提示，
///     真正的裁决仍在宿主 `imageTurnRejection`（本层不冒充裁决）。
///   - 提案的 `sha256` / `mime` / `width` / `height` 只是声明，**真值一律由宿主 `ingestImage`
///     复算**（`protocol.ts` 明确禁止把提案值塞进 `input.attachments`）。
library;

/// 桥 WebSocket 单帧上限（宿主 `remoteBridge.ts` 的 `DEFAULT_MAX_FRAME = 1MB`）。
const int _bridgeMaxFrameBytes = 1024 * 1024;

/// 一帧里除图片外要留给封套 / 文本 / JSON 转义的余量。
const int _frameOverheadBytes = 256 * 1024;

/// 单帧内所有图片 base64 的预算（不含文本正文）。
///
/// base64 膨胀 4/3，故 786432 字节 base64 ≈ 589824 字节原图；
/// 压缩目标取此预算的 1/N（N = 张数），由 [compressedTargetBytes] 给出。
const int imagePayloadBudgetBytes = _bridgeMaxFrameBytes - _frameOverheadBytes;

/// 一轮最多图片数（镜像宿主 `imageTurnLimits.ts` 的 `MAX_IMAGES_PER_TURN`）。
const int maxSendImages = 5;

/// 张数前置判据（宿主仍会再裁一次；这里只是不发注定被拒的帧）。
bool isImageCountAllowed(int count) => count >= 0 && count <= maxSendImages;

/// 按剩余额度裁剪本轮新选的条目，返回可加入的部分（保持原顺序）。
///
/// 判据单点在 [maxSendImages]：选图面板与页面 State 的累加都走这里，避免
/// 「chip 显示 6 张、发送才 fail-fast」和「多次选图累加破上限」两种假象。
/// 已超额时 remaining 为 0，不再放行任何新条目（不靠负数 take 自愈）。
List<T> capImagesToTurnLimit<T>(int existingCount, List<T> incoming) {
  final int remaining = (maxSendImages - existingCount).clamp(0, maxSendImages);
  return incoming.take(remaining).toList();
}

/// 给定张数时每张图的压缩目标字节数（向下取整、至少 1）。
int compressedTargetBytes(int count) =>
    count <= 0 ? imagePayloadBudgetBytes : imagePayloadBudgetBytes ~/ count;

/// 一张待发送图片的声明（真值由宿主复算，本类只承载形状）。
final class ImageProposal {
  const ImageProposal({
    required this.base64,
    required this.mime,
    required this.name,
    required this.width,
    required this.height,
    required this.sha256,
  });

  /// 纯 base64（无 data URI 前缀；JPEG 默认）。
  final String base64;

  /// 声明的 MIME（宿主按字节嗅探复核，不一致即拒收）。
  final String mime;

  /// 文件名（缺省时宿主按 D29 兜底）。
  final String name;

  /// 声明像素尺寸（宿主按文件头复核）。
  final int width;

  /// 声明像素尺寸（宿主按文件头复核）。
  final int height;

  /// 手机侧提案摘要（宿主必复算，不信任本值）。
  final String sha256;

  /// 上行 JSON 形状（与宿主 `image_ingest` 载荷同字段，去掉 type）。
  Map<String, Object?> toJson() => <String, Object?>{
    'base64': base64,
    'mime': mime,
    'name': name,
    'width': width,
    'height': height,
    'sha256': sha256,
  };
}
