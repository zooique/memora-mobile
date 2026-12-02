/// 远程桥 WebSocket 客户端（手机 → PC）
///
/// 职责只有三件：**建连（复用 mTLS 固定）→ 发握手 / 订阅帧 → 把下行文本交给 [parseFrame]**。
/// 帧形状与语义都不在这里定义：构造用 `handshake.dart` / `command.dart`，
/// 解析用 `frame.dart`，契约真源在主仓宿主（见 `.trae/rules/contract-source.md`）。
///
/// 安全模型：TLS 配置完全复用 [PinnedTlsClient.createHttpClient]（客户端证书 + 服务端 DER 等值固定），
/// 本文件不另建 `SecurityContext`——两份 TLS 配置必然漂移，且漂移只会在真机上暴露。
/// [BridgeClient.loopback] 是**开发验证专用**的明文档（方案 profile 2：只绑 127.0.0.1、
/// 无配对、只放行 `answer`），存在的唯一理由是「同一台机器上用桌面壳连真宿主」。
///
/// 边界（写清楚，避免被读成「链路已完成」）：
///   - 不维护重连策略：断线后怎么恢复由调用方（`BridgeConnectionController`）决定；
///   - 不发 `resume`：构造帧（`buildResumeFrame`）与回执解析已在契约层备好，运行时未接，
///     当前恢复路径是「重连 + 重新订阅 + 全量快照」；
///   - 请求一律「发一帧、等一个回执」，不做多路复用状态机。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../contract/frame.dart';
import 'pinned_tls_client.dart';
import 'remote_timeouts.dart';

/// 宿主以 `err` 帧拒绝了本次请求或握手。
final class BridgeErrorException implements Exception {
  const BridgeErrorException({
    required this.phase,
    required this.code,
    required this.message,
  });

  /// 出错阶段：`handshake`（hello 被拒）或 `request`（会话列表等被拒）。
  final String phase;

  /// 宿主固定错误码（如 `bad_passcode` / `forbidden` / `no_session`）。
  final String code;

  /// 宿主附带的说明（可能缺省）。
  final String? message;

  @override
  String toString() =>
      'BridgeErrorException($phase, $code${message == null ? '' : ', $message'})';
}

/// hello 已发出、但在批准时限内没有等到宿主应答。
///
/// 与普通 [TimeoutException] 分开的类型：建连超时说明这个端点拨不通，可以换地址再试；
/// 而 hello 超时说明「已经连上这台 PC，只是批准窗口没等到」——换端点只会再弹一次窗，
/// 调用方必须据此中止回退（见 `BridgeConnectionController._connectSaved`）。
final class HandshakeTimeoutException extends TimeoutException {
  /// 构造。
  ///
  /// @param message 可读原因（进日志 / 错误文案）
  HandshakeTimeoutException(String message) : super(message);
}

/// 单帧等待上限（超过即判定链路异常，避免 await 永久挂起）。
const Duration _frameTimeout = Duration(seconds: 15);

/// 图片字节（blob）等待上限（比分帧超时短：旧宿主无 blob handler 会静默丢弃，
/// 用较短上限尽快降级为文字卡，而不是让用户对着空白等 15 秒）。
const Duration _blobTimeout = Duration(seconds: 10);

/// 连接控制器依赖的桥能力面（窄接口）。
///
/// 为什么单独抽接口：控制器需要「建连 → 取列表 → 订阅 / 发帧」这一整组能力，
/// 但测试不应该真的开 socket。接口只声明控制器实际调用的方法，真实实现是
/// [BridgeClient]；测试注入假实现即可覆盖多端点回退的编排（顺序 / 中止 / 文案 / 预算）。
/// 接口里不放 TLS 配置、`loopback` 构造这些实现细节——它们不该成为控制器的依赖。
abstract interface class RemoteBridge {
  /// 下行帧流（旁听用；请求-应答仍走各自 await）。
  Stream<WireFrame> get frames;

