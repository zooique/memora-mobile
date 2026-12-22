/// 握手与会话列表帧（上行构造 + 下行解析）
///
/// 契约真源（按优先级）：
///   ① 宿主实现：`hosts/memora-vscode/src/extension/host/remote/remoteBridgeProtocol.ts`
///      的 `HelloFrame` / `SessionListFrame` / `HelloOkFrame` / `SessionListOkFrame`
///      与 `remoteBridge.handleHello` / `handleSessionList`；
///   ② 方案 `docs/方案-手机远程控制-20261110.md` §6.2（hello / hello_ok 字段）与 §6.3（会话列表子集）。
/// 本文件只做「按既定形状拼帧 / 取字段」——不复制宿主的裁决判据，也不猜字段。
///
/// 边界：
///   - 上行只构造握手期最小帧（hello / session_list / sub）；写命令仍归 `command.dart`；
///   - 下行只解析本切片消费的两条（hello_ok / session_list_ok），其余封套继续走 [UnknownFrame]；
///   - `session_summary` 的 `origin` / `lastOutcome` 按**原始字符串**透传，不做枚举收窄——
///     宿主将来新增取值时，手机应继续渲染而不是整帧解析失败。
part of 'frame.dart';

// ─── 上行帧构造（phone → host） ───────────────────────────────────────

/// 握手帧（连接后第一帧，宿主在此之前只受理 hello）。
final class HelloFrame extends WireFrame {
  const HelloFrame({
    required this.deviceId,
    required this.nonce,
    required this.phoneFp,
    required this.mode,
    required this.pid,
  });

  /// 设备展示名（宿主记入设备表 `name` 字段；不是身份判据）。
  final String deviceId;

  /// 一次性随机串（宿主只要求非空，不做重放校验）。
  final String nonce;

  /// 手机证书 DER 的 SHA-256（全大写 hex）——宿主会与 TLS 证书指纹逐字比对。
  final String phoneFp;

  /// 连接模式：null = 回环档；`direct` / `tunnel` = 直连 / 隧道档（须带 [pid]）。
  final String? mode;

  /// 一次性配对口令（仅未配对时宿主会校验；已配对连接可省）。
  final String? pid;

  /// 序列化为宿主可解析的 JSON 文本。
  String toWireJson() => jsonEncode(<String, Object?>{
    't': 'hello',
    'v': 1,
    'deviceId': deviceId,
    'nonce': nonce,
    'phoneFp': phoneFp,
    if (mode != null) 'mode': mode,
    if (pid != null) 'pid': pid,
  });
}

/// 构造一条 `hello` 上行帧。
///
/// [passcode] 非空时按方案 §5.3 视为直连档（`mode: 'direct'`）；调用方可显式覆盖 [mode]。
/// 空串一律 fail-fast：宿主把空 `deviceId` / `phoneFp` 判为坏帧并断连，
/// 错误应在手机侧暴露，而不是变成线上「连上又立刻断」。
HelloFrame buildHelloFrame({
  required String deviceId,
  required String nonce,
  required String phoneFp,
  String? passcode,
  String? mode,
}) {
  if (deviceId.isEmpty) throw ArgumentError.value(deviceId, 'deviceId', '不能为空');
  if (nonce.isEmpty) throw ArgumentError.value(nonce, 'nonce', '不能为空');
  if (phoneFp.isEmpty) throw ArgumentError.value(phoneFp, 'phoneFp', '不能为空');
  if (passcode != null && passcode.isEmpty) {
    throw ArgumentError.value(passcode, 'passcode', '不能为空串');
  }
  final String? effectiveMode = mode ?? (passcode == null ? null : 'direct');
  return HelloFrame(
    deviceId: deviceId,
    nonce: nonce,
    phoneFp: phoneFp,
    mode: effectiveMode,
    pid: passcode,
  );
}

/// 会话列表请求帧（跨会话帧，**不带 sid**）。
final class SessionListRequestFrame extends WireFrame {
  const SessionListRequestFrame({required this.rid});

  /// 上行请求 id；宿主错误帧按它定址（可省）。
  final String? rid;

  String toWireJson() => jsonEncode(<String, Object?>{
    't': 'session_list',
    if (rid != null) 'rid': rid,
  });
}

