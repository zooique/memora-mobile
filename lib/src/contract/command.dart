/// 上行命令帧构造（phone → host）。
///
/// 契约真源（按优先级）：
///   ① 宿主实现：`remoteBridgeProtocol.parseBridgeFrame` 的 `cmd` 分支 +
///      `remoteBridge.parseCommand` 的 `confirm_answer` 载荷校验；
///   ② 方案 §6.6（`confirm_answer { requestId, approved }` → `write_confirm_answer`）。
/// 本文件只做「按既定形状拼帧」——不复制宿主的裁决判据，也不猜字段。
part of 'frame.dart';

/// 构造一条 `send` 上行命令（手机发提示词，可附图片提案）。
///
/// 契约真源：宿主 `remoteBridge.parseCommand` 的 `send` 分支——载荷是 `{ text }`，
/// 空串 / 纯空白按「写坏」处理（宿主会断连），故这里先 fail-fast。
/// 图片的 `images` 是**加字段扩张**（`p` 无字段白名单，旧宿主忽略、旧帧不带此键）；
/// 真值仍由宿主 `ingestImage` 复算，本层只按声明形状拼帧。
/// 相位是否允许发（`running` / `confirm-pending` 会被宿主判 `busy`）归宿主裁决，本层不预判。
SendCommandFrame buildSendCommandFrame({
  required String rid,
  required String sid,
  required String text,
  List<ImageProposal>? images,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  if (text.trim().isEmpty) throw ArgumentError.value(text, 'text', '不能为空');
  if (images != null && !isImageCountAllowed(images.length)) {
    throw ArgumentError.value(images.length, 'images', '超过宿主一轮图片上限');
  }
  if (images != null) {
    for (final ImageProposal image in images) {
      if (image.base64.isEmpty) {
        throw ArgumentError.value(image.base64, 'images.base64', '不能为空');
      }
      if (image.mime.isEmpty) {
        throw ArgumentError.value(image.mime, 'images.mime', '不能为空');
      }
      if (image.width <= 0 || image.height <= 0) {
        throw ArgumentError.value(image, 'images.dimensions', '必须为正');
      }
    }
  }
  return SendCommandFrame(rid: rid, sid: sid, text: text, images: images);
}

/// `send` 上行命令帧（仅承载形状；序列化见 [toWireJson]）。
final class SendCommandFrame extends WireFrame {
  const SendCommandFrame({
    required this.rid,
    required this.sid,
    required this.text,
    this.images,
  });

  /// 上行请求 id（宿主错误帧按它回执）。
  final String rid;

  /// 目标会话定址。
  final String sid;

  /// 提示词正文（宿主原样交给 `handleInput`，本层不 trim——正文里的空白属用户意图）。
  final String text;

  /// 图片提案（缺省 = 旧帧形状；真值由宿主复算）。
  final List<ImageProposal>? images;

  /// 序列化为宿主可解析的 JSON 文本。
  String toWireJson() => jsonEncode({
    't': 'cmd',
    'ch': 'cmd',
    'rid': rid,
    'sid': sid,
    'kind': 'send',
    'p': <String, Object?>{
      'text': text,
      if (images != null && images!.isNotEmpty)
        'images': images!.map((ImageProposal image) => image.toJson()).toList(),
    },
  });
}

/// 构造一条 `stop` 上行命令（停止某会话在本窗口的运行）。
///
/// 契约真源：宿主 `remoteBridgeProtocol.ts` 的 `CmdFrame`（`p` 可省略）+
/// `remoteCommandParse.ts` 的 `stop` 分支（无业务载荷，只按 `sid` 定址）+
/// `remoteCommandRouter.routeStopCommand`（`stop` 列恒放行，`settled` 幂等成功，
/// `not-here` → `no_session`）。本层只拼形状，不预判相位（相位归宿主真值表）。
///
/// 为什么不下发 `p`：宿主对 `stop` 一律忽略载荷，写一个空对象只会造出「载荷语义」
/// 的假象，让后来的人以为手机能通过载荷表达第二套停止条件。
StopCommandFrame buildStopCommandFrame({
  required String rid,
  required String sid,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  return StopCommandFrame(rid: rid, sid: sid);
}

/// `stop` 上行命令帧（仅承载形状；序列化见 [toWireJson]）。
final class StopCommandFrame extends WireFrame {
  const StopCommandFrame({required this.rid, required this.sid});

  /// 上行请求 id（宿主拒绝时按它回执；成功不回 ack，只推相位增量）。
  final String rid;

  /// 目标会话定址。
  final String sid;

  /// 序列化为宿主可解析的 JSON 文本。
  String toWireJson() => jsonEncode({
    't': 'cmd',
    'ch': 'cmd',
    'rid': rid,
    'sid': sid,
    'kind': 'stop',
  });
}

/// 构造一条 `resume` 上行业务命令（解暂停，续跑同一轮）。
///
/// 契约真源：宿主 `remoteCommandParse.ts` 的 `resume` 分支（无业务载荷，只按 `sid` 定址）
/// + `remoteCommandPolicy` 的 `resume` 行——仅 `waiting-pause` 放行；`waiting-ask` 回
/// `stale_phase`（还卡在问答，解暂停也推进不了）；`idle` / `running` / `confirm-pending`
/// 回 `already_resumed`（**幂等成功，不是错误**）。
///
/// ⚠️ 与 ctl 帧 [ResumeCommandFrame] 同名不同义：那个是断线重连的**水位恢复**
/// （`t:'resume'` + `upSeq` / `recvSeq`），本帧是业务命令（`cmd.kind:'resume'`，无载荷）。
/// 两者不能互代——用错一个要么补不回漏掉的帧，要么续不动暂停的轮。
ResumeExecutionCommandFrame buildResumeExecutionCommandFrame({
  required String rid,
  required String sid,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  return ResumeExecutionCommandFrame(rid: rid, sid: sid);
}

/// `resume` 上行业务命令帧（解暂停；仅承载形状，序列化见 [toWireJson]）。
final class ResumeExecutionCommandFrame extends WireFrame {
  const ResumeExecutionCommandFrame({required this.rid, required this.sid});

  /// 上行请求 id（宿主拒绝时按它回执；成功不回 ack，只推相位增量）。
  final String rid;

  /// 目标会话定址。
  final String sid;

  /// 序列化为宿主可解析的 JSON 文本。
  String toWireJson() => jsonEncode({
    't': 'cmd',
    'ch': 'cmd',
    'rid': rid,
    'sid': sid,
    'kind': 'resume',
  });
}

/// 构造一条 `interject` 上行命令（运行中插话，不新开轮）。
///
/// 契约真源：宿主 `remoteCommandParse.ts` 的 `interject` 分支——载荷只取 `p.text`，
/// 与 `send` 同形；空串 / 纯空白按「写坏」处理（宿主会断连），故这里先 fail-fast。
/// 相位裁决归宿主 `remoteCommandPolicy` 的 `interject` 列（仅 `running` /
/// `confirm-pending` 放行，其余回 `stale_phase`），本层不预判。
///
/// 为什么没有 `images`：宿主插话执行面（`agent.interject()`）只接受文本，
/// 图片无法随插话投递；给帧加 `images` 只会造出「已发图」的假象。
InterjectCommandFrame buildInterjectCommandFrame({
  required String rid,
  required String sid,
  required String text,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  if (text.trim().isEmpty) throw ArgumentError.value(text, 'text', '不能为空');
  return InterjectCommandFrame(rid: rid, sid: sid, text: text);
}

/// `interject` 上行命令帧（仅承载形状；序列化见 [toWireJson]）。
final class InterjectCommandFrame extends WireFrame {
  const InterjectCommandFrame({
    required this.rid,
    required this.sid,
    required this.text,
  });

  /// 上行请求 id（宿主拒绝时按它回 `err`；受理不回 ack，只推该会话更新）。
  final String rid;

  /// 目标会话定址。
  final String sid;

  /// 插话正文（宿主原样交给 `agent.interject()`，本层不 trim）。
  final String text;

  /// 序列化为宿主可解析的 JSON 文本。
  String toWireJson() => jsonEncode({
    't': 'cmd',
    'ch': 'cmd',
    'rid': rid,
    'sid': sid,
    'kind': 'interject',
    'p': <String, Object?>{'text': text},
  });
}

/// 构造一条 `confirm_answer` 上行帧（M3 审批回执）。
///
/// `requestId` 必须来自已解析的 [ConfirmAttentionFrame.requestId]；调用方若传空串，
/// 宿主会把它判为写坏载荷并断连——在这里先 fail-fast，让错误停在手机侧而非线上。
///
/// `rid` 是上行请求 id（宿主错误帧按它回执）；`sid` 与 attention 的会话定址一致。
ConfirmAnswerCommandFrame buildConfirmAnswerFrame({
  required String rid,
  required String sid,
  required String requestId,
  required bool approved,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  if (requestId.isEmpty)
    throw ArgumentError.value(requestId, 'requestId', '不能为空');
  return ConfirmAnswerCommandFrame(
    rid: rid,
    sid: sid,
    requestId: requestId,
    approved: approved,
  );
}

/// 构造一条水位恢复上行帧（`t:"resume"`；§6.7）。
///
/// 契约真源：宿主 `remoteBridgeProtocol.parseBridgeFrame` 的 `resume` 分支——
/// `upSeq` / `recvSeq` 必须是非负整数，`sid` 可选（省略 = 一次恢复全部订阅会话）。
/// `recvSeq` 是手机声明但**不被信任**的提示：PC 会用回放窗验证后再定起点，
/// 故这里只保证形状合法，不作任何「我已收到」的断言。
ResumeCommandFrame buildResumeFrame({
  required int upSeq,
  required int recvSeq,
  String? sid,
}) {
  if (upSeq < 0) throw ArgumentError.value(upSeq, 'upSeq', '必须非负');
  if (recvSeq < 0) throw ArgumentError.value(recvSeq, 'recvSeq', '必须非负');
  if (sid != null && sid.isEmpty)
    throw ArgumentError.value(sid, 'sid', '不能为空串');
  return ResumeCommandFrame(upSeq: upSeq, recvSeq: recvSeq, sid: sid);
}

/// 水位恢复上行帧（仅承载形状；序列化见 [toWireJson]）。
final class ResumeCommandFrame extends WireFrame {
  const ResumeCommandFrame({
    required this.upSeq,
    required this.recvSeq,
    required this.sid,
  });

  final int upSeq;
  final int recvSeq;

  /// 省略 = 恢复全部订阅会话（逐会话由 PC 回 `resume_ok` / `reset_required`）。
  final String? sid;

  String toWireJson() => jsonEncode({
    't': 'resume',
    'upSeq': upSeq,
    'recvSeq': recvSeq,
    if (sid != null) 'sid': sid,
  });
}

/// `confirm_answer` 上行命令帧（仅承载形状；序列化见 [toWireJson]）。
final class ConfirmAnswerCommandFrame extends WireFrame {
  const ConfirmAnswerCommandFrame({
    required this.rid,
    required this.sid,
    required this.requestId,
    required this.approved,
  });

  final String rid;
  final String sid;
  final String requestId;
  final bool approved;

  /// 序列化为宿主可解析的 JSON 文本（用 jsonEncode 转义，避免手写引号注入）。
  String toWireJson() => jsonEncode({
    't': 'cmd',
    'ch': 'cmd',
    'rid': rid,
    'sid': sid,
    'kind': 'confirm_answer',
    'p': {'requestId': requestId, 'approved': approved},
  });
}

/// 构造一条 `answer` 上行命令（回答 `ask_user` 的提问）。
///
/// 契约真源：宿主 `remoteBridge.parseCommand` 的 `answer` 分支 → `readAnswers`
/// 只认载荷键 `answers`（字符串数组；缺键 / 非数组 / 含非字符串 ⇒ `malformed` 并断连）。
///
/// ⚠️ **位次即语义**：宿主 `toInputMessage` 原样透传，不 trim、不过滤、不重排。
/// 调用方必须严格按快照里 `questions` 的顺序生成 `answers`，缺项填空串而不得跳过，
/// 否则答非所问且没有任何测试会红。
AnswerCommandFrame buildAnswerCommandFrame({
  required String rid,
  required String sid,
  required List<String> answers,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  return AnswerCommandFrame(
    rid: rid,
    sid: sid,
    answers: List<String>.unmodifiable(answers),
  );
}

/// `answer` 上行帧（回答提问）。
final class AnswerCommandFrame extends WireFrame {
  const AnswerCommandFrame({
    required this.rid,
    required this.sid,
    required this.answers,
  });

  /// 请求号（宿主按它回 `cmd_ok`）。
  final String rid;

  /// 目标会话 id。
  final String sid;

  /// 作答（位次对应 `questions` 顺序）。
  final List<String> answers;

  /// 序列化为宿主可解析的 JSON 文本。
  String toWireJson() => jsonEncode({
    't': 'cmd',
    'ch': 'cmd',
    'rid': rid,
    'sid': sid,
    'kind': 'answer',
    'p': {'answers': answers},
  });
}

/// 构造一条 `remove_queued_input` 上行命令（撤回排队区的一条）。
///
/// 契约真源：宿主 `remoteCommandParse.ts` 的 `case 'remove_queued_input'` ——
/// 载荷只认 `p.index`，必须是非负整数；缺字段 / 小数 / 负数 / 字符串一律判 `malformed`
/// 并**按写坏断连**（`ws.close(1008)`，不是回一条 err）。
///
/// ⚠️ `index` 是**位置下标**（0-based，对应本端 `queuedInputs` 的当前顺序），
/// 不是 `QueuedInputItem.id`：id 是会话内递增序号、重启归零，拿它当地址在旧快照上必然错位。
/// 因为「位置」会随服务端变化漂移，越界时宿主回 `stale_phase`（手机据此重拉快照），
/// 所以本层不做本地预判，只保证形状合法。
RemoveQueuedInputCommandFrame buildRemoveQueuedInputFrame({
  required String rid,
  required String sid,
  required int index,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  if (index < 0) throw ArgumentError.value(index, 'index', '必须非负');
  return RemoveQueuedInputCommandFrame(rid: rid, sid: sid, index: index);
}

/// `remove_queued_input` 上行命令帧（仅承载形状；序列化见 [toWireJson]）。
final class RemoveQueuedInputCommandFrame extends WireFrame {
  const RemoveQueuedInputCommandFrame({
    required this.rid,
    required this.sid,
    required this.index,
  });

  /// 上行请求 id（宿主拒绝时按它回 `err`；成功不回 ack，改推一次队列帧）。
  final String rid;

  /// 目标会话定址。
  final String sid;

  /// 位置下标（0-based，对应 `queuedInputs` 当前顺序）。
  final int index;

  /// 序列化为宿主可解析的 JSON 文本。
  String toWireJson() => jsonEncode({
    't': 'cmd',
    'ch': 'cmd',
    'rid': rid,
    'sid': sid,
    'kind': 'remove_queued_input',
    'p': {'index': index},
  });
}

/// 构造一条 `clear_queued_inputs` 上行命令（清空整个排队区）。
///
/// 契约真源：宿主 `remoteCommandParse.ts` 的 `case 'clear_queued_inputs'` ——
/// **忽略一切载荷**（不让手机用载荷表达「清哪几条」，那与逐条撤回重复）。
/// 故本帧不写 `p`（与 `stop` 同一取舍：写一个空对象会造出载荷语义的假象）。
/// 空队列上执行是幂等的成功（宿主 `queueOp` 的 `clear` 返回 true），不是错误。
ClearQueuedInputsCommandFrame buildClearQueuedInputsFrame({
  required String rid,
  required String sid,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  return ClearQueuedInputsCommandFrame(rid: rid, sid: sid);
}

/// `clear_queued_inputs` 上行命令帧（仅承载形状；序列化见 [toWireJson]）。
final class ClearQueuedInputsCommandFrame extends WireFrame {
  const ClearQueuedInputsCommandFrame({required this.rid, required this.sid});

  /// 上行请求 id（宿主拒绝时按它回 `err`；成功不回 ack，改推一次队列帧）。
  final String rid;

  /// 目标会话定址。
  final String sid;

  /// 序列化为宿主可解析的 JSON 文本。
  String toWireJson() => jsonEncode({
    't': 'cmd',
    'ch': 'cmd',
    'rid': rid,
    'sid': sid,
    'kind': 'clear_queued_inputs',
  });
}
