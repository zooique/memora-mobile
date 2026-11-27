/// memora 手机端 · 帧封套解析（wire → DTO）
///
/// 契约唯一真源 = memora 主仓 `docs/方案-手机远程控制-20261110.md` §6：
/// `t` 的 19 条封套、`err.code` 固定枚举、`evt.kind` 分层约定都只在那里定义。
/// 本文件只落首切片要消费的两条：`evt(kind=snapshot)` 与 `err`；
/// 其余封套一律解析成 [UnknownFrame] 透传——不猜字段、不静默丢弃。
/// 字段级契约（`RoundView` 等）待主仓 golden fixture 生成器落地后补测；
/// 本仓不手写「真源样本」，也不复制主仓 `protocol.ts`。
library;

import 'dart:convert';

part 'snapshot.dart';

/// 所有已解析帧的共同基类。
sealed class WireFrame {
  const WireFrame();
}

/// 本切片不认识的封套（含 `evt.kind != snapshot`）。
///
/// 保留原始 `t` 与整帧，供后续切片接入；这里不塞任何「猜测字段」。
final class UnknownFrame extends WireFrame {
  const UnknownFrame({required this.type, required this.raw});

  /// 封套类型（协议字段 `t`），原样保留。
  final String type;

  /// 原始帧（解析后的 JSON 对象），只读透传。
  final Map<String, Object?> raw;
}

/// 帧格式违规（缺必填字段 / 类型不符）。
///
/// 与 [UnknownFrame] 的边界：**不认识的封套是兼容面**（透传）；
/// **认识的封套缺字段是契约违规**（抛错），不许静默降级。
final class FrameFormatException implements Exception {
  const FrameFormatException(this.message);

  /// 人类可读的违规原因（带字段名）。
  final String message;

  @override
  String toString() => 'FrameFormatException: $message';
}

/// 解析一帧文本 JSON。
WireFrame parseFrame(String rawJson) {
  final decoded = jsonDecode(rawJson);
  if (decoded is! Map<String, Object?>) {
    throw const FrameFormatException('帧必须是 JSON 对象');
  }
  final type = decoded['t'];
  if (type is! String) {
    throw const FrameFormatException('缺少字符串字段 t');
  }
  switch (type) {
    case 'evt':
      // snapshot / delta 是 evt 下的 kind（主仓方案 §6.4 的层级约定）
      if (decoded['kind'] != 'snapshot') {
        return UnknownFrame(type: type, raw: decoded);
      }
      return SnapshotFrame.fromEnvelope(decoded);
    case 'err':
      return ErrFrame.fromEnvelope(decoded);
    default:
      return UnknownFrame(type: type, raw: decoded);
  }
}

/// 取载荷对象（`p`），缺失即违规。
Map<String, Object?> _requirePayload(Map<String, Object?> map) {
  final value = map['p'];
  if (value is Map<String, Object?>) return value;
  throw const FrameFormatException('字段 p 缺失或不是对象');
}

/// 取必填非空字符串字段。
String _requireString(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is String && value.isNotEmpty) return value;
  throw FrameFormatException('字段 $key 缺失或不是非空字符串');
}

/// 取必填整数字段。
int _requireInt(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is int) return value;
  throw FrameFormatException('字段 $key 缺失或不是整数');
}

/// 取可选字符串字段。
String? _optionalString(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value == null) return null;
  if (value is String) return value;
  throw FrameFormatException('字段 $key 必须是字符串');
}