/// 构造一条 `session_list` 上行帧。
SessionListRequestFrame buildSessionListFrame({String? rid}) {
  if (rid != null && rid.isEmpty) {
    throw ArgumentError.value(rid, 'rid', '不能为空串');
  }
  return SessionListRequestFrame(rid: rid);
}

/// 订阅帧（订阅后宿主立即推一帧 `evt{kind:'snapshot'}`）。
final class SubFrame extends WireFrame {
  const SubFrame({required this.sid});

  /// 会话定址。
  final String sid;

  String toWireJson() => jsonEncode(<String, Object?>{'t': 'sub', 'sid': sid});
}

/// 构造一条 `sub` 上行帧。
SubFrame buildSubFrame({required String sid}) {
  if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
  return SubFrame(sid: sid);
}

/// 新建会话请求帧（跨会话帧，**不带 sid**——sid 正是这次要拿的东西）。
///
/// 契约真源：宿主 `remoteBridgeProtocol.parseBridgeFrame` 的 `session_create` 分支
/// （`rid` 必填；`title` 可省，空串/纯空白按未给）。宿主回 `session_created{rid,sid,title}`
/// 或 `err{rid,code}`；两类都按 `rid` 配对。
final class SessionCreateRequestFrame extends WireFrame {
  const SessionCreateRequestFrame({
    required this.rid,
    required this.title,
    required this.role,
  });

  /// 上行请求 id（回执与错误帧都按它定址）。
  final String rid;

  /// 会话标题（null = 让宿主用默认标题）。
  final String? title;

  /// 要用的角色包名（null = 不指定，宿主走「用户默认 → 兜底包」链）。
  ///
  /// 手机传的是**用户选择**，不是已校验事实：宿主会过角色包目录编目，失效名按未指定处理。
  final String? role;

  String toWireJson() => jsonEncode(<String, Object?>{
    't': 'session_create',
    'rid': rid,
    if (title != null) 'title': title,
    if (role != null) 'role': role,
  });
}