  /// 建连并完成 hello 握手。
  ///
  /// @param connectTimeout 连接阶段（TCP/TLS）上限；null = 沿用平台默认。
  /// @param helloTimeout hello 应答等待上限；null = 有口令（首次配对）用
  ///   [remoteApprovalPhaseTimeout]，否则沿用 `connectTimeout` 的剩余预算。
  Future<HelloOkFrame> open({Duration? connectTimeout, Duration? helloTimeout});

  /// 请求会话列表（`timeout` 缺省沿用单帧全局上限）。
  Future<SessionListOkFrame> requestSessionList({Duration? timeout});

  /// 新建会话。
  Future<SessionCreatedFrame> createSession({String? title, String? role});

  /// 取可选角色包列表。
  Future<RoleListOkFrame> requestRoleList();

  /// 取工作区根名称列表。
  Future<FsRootsFrame> requestFsRoots();

  /// 列某根下某相对路径。
  Future<FsDirFrame> requestFsList({required int root, required String path});

  /// 读某根下某相对路径的文本。
  Future<FsFileFrame> requestFsRead({required int root, required String path});

  /// 按 sha256 + mime 取图片字节（`blob_get` 多片累积后拼接）。
  Future<Uint8List> requestBlob({required String ref, String? mime});

  /// 订阅某会话并返回首帧快照。
  Future<SnapshotFrame> subscribe(String sid);

  /// 发送一帧原始 JSON 文本。
  void sendRaw(String jsonText);

  /// 关闭连接（幂等）。
  Future<void> close();
}

/// 远程桥客户端（一个实例 = 一条连接）。
final class BridgeClient implements RemoteBridge {
  /// 构造客户端（LAN / 直连档：wss + 证书固定）。
  ///
  /// [pinned] 决定 TLS 证书与 DER 固定；[phoneFp] 必须是手机证书 DER 的
  /// SHA-256（全大写 hex）——宿主会与 TLS 层拿到的指纹逐字比对，不一致直接断开。
  BridgeClient({
    required this.host,
    required this.port,
    required PinnedTlsClient pinned,
    required this.deviceId,
    required this.phoneFp,
    this.passcode,
  }) : pinned = pinned {
    _validate();
  }

  /// 构造客户端（**回环档 / profile 2，仅开发验证**）。
  ///
  /// 回环档没有 TLS、没有配对、没有证书：宿主只绑 `127.0.0.1` 且只放行 `answer`。
  /// 它存在只为「同一台机器上用桌面壳连真宿主」——真机/配对流程不走这里（方案 §19.3）。
  /// 因此 `hello.phoneFp` 发占位串（回环档宿主不校验）。
  BridgeClient.loopback({
    required this.host,
    required this.port,
    required this.deviceId,
  }) : pinned = null,
       phoneFp = 'loopback',
       passcode = null {
    _validate();
  }

  /// 宿主地址（IP 或主机名）。
  final String host;

  /// 宿主桥端口。
  final int port;

  /// mTLS 固定客户端（证书与 DER 固定的唯一来源）；null = 回环档。
  final PinnedTlsClient? pinned;

  /// 设备展示名（宿主记入设备表，不作身份判据）。
  final String deviceId;

  /// 手机证书 DER 的 SHA-256（全大写 hex）；回环档为占位串。
  final String phoneFp;

  /// 一次性配对口令；已配对设备可省略。
  final String? passcode;

  /// 构造期参数校验（两档共用；回环档也要求地址/端口/设备名非空）。
  void _validate() {
    if (host.isEmpty) throw ArgumentError.value(host, 'host', '不能为空');
    if (port <= 0 || port > 65535)
      throw ArgumentError.value(port, 'port', '必须在 1..65535');
    if (deviceId.isEmpty)
      throw ArgumentError.value(deviceId, 'deviceId', '不能为空');
    if (phoneFp.isEmpty) throw ArgumentError.value(phoneFp, 'phoneFp', '不能为空');
  }

