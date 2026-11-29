/// 手机本地发图留影（按 sha256 索引的字节投影缓存）
///
/// 为什么键是 sha256：宿主 `imageIngest` 对「提案 base64 解码后的字节」跑 sha256
/// 产出 `ImageRef.sha256`（唯一真相生产点）。手机对同一字节跑同一算法必得同一摘要，
/// 所以快照里 `userMessage.attachments[].sha256` 就是本地缓存的天然查表键——
/// 零协议改动、零宿主改动，也不需要手机回执里带 ref。
///
/// 真值纪律：本缓存**只是显示投影**，不参与落盘判定。提案的 `sha256` 声明位保持为空，
/// 这里算的摘要只进本地缓存，不上行、不冒充宿主真值；miss 即降级为文字卡，
/// 不造空 src、不显示破图。
///
/// 生命周期：跟随 App 进程，按插入顺序保留最近 [maxSentImagePreviews] 张。
/// 杀进程后缓存清空属预期——那一刻轮里的图降级为文字卡，诚实告知「本机未留存」。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'send_image.dart';

/// 本地留影上限 = 20 轮 × 一轮上限 5 张（[maxSendImages]）。
///
/// 取窗口而非无限增长：手机只保留最近 60 轮历史，缓存跟着无限涨没有显示价值，
/// 只会拖慢 App。淘汰按插入顺序（最旧先走），不按访问顺序——显示投影无需 LRU 精度。
const int maxSentImagePreviews = 100;

/// 已发送图片的本地字节投影缓存
final class SentImageCache {
  /// 摘要 → 提案 base64（只存一份字符串，取用时再解码，避免内存里并存字节与文本）
  final Map<String, String> _base64BySha = <String, String>{};

  /// 当前留影张数（测试与诊断读口，不参与渲染判据）
  int get length => _base64BySha.length;

  /// 把刚发出的提案留影。
  ///
  /// 坏 base64 / 空字节直接跳过：提案来自本端压缩，理论上不会发生；
  /// 真发生了也不能让一张坏图污染缓存、更不能让发送流程抛异常。
  void remember(ImageProposal proposal) {
    if (proposal.base64.isEmpty) return;
    Uint8List bytes;
    try {
      bytes = base64.decode(proposal.base64);
    } on Object {
      return;
    }
    if (bytes.isEmpty) return;

    final String sha = sha256.convert(bytes).toString();
    // 同一张图重发：先删再插，刷新位次，避免重复占位挤掉别的图。
    _base64BySha.remove(sha);
    _base64BySha[sha] = proposal.base64;
    while (_base64BySha.length > maxSentImagePreviews) {
      _base64BySha.remove(_base64BySha.keys.first);
    }
  }

  /// 按宿主 `ImageRef.sha256` 取字节；miss / 坏字节返回 null（调用方降级文字卡）。
  Uint8List? bytesFor(String sha) {
    final String? encoded = _base64BySha[sha];
    if (encoded == null) return null;
    try {
      return base64.decode(encoded);
    } on Object {
      return null;
    }
  }

  /// 清空留影（进程重启由系统完成；此处供测试隔离与将来手动清理使用）
  void clear() => _base64BySha.clear();
}
