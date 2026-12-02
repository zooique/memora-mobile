/// 手机本地图片字节缓存（按 sha256 索引的字节投影缓存）
///
/// 为什么键是 sha256：宿主 `imageIngest` 对图片字节跑 sha256 产出 `ImageRef.sha256`
/// （唯一真相生产点）。手机对同一字节跑同一算法必得同一摘要，所以快照里
/// `userMessage.attachments[].sha256` 就是本地缓存的天然查表键。
///
/// 两条写入来源（同一条投影，同一条查表键）：
///   1. 本机刚发出的图（`remember`，来自发送提案的字节）；
///   2. 从宿主按需取回的历史 / PC 图（`rememberBytes`，来自 blob 通道）。
/// 两者都只是**显示投影**，不参与落盘判定；宿主 `ImageRef` 仍是唯一真值。
///
/// 淘汰策略：**按总字节 32MB 的 LRU**（命中即刷新位次），而不是按张数——
/// 一张大图和一张小图占用的内存天差地别，按张数封顶既可能爆内存、又可能过早丢图。
/// 另设条目数上限兜底（防海量极小图把 map 撑大）。生命周期跟随 App 进程；
/// 杀进程后缓存清空属预期——那一刻轮里的图降级为文字卡，诚实告知「本机未留存」。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'send_image.dart';

/// 缓存总字节上限（32MB）：约等于几十张压缩后图片，覆盖最近若干轮回看又不过度占内存。
const int maxSentImageCacheBytes = 32 * 1024 * 1024;

/// 缓存条目数上限（兜底）：防海量极小图把索引 map 撑大（不按字节计的隐性开销）。
const int maxSentImageEntries = 500;

/// 已发 / 已取回图片的本地字节投影缓存（LRU · 按总字节封顶）。
final class SentImageCache {
  /// 摘要 → 原始字节（Map 字面量是 LinkedHashMap，天然保持插入顺序 = LRU 位次）
  final Map<String, Uint8List> _bytesBySha = <String, Uint8List>{};

  /// 当前占用总字节（淘汰判据；测试与诊断读口）
  int _totalBytes = 0;

  /// 当前留影张数（测试与诊断读口，不参与渲染判据）
  int get length => _bytesBySha.length;

  /// 当前占用总字节（测试与诊断读口，不参与渲染判据）
  int get totalBytes => _totalBytes;

  /// 把「刚发出的提案」留影。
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
    rememberBytes(sha256.convert(bytes).toString(), bytes);
  }

  /// 把「按 sha 取回的字节」留影（blob 通道的历史 / PC 图走这条）。
  ///
  /// 同一张图重复写入：先删旧值再从尾部插入，刷新 LRU 位次且不重复计字节。
  void rememberBytes(String sha, Uint8List bytes) {
    if (sha.isEmpty || bytes.isEmpty) return;
    final Uint8List? old = _bytesBySha.remove(sha);
    if (old != null) _totalBytes -= old.length;
    _bytesBySha[sha] = bytes;
    _totalBytes += bytes.length;
    _evict();
  }

  /// 按 `ImageRef.sha256` 取字节；miss 返回 null（调用方降级文字卡）。
  ///
  /// 命中即移到末尾（真 LRU）：访问过的图不会被下一次写入优先淘汰。
  Uint8List? bytesFor(String sha) {
    final Uint8List? bytes = _bytesBySha.remove(sha);
    if (bytes == null) return null;
    _bytesBySha[sha] = bytes;
    return bytes;
  }

  /// 清空留影（进程重启由系统完成；此处供测试隔离与将来手动清理使用）
  void clear() {
    _bytesBySha.clear();
    _totalBytes = 0;
  }

  /// 从最旧开始逐出，直到总字节与条目数都在上限内。
  void _evict() {
    while (_bytesBySha.isNotEmpty &&
        (_totalBytes > maxSentImageCacheBytes ||
            _bytesBySha.length > maxSentImageEntries)) {
      final String oldest = _bytesBySha.keys.first;
      final Uint8List? removed = _bytesBySha.remove(oldest);
      if (removed != null) _totalBytes -= removed.length;
    }
  }
}