  /// 下行帧流（广播）。等待中的请求也会消费同一条流，故它只适合「旁听」，
  /// 不能拿它当唯一消费面来做请求-应答配对。
  Stream<WireFrame> get frames => _frames.stream;

  /// 握手应答（[open] 成功后非 null）。
  HelloOkFrame? get helloOk => _helloOk;

  /// WS 连接。
  WebSocket? _socket;

  /// TLS HTTP 客户端（WS 升级与后续连接复用同一份配置）。
  HttpClient? _httpClient;

  /// 订阅句柄（close 时取消）。
  StreamSubscription<dynamic>? _subscription;

  /// 下行帧广播控制器。
  final StreamController<WireFrame> _frames =
      StreamController<WireFrame>.broadcast();

  /// 握手应答缓存。
  HelloOkFrame? _helloOk;

  /// 是否已关闭（close 幂等判据）。
  bool _closed = false;

  /// 建立连接并完成 hello 握手。
  ///
  /// @param connectTimeout 连接阶段上限（TCP/TLS 建连）：只约束建连，不再顺带约束
  ///   「等 PC 人工批准」。null = 沿用平台默认（旧调用方行为不变）。
  /// @param helloTimeout hello 应答等待上限；null 时：带口令（首次配对）用
  ///   [remoteApprovalPhaseTimeout]，否则沿用 `connectTimeout` 的剩余预算。
  /// @returns 宿主 `hello_ok` 帧
  /// @throws BridgeErrorException 宿主以 `err` 拒绝握手
  /// @throws HandshakeTimeoutException hello 已发出但等待应答超时
  /// @throws TimeoutException 连接阶段超时
  Future<HelloOkFrame> open({
    Duration? connectTimeout,
    Duration? helloTimeout,
  }) async {
    if (_closed) throw StateError('BridgeClient 已关闭');
    if (_socket != null) throw StateError('BridgeClient 已连接');
    // 单端点总时限的计时起点（null = 旧调用方，不收紧任何阶段）
    final Stopwatch? attemptClock = connectTimeout == null
        ? null
        : (Stopwatch()..start());
    // 剩余时限（已耗尽时返回 zero，由调用点决定是「拒绝继续」还是「立即超时」）
    Duration? remainingBudget() {
      final Duration? budget = connectTimeout;
      if (budget == null || attemptClock == null) return null;
      final Duration left = budget - attemptClock.elapsed;
      return left.isNegative ? Duration.zero : left;
    }

    // 批准阶段时限（真源见 remote_timeouts.dart）：显式传入优先；
    // 首次配对（带口令）必须用独立的长时限，不能与建连共享 4 秒。
    final Duration? approvalTimeout =
        helloTimeout ?? (passcode != null ? remoteApprovalPhaseTimeout : null);

    // 两档的差别只在这一处：LAN/直连走 wss + 证书固定，回环档走明文 ws（仅本机）
    HttpClient? client;
    final PinnedTlsClient? pin = pinned;
    if (pin == null) {
      // 回环档原本不建 HttpClient；给了时限才建一个，让明文连接也有上限
      client = connectTimeout == null
          ? null
          : (HttpClient()..connectionTimeout = connectTimeout);
      _httpClient = client;
    } else {
      client = pin.createHttpClient();
      // 固定证书的 HttpClient 默认 10s；回退场景按调用方给的单端点时限收紧
      if (connectTimeout != null) client.connectionTimeout = connectTimeout;
      _httpClient = client;
    }
    final WebSocket socket = await WebSocket.connect(
      pin == null ? 'ws://$host:$port/' : 'wss://$host:$port/',
      customClient: client,
    );
    // 建连期间被 close() 掉：立即释放，不让「已关闭的客户端」持有一条活连接
    if (_closed) {
      await socket.close();
      client?.close(force: true);
      throw StateError('BridgeClient 在连接过程中被关闭');
    }
    _socket = socket;
    // 半开检测：移动网络 / 切后台后 TCP 可能已死，但本地 WebSocket 无感知——
    // UI 仍显示「已连接」，上行帧（如 answer）被静默丢弃，用户只看到「点了没反应」。
    // pingInterval 让底层在收不到 pong 时主动关闭，经 onDone/onError 落到连接失败分支。
    socket.pingInterval = const Duration(seconds: 20);
    _subscription = socket.listen(
      _onRaw,
      onError: (Object error, StackTrace stackTrace) => _fail(error),
      onDone: _onDone,
      cancelOnError: false,
    );

    // 先挂等待再发帧：宿主对合法 hello 的应答可能在任何时刻到达，
    // 「先发后等」会把已到达的帧丢进广播流（无订阅者时即丢失）。
    // 批准阶段有自己的时限：不把「等用户点允许」算进 4 秒建连预算。
    final Duration? replyTimeout = approvalTimeout ?? remainingBudget();
    if (replyTimeout != null && replyTimeout <= Duration.zero) {
      throw TimeoutException('端点建连后已用尽单端点时限（$connectTimeout）');
    }
    final Future<WireFrame> reply = _awaitFrame(
      (WireFrame frame) => frame is HelloOkFrame || frame is ErrFrame,
      timeout: replyTimeout,
    );
    _send(
      buildHelloFrame(
        deviceId: deviceId,
        nonce: 'nonce-${DateTime.now().microsecondsSinceEpoch}',
        phoneFp: phoneFp,
        passcode: passcode,
      ).toWireJson(),
    );
    // 「连上了但不是本宿主」也要及时止损：hello 应答同样受时限约束
    final WireFrame result;
    try {
      result = await reply;
    } on TimeoutException {
      // 到这里 socket 已建立、hello 已发出：换端点重试只会再触发一次批准弹窗
      throw HandshakeTimeoutException(
        '等待宿主应答超时（${replyTimeout ?? _frameTimeout}）',
      );
    }
    if (result is ErrFrame) {
      throw BridgeErrorException(
        phase: 'handshake',
        code: result.code,
        message: result.msg,
      );
    }
    _helloOk = result as HelloOkFrame;
    return _helloOk!;
  }