/// 构造一条 `session_create` 上行帧。
///
/// `rid` 空串 fail-fast：宿主会把它判坏帧并断连；标题 / 角色名空串归一为「未给」，
/// 不在手机侧保留一个「空标题 / 空角色」这种假意图。
SessionCreateRequestFrame buildSessionCreateFrame({
  required String rid,
  String? title,
  String? role,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  final String trimmedTitle = (title ?? '').trim();
  final String trimmedRole = (role ?? '').trim();
  return SessionCreateRequestFrame(
    rid: rid,
    title: trimmedTitle.isEmpty ? null : trimmedTitle,
    role: trimmedRole.isEmpty ? null : trimmedRole,
  );
}

/// 角色包列表请求（`role_list`；跨会话，不带 sid）。
///
/// 手机「＋」在**建会话之前**取一次：此刻没有任何 sid 可定址，与 `session_list` 同族。
final class RoleListRequestFrame extends WireFrame {
  const RoleListRequestFrame({required this.rid});

  /// 请求 id（宿主回执原样带回，用于对账；不参与定址）。
  final String rid;

  String toWireJson() =>
      jsonEncode(<String, Object?>{'t': 'role_list', 'rid': rid});
}

/// 构造一条 `role_list` 上行帧（`rid` 空串 fail-fast，与其它请求帧同口径）。
RoleListRequestFrame buildRoleListFrame({required String rid}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  return RoleListRequestFrame(rid: rid);
}

// ─── 下行帧解析（host → phone） ───────────────────────────────────────

/// 握手应答（`t:"hello_ok"`）。
///
/// `caps` 是 PC **单向声明**（无上行协商）；`limits.maxFrame` 是单帧上限，
/// `limits.credit` 在 profile 2 恒 0（无背压）。
final class HelloOkFrame extends WireFrame {
  const HelloOkFrame({
    required this.serverTime,
    required this.pcId,
    required this.caps,
    required this.maxFrame,
    required this.credit,
    required this.assistantSid,
  });

  /// 从 `hello_ok` 封套构造；缺必填字段即抛 [FrameFormatException]。
  factory HelloOkFrame.fromEnvelope(Map<String, Object?> envelope) {
    final Map<String, Object?> limits = _requireMap(envelope, 'limits');
    return HelloOkFrame(
      serverTime: _requireInt(envelope, 'serverTime'),
      pcId: _requireString(envelope, 'pcId'),
      caps: _requireStringList(envelope, 'caps'),
      maxFrame: _requireInt(limits, 'maxFrame'),
      credit: _requireInt(limits, 'credit'),
      assistantSid: _optionalString(envelope, 'assistantSid'),
    );
  }

  /// PC 当前时刻（epoch ms；手机只在需要校时/排查时使用）。
  final int serverTime;

  /// PC 稳定标识（多窗口区分用）。
  final String pcId;

  /// PC 下行能力声明（`process_events` / `role_list`；手机不得据此推断权限档）。
  final List<String> caps;

  /// 单帧字节上限。
  final int maxFrame;

  /// 背压 credit（profile 2 恒 0 = 不启用）。
  final int credit;

  /// 助手会话 id（宿主按工作区指针下发；可能缺省）。
  final String? assistantSid;
}

/// 会话摘要（宿主 `session_list_ok.sessions` 的一行）。
///
/// 与宿主 `BridgeSessionSummary` 同形；`origin` / `lastOutcome` 保持原始字符串
/// （宿主可新增取值，手机不做封闭枚举）。
final class SessionSummary {
  const SessionSummary({
    required this.sessionId,
    required this.title,
    required this.updatedAt,
    required this.messageCount,
    required this.origin,
    required this.lastOutcome,
    this.pendingConfirmCount,
    this.activeRolePackName,
  });

  /// 从一条 JSON 对象构造；缺 `sessionId` / `title` / `updatedAt` 即抛。
  factory SessionSummary.fromJson(Map<String, Object?> json) {
    return SessionSummary(
      sessionId: _requireString(json, 'sessionId'),
      title: _requireString(json, 'title'),
      updatedAt: _requireString(json, 'updatedAt'),
      messageCount: _optionalInt(json, 'messageCount'),
      origin: _optionalString(json, 'origin'),
      lastOutcome: _optionalString(json, 'lastOutcome'),
      pendingConfirmCount: _optionalInt(json, 'pendingConfirmCount'),
      activeRolePackName: _optionalString(json, 'activeRolePackName'),
    );
  }

  /// 会话定址（订阅与命令都用它）。
  final String sessionId;

  /// 会话标题。
  final String title;

  /// 最近更新时间（ISO 字符串，宿主原样给出）。
  final String updatedAt;

  /// 消息条数（宿主可能省略）。
  final int? messageCount;

  /// 来源标记（`user` / `hosted`；未知值透传）。
  final String? origin;

  /// 最近一轮结果（`completed` / `interrupted` / `unsettled`；未知值透传）。
  ///
  /// 内核的 `pending` **不下发**（缺省即「正在跑 / 查不到」）：结局在收场前不存在，
  /// 下发会把未收场的轮说成「未收场」并让它看上去是上一轮的结论
  /// （`SESSION-TILE-OUTCOME-STALE-1`）。
  final String? lastOutcome;

  /// 该会话当前待裁决的审批数（0 / 缺省 = 没有待审批）。
  final int? pendingConfirmCount;

  /// 该会话记录的角色包名（缺省 = 从未选过 / 旧档案）。
  final String? activeRolePackName;

  /// 复制并覆盖待审批数（列表角标随提醒 / 裁决局部更新，不重拉整张列表）。
  ///
  /// ⚠️ 本类新增字段时必须同步这里：Dart 没有对象展开式拷贝，漏一行就是静默丢字段
  /// （不报错、角标照常，只是新字段在局部更新后消失）。
  SessionSummary withPendingConfirmCount(int? count) => SessionSummary(
    sessionId: sessionId,
    title: title,
    updatedAt: updatedAt,
    messageCount: messageCount,
    origin: origin,
    lastOutcome: lastOutcome,
    pendingConfirmCount: count,
    activeRolePackName: activeRolePackName,
  );
}

/// 宿主派发清单的一行（`session_list_ok.dispatchedSessions` 元素）。
///
/// 形状与宿主 `SessionListOkFrame.dispatchedSessions` 同构（sid / title / via）。
/// 手机只把它当「派活卡的存在性与展示名」读口；卡插在哪一轮由快照轮的
/// `dispatchedTo` 记录决定（身份 = sid + roundId，见 `ui/dispatch_cards.dart`），
/// 本类不承担位置语义。
final class DispatchedSession {
  const DispatchedSession({required this.sid, required this.title, this.via});

  /// 从一条 JSON 对象构造；缺 `sid` 即抛（没有定址键的派发清单无法导航）。
  factory DispatchedSession.fromJson(Map<String, Object?> json) {
    return DispatchedSession(
      sid: _requireString(json, 'sid'),
      title: _optionalString(json, 'title') ?? '',
      via: _optionalString(json, 'via'),
    );
  }

  /// 派发目标会话 id。
  final String sid;

  /// 宿主下发的展示名（空串 = 宿主没有真名；手机仍按 sid 查会话列表，缺省回落 sid）。
  final String title;

  /// 派发形态（`delegate` / `create`；原始字符串透传，未知取值不收窄）。
  final String? via;
}

/// 会话列表应答（`t:"session_list_ok"`）。
final class SessionListOkFrame extends WireFrame {
  const SessionListOkFrame({
    required this.sessions,
    required this.archivedIds,
    required this.assistantSid,
    this.dispatchedSessions = const <DispatchedSession>[],
    this.runningIds = const <String>[],
  });

  /// 从 `session_list_ok` 封套构造；`sessions` 元素不是对象即抛。
  ///
  /// `dispatchedSessions` / `runningIds` 是**可选键**：旧宿主不下发时按空表降级
  /// （= 不显示派活卡 / 不显示运行态），不是契约违规；键存在但形状不符才抛。
  factory SessionListOkFrame.fromEnvelope(Map<String, Object?> envelope) {
    final List<Object?> raw = _requireList(envelope, 'sessions');
    final List<SessionSummary> sessions = <SessionSummary>[];
    for (final Object? item in raw) {
      if (item is! Map<String, Object?>) {
        throw const FrameFormatException('字段 sessions 的元素必须是对象');
      }
      sessions.add(SessionSummary.fromJson(item));
    }
    final List<DispatchedSession> dispatchedSessions = <DispatchedSession>[];
    for (final Object? item in _optionalList(envelope, 'dispatchedSessions')) {
      if (item is! Map<String, Object?>) {
        throw const FrameFormatException('字段 dispatchedSessions 的元素必须是对象');
      }
      dispatchedSessions.add(DispatchedSession.fromJson(item));
    }
    final List<String> runningIds = <String>[];
    for (final Object? item in _optionalList(envelope, 'runningIds')) {
      if (item is! String || item.isEmpty) {
        throw const FrameFormatException('字段 runningIds 的元素必须是非空字符串');
      }
      runningIds.add(item);
    }
    return SessionListOkFrame(
      sessions: sessions,
      archivedIds: _requireStringList(envelope, 'archivedIds'),
      assistantSid: _optionalString(envelope, 'assistantSid'),
      dispatchedSessions: dispatchedSessions,
      runningIds: runningIds,
    );
  }

  /// 会话摘要列表（宿主顺序即展示顺序）。
  final List<SessionSummary> sessions;

  /// 已归档会话 id（列表默认不展示，但保留供筛选）。
  final List<String> archivedIds;

  /// 助手会话 id（可能缺省）。
  final String? assistantSid;

  /// 宝派发过的工作会话清单（缺省 / 旧宿主 = 空表，不显示派活卡）。
  final List<DispatchedSession> dispatchedSessions;

  /// 派发清单内正在跑流的会话 id（缺省 = 不显示运行态；不是全局在跑集合）。
  final List<String> runningIds;
}

/// 新建会话回执（`t:"session_created"`）。
///
/// `sid` 由宿主在创建那一刻生成并下发——手机**不得**自造或从列表差分反推：
/// 身份必须由创建方生产，派生型身份会让「创建」与「首个事件」之间出现无身份窗口。
/// 三个必填字段：`rid` 配对本次请求，`sid`/`title` 是宿主实际落成的事实。
final class SessionCreatedFrame extends WireFrame {
  const SessionCreatedFrame({
    required this.rid,
    required this.sid,
    required this.title,
    required this.role,
  });

  /// 从 `session_created` 封套构造；缺任一必填字段即抛 [FrameFormatException]。
  factory SessionCreatedFrame.fromEnvelope(Map<String, Object?> envelope) {
    return SessionCreatedFrame(
      rid: _requireString(envelope, 'rid'),
      sid: _requireString(envelope, 'sid'),
      title: _requireString(envelope, 'title'),
      role: _optionalString(envelope, 'role'),
    );
  }

  /// 与上行 `session_create.rid` 同值。
  final String rid;

  /// 宿主创建出的会话 id（订阅与命令都用它）。
  final String sid;

  /// 宿主实际写入的展示名（不是手机传入值——手机传的标题可能被宿主规范化）。
  final String title;

  /// 宿主实际落进会话元数据的角色包名（null = 未指定 / 手机选的名字被目录校验回落）。
  ///
  /// 手机只能拿它来回填界面：用自己选的名字回填，一旦宿主回落就是造假事实。
  final String? role;
}

/// 一个可选角色包（`role_list_ok.packs` 的一行）。
///
/// 三字段与宿主 `BridgeRolePackMeta` 同形；`displayName` 缺省时宿主已回落为 `name`，
/// 手机不再二次回落（两处回落会各自漂移）。
final class RolePackMeta {
  const RolePackMeta({
    required this.name,
    required this.displayName,
    required this.description,
  });

  /// 从一条 JSON 对象构造；缺 `name` 即抛（没有名字的包无法回传给宿主）。
  factory RolePackMeta.fromJson(Map<String, Object?> json) {
    return RolePackMeta(
      name: _requireString(json, 'name'),
      displayName:
          _optionalString(json, 'displayName') ?? _requireString(json, 'name'),
      description: _optionalString(json, 'description') ?? '',
    );
  }

  /// 角色包名（写进会话 meta 的值，**不是**展示名）。
  final String name;

  /// 展示名（列表上给人看的）。
  final String displayName;

  /// 一句话定位描述（可为空串）。
  final String description;
}

/// 角色包列表应答（`t:"role_list_ok"`）。
///
/// `defaultName` = 宿主的用户级默认包（没设过 = null）；手机只用来预选，
/// 不据此写 meta（写 meta 的是宿主）。
final class RoleListOkFrame extends WireFrame {
  const RoleListOkFrame({
    required this.rid,
    required this.packs,
    required this.defaultName,
  });

  /// 从 `role_list_ok` 封套构造；`packs` 不是数组即抛。
  factory RoleListOkFrame.fromEnvelope(Map<String, Object?> envelope) {
    final List<Object?> raw = _requireList(envelope, 'packs');
    final List<RolePackMeta> packs = <RolePackMeta>[];
    for (final Object? item in raw) {
      // 单条坏数据跳过（不拖垮整张列表：没有列表用户连「不指定角色」都没得选）
      if (item is! Map<String, Object?>) continue;
      if (item['name'] is! String || (item['name'] as String).isEmpty) continue;
      packs.add(RolePackMeta.fromJson(item));
    }
    return RoleListOkFrame(
      rid: _optionalString(envelope, 'rid'),
      packs: packs,
      defaultName: _optionalString(envelope, 'defaultName'),
    );
  }

  /// 与上行 `role_list.rid` 同值（可能缺省）。
  final String? rid;

  /// 可选角色包（宿主已按「工作包」过滤并排序）。
  final List<RolePackMeta> packs;

  /// 用户级默认角色包名（null = 没设过）。
  final String? defaultName;
}

/// 取可选数组字段（缺省 / null = 空表；类型不符即违规）。
///
/// 与 `_requireList` 的边界：可选项「缺省」是旧宿主的兼容面（降级为空），
/// 而「存在但不是数组」是契约违规——静默当空表会把宿主 bug 伪装成「没有数据」。
List<Object?> _optionalList(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) return const <Object?>[];
  if (value is List<Object?>) return value;
  throw FrameFormatException('字段 $key 必须是数组');
}

/// 取可选整数字段（缺省或 null = null；类型不符即违规）。
int? _optionalInt(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) return null;
  if (value is int) return value;
  throw FrameFormatException('字段 $key 必须是整数');
}
