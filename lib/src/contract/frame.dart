/// memora 手机端 · 帧封套解析（wire → DTO）
///
/// 契约真源（按优先级）：
///   ① 宿主实现：`hosts/memora-vscode/src/extension/host/remote/remoteBridge.ts`
///      的帧构造与 `remoteBridgeProtocol.ts` 的封套类型；
///   ② 方案 `docs/方案-手机远程控制-20261110.md` §6（27 条封套 / 错误码 / 层级约定）。
/// 本文件消费：`evt(kind=snapshot)`、`evt(kind=delta)` 五类
/// （`status` / `append_text` / `process_event` / `user_message` / `queue`）、`err`、`attention(kind=confirm)`
/// （M3 审批提醒，取 `requestId` 供回执定址）、`resume_ok`（水位可补）、
/// `reset_required`（水位不可补，须重拉快照）、`hello_ok`、`session_list_ok`
/// 与 `session_created`（握手、会话列表与手机直接新建，见 `handshake.dart`）、
/// `role_list_ok`（新建前选角色包）与 `fs_list_ok` / `fs_read_ok`（工作区文件，见 `fs.dart`）。
/// 其余封套一律解析成 [UnknownFrame] 透传——不猜字段、不静默丢弃。
/// 已消费的 `delta.p.kind` 载荷字段以主仓 §6.4.1 判别联合与宿主唯一构造点为真源：
/// `process_event` 只校验 `ProcessEvent` 各变体共有的四字段，具体 `type` 载荷原样透传，
/// 不复制内核判别联合。字段级契约由主仓 golden fixture 锁定；本仓不复制 `protocol.ts`。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'send_image.dart';

part 'snapshot.dart';
part 'rich_delta.dart';
part 'command.dart';
part 'handshake.dart';
part 'fs.dart';
part 'blob.dart';

/// 所有已解析帧的共同基类。
sealed class WireFrame {
  const WireFrame();
}

/// 本切片不认识的封套（含 `evt.kind != snapshot`、未消费的 `delta.p.kind`，例如 `draft`）。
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
/// **认识的封套缺字段是契约违规**（抛错），不许静默降级——
/// 静默降级会让「快照永远没到」表现为「手机没反应」，没有测试会红。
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
      // snapshot / delta 是 evt 下的 kind（方案 §6.4 的层级约定）。
      // kind 缺失 = 契约违规（宿主 `pushSnapshot` 恒带 kind），必须抛错而不是当未知帧吞掉。
      final kind = decoded['kind'];
      if (kind is! String) {
        throw const FrameFormatException('evt 帧缺少字符串字段 kind');
      }
      if (kind == 'snapshot') return SnapshotFrame.fromEnvelope(decoded);
      if (kind == 'delta') return _parseDelta(decoded);
      return UnknownFrame(type: type, raw: decoded);
    case 'err':
      return ErrFrame.fromEnvelope(decoded);
    case 'resume_ok':
      return ResumeOkFrame.fromEnvelope(decoded);
    case 'reset_required':
      return ResetRequiredFrame.fromEnvelope(decoded);
    case 'hello_ok':
      // 握手应答：缺 caps / limits 即契约违规（宿主 sendHelloOk 恒带）。
      return HelloOkFrame.fromEnvelope(decoded);
    case 'session_list_ok':
      return SessionListOkFrame.fromEnvelope(decoded);
    case 'session_created':
      return SessionCreatedFrame.fromEnvelope(decoded);
    case 'role_list_ok':
      // 角色包列表：缺 packs 即契约违规（宿主构造点恒带），单条坏数据由类内跳过
      return RoleListOkFrame.fromEnvelope(decoded);
    case 'fs_list_ok':
      // 文件列表：kind 判别根列表 / 目录（缺 kind 即违规，未知 kind 透传）
      return _parseFsListOk(decoded);
    case 'fs_read_ok':
      // 文本内容：缺 text / size 即违规（宿主构造点恒带）
      return FsFileFrame.fromEnvelope(decoded);
    case 'blob_data':
      // 图片字节分片：缺 seq / total / base64 即违规；手机逐片累积后拼接
      return BlobDataFrame.fromEnvelope(decoded);
    case 'attention':
      // kind 缺失 = 契约违规（宿主 buildConfirmAttentionFrame 恒带 kind）。
      final kind = decoded['kind'];
      if (kind is! String) {
        throw const FrameFormatException('attention 帧缺少字符串字段 kind');
      }
      if (kind != 'confirm') {
        // ask / settled / error 本切片不消费，原样透传（不是误当 confirm）
        return UnknownFrame(type: type, raw: decoded);
      }
      return ConfirmAttentionFrame.fromEnvelope(decoded);
    default:
      return UnknownFrame(type: type, raw: decoded);
  }
}

/// 解析 `evt(kind=delta)`：消费 §6.4.1 判别联合 + §6.4.2 用户气泡 + 队列整份替换，其余 kind 透传。
///
/// `p.kind` 缺失即契约违规（宿主各构造点恒带）——
/// 不能因为「本切片不消费某个 kind」就把缺 kind 的坏帧静默当未知放过。
WireFrame _parseDelta(Map<String, Object?> envelope) {
  final payload = _requirePayload(envelope);
  final kind = payload['kind'];
  if (kind is! String) {
    throw const FrameFormatException('delta.p.kind 缺失或不是字符串');
  }
  switch (kind) {
    case 'status':
      return StatusDeltaFrame.fromEnvelope(envelope);
    case 'append_text':
      return AppendTextDeltaFrame.fromEnvelope(envelope);
    case 'process_event':
      return ProcessEventDeltaFrame.fromEnvelope(envelope);
    case 'user_message':
      return UserMessageDeltaFrame.fromEnvelope(envelope);
    case 'queue':
      return QueueDeltaFrame.fromEnvelope(envelope);
    default:
      return UnknownFrame(type: 'evt', raw: envelope);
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

/// 取可选的非负整数字段（缺失 = null，不是 0）。
///
/// 必须区分「键不在」与「值为 0」：旧宿主没有该键，调用方要退回保守判据；
/// 新宿主写 0 是明确事实（例如「没有待裁决审批」）。
int? _optionalNonNegativeInt(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value == null) return null;
  if (value is int && value >= 0) return value;
  throw FrameFormatException('字段 $key 必须是非负整数');
}