  /// 请求会话列表。
  ///
  /// @param timeout 本次应答的等待上限；null = 沿用单帧全局上限（15s）。
  ///   多端点回退必须传剩余预算：否则「hello 通了但列表不回」会卡满 15s，
  ///   把「总预算」变成只在循环开头检查的装饰。
  Future<SessionListOkFrame> requestSessionList({Duration? timeout}) async {
    final String rid = _nextRid();
    final Future<WireFrame> reply = _awaitFrame(
      (WireFrame frame) =>
          frame is SessionListOkFrame ||
          (frame is ErrFrame && frame.rid == rid),
      timeout: timeout,
    );
    _send(buildSessionListFrame(rid: rid).toWireJson());
    final WireFrame result = await reply;
    if (result is ErrFrame) {
      throw BridgeErrorException(
        phase: 'request',
        code: result.code,
        message: result.msg,
      );
    }
    return result as SessionListOkFrame;
  }

  /// 新建一个会话（手机「＋」）。
  ///
  /// 宿主在创建那一刻生成 `sid` 并随 `session_created` 下发；本方法只按 `rid` 配对回执，
  /// **不**在手机侧生成 id、也不从会话列表差分反推（身份归上游）。
  ///
  /// @throws BridgeErrorException 宿主拒绝（如设备档位只读 / 建会话失败，码 `forbidden`）
  Future<SessionCreatedFrame> createSession({
    String? title,
    String? role,
  }) async {
    final String rid = _nextRid();
    final Future<WireFrame> reply = _awaitFrame(
      (WireFrame frame) =>
          (frame is SessionCreatedFrame && frame.rid == rid) ||
          (frame is ErrFrame && frame.rid == rid),
    );
    _send(
      buildSessionCreateFrame(rid: rid, title: title, role: role).toWireJson(),
    );
    final WireFrame result = await reply;
    if (result is ErrFrame) {
      throw BridgeErrorException(
        phase: 'request',
        code: result.code,
        message: result.msg,
      );
    }
    return result as SessionCreatedFrame;
  }

  /// 取可选角色包列表（手机「＋」建会话前用）。
  ///
  /// 只读：宿主按 PC 输入区下拉同一投影给出（工作包过滤 / 排序 / 默认名）。
  /// @throws BridgeErrorException 宿主拒绝（当前无权限门，仅连接异常场景）
  Future<RoleListOkFrame> requestRoleList() async {
    final String rid = _nextRid();
    final Future<WireFrame> reply = _awaitFrame(
      (WireFrame frame) =>
          (frame is RoleListOkFrame && frame.rid == rid) ||
          (frame is ErrFrame && frame.rid == rid),
    );
    _send(buildRoleListFrame(rid: rid).toWireJson());
    final WireFrame result = await reply;
    if (result is ErrFrame) {
      throw BridgeErrorException(
        phase: 'request',
        code: result.code,
        message: result.msg,
      );
    }
    return result as RoleListOkFrame;
  }

  /// 取工作区根名称列表（文件页第一层）。
  ///
  /// 只读跨会话请求：宿主只回**名称**（绝对路径留在 PC），手机用序号定址。
  /// 调用方应先看 `hello_ok.caps` 是否含 `fs`——旧宿主把未知 `t` 当畸形帧直接断连。
  /// @throws BridgeErrorException 宿主拒绝（设备档位不足 / 回环档）
  Future<FsRootsFrame> requestFsRoots() async {
    final String rid = _nextRid();
    final Future<WireFrame> reply = _awaitFrame(
      (WireFrame frame) =>
          (frame is FsRootsFrame && frame.rid == rid) ||
          (frame is ErrFrame && frame.rid == rid),
    );
    _send(buildFsListFrame(rid: rid).toWireJson());
    final WireFrame result = await reply;
    if (result is ErrFrame) {
      throw BridgeErrorException(
        phase: 'request',
        code: result.code,
        message: result.msg,
      );
    }
    return result as FsRootsFrame;
  }

  /// 列某根下某相对路径的目录项（`path` 空串 = 根目录）。
  ///
  /// @throws BridgeErrorException 宿主拒绝（路径非法 / 不存在 / 档位不足）
  Future<FsDirFrame> requestFsList({
    required int root,
    required String path,
  }) async {
    final String rid = _nextRid();
    final Future<WireFrame> reply = _awaitFrame(
      (WireFrame frame) =>
          (frame is FsDirFrame && frame.rid == rid) ||
          (frame is ErrFrame && frame.rid == rid),
    );
    _send(buildFsListFrame(rid: rid, root: root, path: path).toWireJson());
    final WireFrame result = await reply;
    if (result is ErrFrame) {
      throw BridgeErrorException(
        phase: 'request',
        code: result.code,
        message: result.msg,
      );
    }
    return result as FsDirFrame;
  }

  /// 读文本文件内容。
  ///
  /// @throws BridgeErrorException 宿主拒绝（二进制 / 不存在 / 无权限 / 档位不足）
  Future<FsFileFrame> requestFsRead({
    required int root,
    required String path,
  }) async {
    final String rid = _nextRid();
    final Future<WireFrame> reply = _awaitFrame(
      (WireFrame frame) =>
          (frame is FsFileFrame && frame.rid == rid) ||
          (frame is ErrFrame && frame.rid == rid),
    );
    _send(buildFsReadFrame(rid: rid, root: root, path: path).toWireJson());
    final WireFrame result = await reply;
    if (result is ErrFrame) {
      throw BridgeErrorException(
        phase: 'request',
        code: result.code,
        message: result.msg,
      );
    }
    return result as FsFileFrame;
  }

  /// 按 sha256 + mime 取图片字节：发 `blob_get`，累积全部 `blob_data` 分片后拼接。
  ///
  /// 多片不能用 [$ _awaitFrame]（它按「首个匹配帧」完成），故单独订阅 `_frames`：
  ///   - 按 `rid` 配对回执 / 错误；按 `ref` 二次确认归属（一次可能同时取多张图）；
  ///   - 每片独立 base64 解码后按 `seq` 落位（**不是**把 base64 字符串相连）；
  ///   - 收满 `total` 片即完成；坏片 / 缺片不猜，交给超时降级（调用方显示文字卡）。
  ///
  /// @throws BridgeErrorException 宿主拒绝（不存在 / 不支持 / 过大 / 档位不足）
  /// @throws TimeoutException 旧宿主无 blob handler（静默丢弃）或链路异常
  Future<Uint8List> requestBlob({required String ref, String? mime}) async {
    final String rid = _nextRid();
    final Object? fatal = _fatalError;
    if (fatal != null) throw fatal;
    final Completer<Uint8List> completer = Completer<Uint8List>();
    // 分片落位表：键 = seq，值 = 该片原始字节
    final Map<int, Uint8List> chunks = <int, Uint8List>{};
    // 分片总数（以首片声明为准；后续不一致的坏片丢弃）
    int? total;
    late final StreamSubscription<WireFrame> subscription;
    Timer? timer;
    void finishError(Object error) {
      if (!completer.isCompleted) completer.completeError(error);
    }

    subscription = _frames.stream.listen((WireFrame frame) {
      if (completer.isCompleted) return;
      if (frame is ErrFrame && frame.rid == rid) {
        finishError(
          BridgeErrorException(
            phase: 'request',
            code: frame.code,
            message: frame.msg,
          ),
        );
        return;
      }
      if (frame is! BlobDataFrame || frame.rid != rid || frame.ref != ref)
        return;
      total ??= frame.total;
      if (frame.total != total) return;
      Uint8List bytes;
      try {
        bytes = frame.decodeChunk();
      } on Object {
        return; // 坏片跳过：等超时降级，不拿残缺字节冒充完整图
      }
      chunks[frame.seq] = bytes;
      if (chunks.length != total) return;
      // 收满：按 seq 顺序拼接（keys 已覆盖 [0,total)，但逐位取防未来改乱）
      final BytesBuilder builder = BytesBuilder(copy: false);
      for (int seq = 0; seq < total!; seq += 1) {
        final Uint8List? part = chunks[seq];
        if (part == null) return;
        builder.add(part);
      }
      if (!completer.isCompleted) completer.complete(builder.takeBytes());
    }, onError: (Object error) => finishError(error));
    timer = Timer(_blobTimeout, () {
      finishError(TimeoutException('等待图片字节超时（$_blobTimeout）'));
    });
    unawaited(
      completer.future.whenComplete(() {
        timer?.cancel();
        unawaited(subscription.cancel());
      }),
    );
    _send(buildBlobGetFrame(rid: rid, ref: ref, mime: mime).toWireJson());
    return completer.future;
  }

  /// 订阅某会话并返回宿主立即推送的第一帧快照。
  ///
  /// 宿主 `handleSub` 命中会话即同步推一次快照（`seq` 恒 0），故这里等到的就是
  /// 「当前状态」，不含增量与水位语义。
  Future<SnapshotFrame> subscribe(String sid) async {
    if (sid.isEmpty) throw ArgumentError.value(sid, 'sid', '不能为空');
    final Future<WireFrame> reply = _awaitFrame(
      (WireFrame frame) =>
          (frame is SnapshotFrame && frame.sid == sid) ||
          (frame is ErrFrame && frame.sid == sid),
    );
    _send(buildSubFrame(sid: sid).toWireJson());
    final WireFrame result = await reply;
    if (result is ErrFrame) {
      throw BridgeErrorException(
        phase: 'request',
        code: result.code,
        message: result.msg,
      );
    }
    return result as SnapshotFrame;
  }

  /// 发送一帧原始 JSON 文本（只给已由契约层构造出的帧用）。
  void sendRaw(String jsonText) => _send(jsonText);

  /// 关闭连接（幂等）。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _subscription?.cancel();
    _subscription = null;
    final WebSocket? socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        await socket.close();
      } on Object {
        // 关闭失败不影响资源释放：下面仍会强制关掉 HttpClient
      }
    }
    _httpClient?.close(force: true);
    _httpClient = null;
    if (!_frames.isClosed) await _frames.close();
  }

  /// 上行序号（仅用来给 rid 生成唯一值；不承担水位语义）。
  int _ridSeq = 0;

  /// 生成下一个请求 id。
  String _nextRid() =>
      'mb-${DateTime.now().microsecondsSinceEpoch}-${_ridSeq++}';

  /// 发送一帧文本；未连接即抛（避免「发出去没人收」的静默失败）。
  void _send(String jsonText) {
    final WebSocket? socket = _socket;
    if (socket == null) throw StateError('尚未连接');
    socket.add(jsonText);
  }

  /// 等一个满足条件的帧；超时即抛（不把「没回」当成功）。
  ///
  /// @param timeout 等待上限；null = 单帧全局上限（15s）。
  ///
  /// 用「手动订阅 + 定时器」而不是 `stream.where(...).first.timeout(...)`：
  /// 后者的超时**不会取消**底层订阅，超时后仍留一个监听器等下一帧（长连接里是慢性泄漏）。
  Future<WireFrame> _awaitFrame(
    bool Function(WireFrame) matches, {
    Duration? timeout,
  }) {
    final Object? fatal = _fatalError;
    if (fatal != null) return Future<WireFrame>.error(fatal);
    final Completer<WireFrame> completer = Completer<WireFrame>();
    late final StreamSubscription<WireFrame> subscription;
    Timer? timer;
    subscription = _frames.stream.listen(
      (WireFrame frame) {
        if (!completer.isCompleted && matches(frame)) completer.complete(frame);
      },
      onError: (Object error) {
        if (!completer.isCompleted) completer.completeError(error);
      },
    );
    timer = Timer(timeout ?? _frameTimeout, () {
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('等待宿主帧超时（${timeout ?? _frameTimeout}）'),
        );
      }
    });
    unawaited(
      completer.future.whenComplete(() {
        timer?.cancel();
        unawaited(subscription.cancel());
      }),
    );
    return completer.future;
  }

  /// 收到一帧原文：解析后广播；解析失败按契约违规报错，不静默丢弃。
  void _onRaw(dynamic raw) {
    final String text = raw is String ? raw : utf8.decode(raw as List<int>);
    try {
      final WireFrame frame = parseFrame(text);
      if (_frames.isClosed) return;
      _frames.add(frame);
    } on FrameFormatException catch (error) {
      _fail(error);
    }
  }

  /// 首条致命错误（解析失败 / 连接错误）；一旦置位，后续请求立刻失败而不是各自超时。
  Object? _fatalError;

  /// 把错误送进帧流，让所有在等的请求立刻失败（而不是各自超时）。
  void _fail(Object error) {
    _fatalError ??= error;
    if (_frames.isClosed) return;
    _frames.addError(error);
  }

  /// 连接结束：关闭帧流，避免等待者挂死。
  void _onDone() {
    // 连接已断是终态：后续请求应立刻失败，而不是各自等满 15s 超时
    _fatalError ??= const SocketException('桥连接已关闭');
    if (!_closed && !_frames.isClosed) {
      _frames.addError(_fatalError!);
    }
  }
}
