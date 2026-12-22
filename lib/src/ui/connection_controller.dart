/// 连接控制器 —— 「导入一次 · 之后免口令重连」的**唯一状态机**
///
/// 职责边界：
///   - 持有当前连接（`BridgeClient`）与会话列表，向两个页面广播状态；
///   - 判断「能不能连」只依赖 [PairingProfile]（档案真源）与 [BridgeClient] 的返回值；
///   - 不解析帧、不拼协议——那是 `contract/` 与 `transport/` 的真源。
///
/// 为什么不放在页面里：设置页负责导入、会话页负责展示，两边都要「当前连上没 / 有哪些会话」。
/// 放在 State 里就得靠回调互传，第一处遗漏就会让两页显示不同事实（一边已连、一边空态）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../contract/frame.dart';
import '../contract/send_image.dart';
import '../contract/sent_image_cache.dart';
import '../contract/pairing_link.dart';
import '../transport/bridge_client.dart';
import '../transport/pairing_profile.dart';
import '../transport/pinned_tls_client.dart';
import '../transport/remote_timeouts.dart';
// 过程事件增量合并判据（纯函数，可离线单测；控制器只负责接线）
import 'process_event_merge.dart';
// 用户气泡增量合并判据（纯函数，可离线单测；控制器只负责接线）
import 'user_message_merge.dart';
// 新会话标题落定：有界重拉宿主列表，判据单点且不造第二份标题真源
import 'session_naming_probe.dart';

/// 宿主错误码 → 用户可读的一句话（错误码枚举真源在宿主 `remoteCommandPolicy`，本层只翻译）。
///
/// ⚠️ `forbidden` 有两种来源，**不能一概译成「没有权限」**：
///   - 档位 / 权限拒绝：宿主不带 `msg`，此时才是「设备没有这个权限」；
///   - 文件面失败：宿主把所有 `RemoteFsFailure` 都压在 `forbidden` 上，真因放在 `msg`
///     （如「文件或目录不存在」「不是文本文件，暂不支持预览」「工作区不存在或已关闭」）。
/// 有 `msg` 就必须显示真因，否则用户删掉文件后会被引导去 PC 改一个无关的权限配置
/// （2026-11-29 桌面端真机实测：点开已删除文件报「这台设备没有这个权限」）。
///
/// 抽成顶层纯函数（与 `recentRoundsWindow` 同一形态）是为了能离线单测文案映射，
/// 不必为了测一句话去构造整个连接状态机。
String describeRemoteCode(String code, String? message) {
  final String? detail = (message == null || message.trim().isEmpty)
      ? null
      : message.trim();
  switch (code) {
    case 'bad_passcode':
      return '配对码无效或已过期（仅首次配对需要）。请在 PC 设置页重新生成配对连接串后再导入。';
    case 'forbidden':
      // 文件面失败带真因：原样显示，不叠加「没有权限」的误判
      if (detail != null) return detail;
      return '这台设备没有这个权限（PC 上可改为「可发送」）。';
    case 'busy':
      // 普通 send 的拒绝（运行中 / 审批态都不允许新开轮）。审批态输入框走 interject，
      // 只有相位刚变化导致分流过期时才可能在这看到它，故不再笼统让用户「稍后再发」。
      return 'PC 上这个会话正在处理当前轮次，不能另开一轮；请等待收场后再发送。';
    case 'stale_phase':
      return '会话状态刚变化，请按最新状态重试；若有审批或提问，请先处理对应卡片。';
    case 'not_running':
      // 宿主 `routeInterjectCommand` 的执行期竞态码：相位判 running 后本轮刚收场。
      // 不自动改发 `send`（那会新开一轮），让用户确认后重新输入。
      return '会话已不在运行，请重新输入。';
    case 'no_session':
      return '这个会话在 PC 上已不存在（可能被删除），回列表刷新一下。';
    default:
      return detail == null ? '宿主拒绝了请求：$code' : '宿主拒绝了请求：$code（$detail）';
  }
}

/// 手机端保留的会话轮次窗口：对齐 PC `historyLoad.MAX_HISTORY_ROUNDS = 60`。
///
/// 为什么在消费侧而不是宿主裁剪点：宿主设计 §6.4 的契约是「快照全量替换本地轮次」，
/// 改宿主就要重建用户正在用的 dist + 改双端门禁，代价远大于收益。消费侧只是「全量替换
/// 后按窗口取尾部」，仍是同一份真相、不合并、不叠加，零协议改动。
/// 更早的历史 PC 同样不下发（PC 也截断到 60 轮）——手机不另造「懒加载」协议帧。
const int MOBILE_RECENT_ROUNDS = 60;

/// 停止请求被宿主回 `no_session` 时的专用文案。
///
/// 不能复用 [describeRemoteCode] 里列表面的 `no_session`（「会话已不存在，回列表刷新」）：
/// 停止的 `no_session` 表达的是「本窗口没有装配这个会话」，会话可能仍在别的窗口运行，
/// 引导用户去刷新列表会掩盖真实原因（宿主 `routeStopCommand` 的 `not-here` 语义）。
const String stopNoSessionNotice = '本窗口没有这个会话在运行';

/// 插话请求被宿主回 `stale_phase` 时的专用文案。
///
/// 相位表的 `stale_phase` 对 `answer` / `resume` / `confirm_answer` 也有，但插话场景
/// 表达的是「当前相位不允许插话」（宿主 `interject` 列只放行 `running` /
/// `confirm-pending`）；沿用通用的「去 PC 处理审批」会误导用户去改无关的审批。
const String interjectStalePhaseNotice = '当前相位不允许插话，请稍后再试。';

/// 队列编辑（撤回 / 清空）被宿主回 `stale_phase` 时的专用文案。
///
/// 队列命令的 `stale_phase` 只有一个来源：**位置越界**（宿主 `routeQueueEdit` 把
/// 越界 index 映射成 `stale_phase`）。它表达的是「你看到的队列已经变了」，
/// 不是「现在不能操作」——所以文案必须指向「刷新」，且随后必须重拉快照；
/// 复用插话那句会让用户以为等一会儿再点就行，实际重发同一帧只会再越界一次。
const String queueStalePhaseNotice = '队列已经变了，正在刷新…';

/// 离线时点队列编辑的文案（**必须可见**：此前直接 `return false`，用户点完什么都不知道）。
///
/// 断线状态下上行帧根本发不出去，宿主那侧也没有任何回执可指望——沉默等于让用户以为已生效。
const String offlineQueueEditNotice = '当前离线，操作没发出去。';

/// 上一笔队列编辑还没被服务端确认时的连点文案（不重发第二帧）。
///
/// 队列在宿主的真源只有一份，连点两次会让第二笔拿着同一份旧视图再下一次指令；
/// 与其发出去再被 `stale_phase` 打回，不如在端上等第一笔的结果（快照 / 回推即视为已处理）。
const String queueEditInFlightNotice = '上一笔还在路上，稍等一下。';

/// 继续（解暂停）被宿主回 `stale_phase` 时的专用文案。
///
/// `resume` 的 `stale_phase` 只有一个来源：会话其实停在 `waiting-ask`
/// （还卡在问答，解暂停推进不了）。其余相位宿主回的是 `already_resumed`——
/// 那是幂等成功，见 `_onFrame` 的处理，不弹错。
const String resumeStalePhaseNotice = '这一轮正在等你回答，先回答上面的问题再继续。';

/// 宿主 `TurnState` → 本端「暂停事实」（**唯一派生点**）
///
/// 宿主 `shared/turnProjection.ts` 的 `deriveTurnState` 把暂停折叠成
/// `{ phase: 'waiting', reason: 'pause', pausePending?: true }`：
///   - `reason: 'pause'` 且不带 `pausePending` ⇒ 会话真的挂起了（可以继续）；
///   - 带 `pausePending: true` ⇒ 暂停申请在途（step 边界未到），此时没有可继续的落点；
///   - `reason: 'ask'` 属问答挂起，**不是**暂停（宿主对 resume 会回 `stale_phase`）。
///
/// 为什么必须在本端派生：快照与状态增量下发的都是**原始 `TurnState`**，不是宿主
/// 命令裁决用的 `RemotePhase`（`waiting-ask` / `waiting-pause` / `confirm-pending`）。
/// 页面此前只在词表里兼容 `waiting-pause`，生产路径上永远命中不到 ⇒ 暂停显示成
/// 「等待输入」，且没有任何出口。派生收在这里，页面只读结论、不自己拆 `state`。
({bool paused, bool pausePending}) pauseFactsOf(Map<String, Object?> state) {
  if (state['phase'] != 'waiting' || state['reason'] != 'pause') {
    return (paused: false, pausePending: false);
  }
  final bool pending = state['pausePending'] == true;
  return (paused: !pending, pausePending: pending);
}

/// 取尾部轮次窗口（消费侧唯一裁剪点，纯函数可单测）。
///
/// 超限时返回新列表（不改入参）；未超限时也返回拷贝，和 `_applySnapshot` 的
/// 「整段替换」语义保持一致，不让调用方拿到与快照同源的可变引用。
List<Map<String, Object?>> recentRoundsWindow(
  List<Map<String, Object?>> rounds,
) {
  if (rounds.length <= MOBILE_RECENT_ROUNDS) {
    return List<Map<String, Object?>>.of(rounds);
  }
  return List<Map<String, Object?>>.of(
    rounds.sublist(rounds.length - MOBILE_RECENT_ROUNDS),
  );
}

/// 连接状态（UI 只渲染它，不自行推断）。
enum BridgeConnectionStatus {
  /// 未连接（没有进行中的连接）。
  idle,

  /// 正在连接（含握手与会话列表请求）。
  connecting,

  /// 已连接且会话列表已取回。
  connected,

  /// 连接失败（[BridgeConnectionController.error] 有可上屏原因）。
  failed,
}

/// 打开中的会话视图（详情页的唯一渲染真源）
///
/// 为什么用「整段替换 + 增量合并」而不是直接渲染帧：快照是**全量**（收场 / 重同步时全量替换），
/// `delta` 是**增量**（只追加最后一段正文 / 推进相位）。两条路径写同一份数据，
/// 页面永远读这一份，避免「帧到了但界面还是旧的」。
final class SessionView {
  /// 构造。
  SessionView({
    required this.sid,
    required this.phase,
    required this.rounds,
    List<ConfirmAttentionFrame>? attention,
    List<PendingQuestion>? questions,
    List<QueuedInputItem>? queuedInputs,
  }) : attention = attention ?? <ConfirmAttentionFrame>[],
       questions = questions ?? <PendingQuestion>[],
       queuedInputs = queuedInputs ?? <QueuedInputItem>[];

  /// 会话定址。
  final String sid;

  /// 相位（`idle` / `running` / `waiting` / `settled` / `confirm-pending`）。
  String phase;

  /// 会话是否真的停在暂停点（宿主 `TurnState.reason === 'pause'` 且不带 `pausePending`）。
  ///
  /// 唯一写口 = [pauseFactsOf] 的结论（快照与状态增量共用同一派生），页面只读、不自己拆
  /// `state`：`phase` 只到 `waiting` 这一层，「等你回答」与「已暂停」在这个字段上分不开。
  bool paused = false;

  /// 暂停申请在途（step 边界未到、尚未真正挂起）——此时没有可继续的落点。
  bool pausePending = false;

  /// 轮次列表（`TrimmedRound` 原始对象；字段读取集中在详情页的 `_RoundCard`）。
  List<Map<String, Object?>> rounds;

  /// 待裁决审批（来自 `attention` 帧；应答后从列表移除）。
  final List<ConfirmAttentionFrame> attention;

  /// 待回答提问（快照 / 状态增量的 `state.questions`）。
  ///
  /// 与审批不同，提问**没有独立的下行帧**：它随 `TurnState.waiting` 一起到达，
  /// 作答后由宿主的下一帧（相位离开 waiting）清空——本端不做「点完即清」。
  List<PendingQuestion> questions;

  /// 宿主待发送队列投影（`{ id, text }` 逐条；**顺序即撤回下标序**）。
  ///
  /// 两条写口、同一语义（整份替换）：
  ///   - 快照：缺键 = 空队列（清空正是这么表达的，不能沿用旧值）；
  ///   - `delta.p.kind:'queue'`：`items` 即完整队列，空数组也要覆盖。
  /// 本端**不做乐观删除**：撤回 / 清空只发帧，界面等服务端回推——
  /// 否则宿主回 `stale_phase` 时会出现「UI 已删、快照又冒出来」。
  ///
  /// 与 `pendingQueue`（内核 interject 队列）是两套语义：那个不进本类。
  List<QueuedInputItem> queuedInputs;

  /// 最近一次该会话的错误提示（可上屏；成功发送后清空）。
  String? error;

  /// 是否正在生成（决定「生成中」占位与停止键）。
  bool get isRunning => phase == 'running';

  /// 是否可以「继续」（解暂停的出口）。
  ///
  /// 只认真挂起（[paused]），不认暂停申请在途：宿主 `resume` 列只放行 `waiting-pause`，
  /// 申请在途时点继续只会撞 `already_resumed`，等于给用户一个假装能用的按钮。
  bool get canResume => paused;

  /// 是否可以把文本补充到当前轮（远程 `interject` 相位表的手机镜像）。
  ///
  /// `confirm-pending` 仍属于同一轮：此时 loop 停在工具审批点，插话进入内核队列，
  /// 等审批通过后消费，**不会绕过审批**。因此不能把「有待裁决审批」误当成禁止输入；
  /// 普通 `send` 仍会被宿主以 `busy` 拒绝，调用方必须改走 `interject`。
  bool get canInterject => isRunning || isConfirmPending;

  /// 是否有待回答提问（此时宿主等待按题作答，普通文本不是合法答案，输入框应禁用）。
  bool get hasQuestions => questions.isNotEmpty;

  /// 是否有待裁决审批（审批卡仍需单独处理，但不禁止排队补充到当前轮）。
  bool get isConfirmPending =>
      phase == 'confirm-pending' || attention.isNotEmpty;
}

/// 文件页依赖的最小能力面（控制器实现；widget 测试注入假实现）
///
/// 为什么不直接把 `BridgeClient` 交给页面：文件页只需要「根 / 目录 / 文本」三件事，
/// 且错误翻译必须与其它页面同一口径（`describeError`）。接口在这里收窄，
/// 页面就无法顺手发别的帧（协议封闭集合不被第二处绕过）。
abstract interface class FilesApi {
  /// 当前连接是否声明了文件能力（决定主页是否显示「工作区文件」入口）。
  bool get canBrowseFiles;

  /// 工作区根名称列表（顺序即定址序号）。
  Future<List<String>> loadFsRoots();

  /// 列某根下某相对路径（`path` 空串 = 根目录）。
  Future<FsDirFrame> loadFsDir({required int root, required String path});

  /// 读某根下某相对路径的文本。
  Future<FsFileFrame> loadFsFile({required int root, required String path});

  /// 按 sha256 + mime 取图片附件字节（历史 / PC 图回看；走 blob 通道）。
  Future<Uint8List> loadAttachmentBytes({required String ref, String? mime});

  /// 异常 → 用户可读的一句话（与所有页面同一翻译口）。
  String describeError(Object error);
}

/// 单端点会话的工厂（测试注入假实现；生产实现 = [BridgeClient]）。
///
/// 为什么工厂而不是直接 new：多端点回退的编排（顺序 / 中止 / 文案 / 预算）只有
/// 用假连接才能在单测里稳定复现——真 socket 既慢又受网络环境影响。
typedef RemoteBridgeFactory =
    RemoteBridge Function({
      required String host,
      required int port,
      required PairingProfile profile,
      required String? passcode,
    });

/// 连接控制器（一个 App 实例一份）。
final class BridgeConnectionController extends ChangeNotifier
    implements FilesApi {
  /// 构造。
  ///
  /// @param store 档案存储；null = 本平台没有可靠私有目录（本次连接不会保存）
  /// @param sessionFactory 连接工厂（测试注入假实现；null = 生产用 [BridgeClient]）
  /// @param endpointAttemptTimeout 单端点单次尝试的总时限（建连 + 握手 + 取列表共享）
  /// @param endpointTotalBudget 多端点总预算（所有端点尝试共用）
  BridgeConnectionController({
    required this.store,
    RemoteBridgeFactory? sessionFactory,
    @visibleForTesting
    this.endpointAttemptTimeout = _defaultEndpointAttemptTimeout,
    @visibleForTesting this.endpointTotalBudget = _defaultEndpointTotalBudget,
    @visibleForTesting this.autoRetryDelay = const Duration(seconds: 2),
    @visibleForTesting this.autoRetryAttempts = 3,
    @visibleForTesting this.answerAckTimeout = const Duration(seconds: 6),
  }) : _sessionFactory = sessionFactory ?? _buildBridgeClient;

  /// 档案存储（持久化真源）。
  final PairingProfileStore? store;

  /// 已发图片的本地留影（显示投影，非协议真源；[sendPrompt] 成功后写入）。
  ///
  /// 宿主落盘的 `ImageRef` 仍是唯一真值；这里只让「刚发出的图」在本次进程内可见，
  /// 杀进程后 miss 即降级文字卡，不造空 src。
  final SentImageCache sentImages = SentImageCache();

  /// 连接工厂（唯一造连接的口子）。
  final RemoteBridgeFactory _sessionFactory;

  /// 单端点单次尝试的总时限（建连 / 握手 / 取列表共享同一份，不是各一份）。
  ///
  /// 4s 的依据：局域网通常 <1s；公网直连 / 弱网下 TCP+TLS 约 1–2s。3s 对公网首连
  /// （含 DNS 解析）偏紧，4s 留出余量，同时 12s 总预算仍能把「所有地址都不通」压在一屏等待内。
  @visibleForTesting
  final Duration endpointAttemptTimeout;

  /// 多端点总预算：超过即停止尝试，避免所有地址都半死不活时无限等待。
  ///
  /// 这是**真正的总上限**：每次尝试拿到的时限 = min(单端点时限, 剩余预算)，
  /// 且取会话列表也用剩余时限（否则「列表不回」会卡满 15s 帧超时，预算名不副实）。
  @visibleForTesting
  final Duration endpointTotalBudget;

  /// 启动 / 断线后的自动重连重试延迟（有限次；测试可缩短为毫秒级）。
  ///
  /// 为什么需要：Android 冷启动瞬间 Wi-Fi 可能尚未就绪，首次建连必然失败，
  /// 而冷启动不会触发 `reconnectIfNeededOnResume`（App 已在 resumed 态）。
  ///
  /// 断线场景同样要吃这一拍：**桌面版（Windows）没有「切后台再回前台」**，
  /// 运行期 socket 断掉后 `reconnectIfNeededOnResume` 等于不存在，实测杀宿主后
  /// 70 秒不点任何控件就一直停在「连接失败」（`MOBILE-RECONNECT-DESKTOP-1`）。
  @visibleForTesting
  final Duration autoRetryDelay;

  /// 自动重试的**次数上限（不含首次）**。**有限次**是刻意的：断网抖动时不无限重试，
  /// 用尽就停手并把「连接失败 + 原因」留在界面上，等用户下拉刷新 / 回前台 / 点重连
  /// （这些显式动作会把计数归零，重新给一轮自愈预算）。
  @visibleForTesting
  final int autoRetryAttempts;

  /// 提交回答后等待宿主任何下行帧的时限（超时即提示「PC 未响应」）。
  ///
  /// 宿主对 `answer` 不回轻量 ack，只推快照 / 回 err；链路半开或宿主未受理时
  /// 手机端会永远停在旧提问卡上。这条超时把「静默卡住」变成可见提示。
  @visibleForTesting
  final Duration answerAckTimeout;

  /// 单端点尝试时限的默认值（生产口径；真源见 `transport/remote_timeouts.dart`）。
  static const Duration _defaultEndpointAttemptTimeout =
      remoteConnectPhaseTimeout;

  /// 多端点总预算的默认值（生产口径；首次配对另有含批准窗口的预算）。
  static const Duration _defaultEndpointTotalBudget = remoteEndpointTotalBudget;

  /// 生产工厂：用档案里的身份材料造真连接。
  static RemoteBridge _buildBridgeClient({
    required String host,
    required int port,
    required PairingProfile profile,
    required String? passcode,
  }) {
    return BridgeClient(
      host: host,
      port: port,
      pinned: PinnedTlsClient(
        expectedServerCertificateDerBase64: profile.serverCertDerBase64,
        clientCertificatePem: profile.clientCertPem,
        clientKeyPem: profile.clientKeyPem,
      ),
      deviceId: profile.deviceName,
      phoneFp: profile.phoneFp,
      passcode: passcode,
    );
  }

  /// 当前状态。
  BridgeConnectionStatus status = BridgeConnectionStatus.idle;

  /// 当前档案（未导入 = null）；恒等于激活档案（多档案里的「正在用哪一份」）。
  PairingProfile? profile;

  /// 断线瞬间用户所在的会话 id（视图已随断线清掉，重连成功后凭它回到原处）。
  ///
  /// 生命周期：断线记录 → 重连成功消费（清）→ 用户显式离开（关详情页 /
  /// 切换 / 删除档案）清除——显式离开后不许再自动拉起会话。
  String? _resumeSid;

  /// 自动重连的重试定时器（null = 无待触发重试；dispose 时必须取消）。
  Timer? _autoRetryTimer;

  /// 本轮「自愈窗口」内已用掉的自动重试次数（连上成功 / 用户显式动作即归零）。
  int _autoRetryUsed = 0;

  /// 提交回答后的「等待宿主响应」定时器（任何下行帧即取消；超时则提示未响应）。
  Timer? _answerAckTimer;

  /// 全部已保存档案（导入顺序；与 [profile] 同批刷新，UI 列表直接读它）。
  ///
  /// 为什么与 `profile` 分开：`profile` 是连接状态机的输入（单数，一次连一台），
  /// `profiles` 是管理面的清单（复数，切换 / 命名 / 删除的对象）；合成一个可空列表
  /// 会让「当前没连但有档案可切」这一正常状态没有表达。
  List<PairingProfile> profiles = const <PairingProfile>[];

  /// 首次配对尚未完成时保留的一次性口令（**只存内存，绝不落盘**）。
  ///
  /// 为什么需要：首配失败（批准超时 / 被拒 / 网络断）后档案已落盘但不含口令，
  /// 若「重新连接」走无口令 hello，宿主只能回 `bad_passcode`——用户唯一出路是
  /// 重新粘贴连接串。宿主在设备登记成功前不消费口令，所以同一条串立刻重试有效；
  /// 保留它，让「重新连接」与「导入并连接」落到同一条 `_connectSaved` 路径。
  ///
  /// 生命周期（清除点只有两处）：导入连接串时写入；连接成功或宿主明确拒绝
  /// 口令（`bad_passcode`）时清空。不本地判过期——TTL 真源在宿主，过期同样回
  /// `bad_passcode` 后走同一清除点；进程重启即丢失（一次性口令不落盘）。
  String? _pendingPairingPasscode;

  /// 首次配对尚未完成（仍握着宿主未消费的一次性口令）。
  ///
  /// UI 用它区分「首次配对」与「断线重连」：首次导入时档案在连接*前*就已落盘，
  /// `profile != null` 无法区分两者，只有口令生命周期能。
  bool get awaitingFirstPairing => _pendingPairingPasscode != null;

  /// 会话列表（宿主顺序；只剔除助手会话，留存档保留给主页分档）。
  ///
  /// 为什么不再剔除 archived：契约的 `archivedIds` 注释本就写明「保留供筛选」，
  /// 主页三档互斥视图正要用它；归属判据收在 `session_groups.dart` 一处（不在此过滤）。
  List<SessionSummary> sessions = const <SessionSummary>[];

  /// 留存区标记（宿主下发；分档判据的真源，不是手机推断）。
  Set<String> archivedIds = const <String>{};

  /// 宝派发过的工作会话清单（宿主 `session_list_ok.dispatchedSessions`）。
  ///
  /// 只在列表刷新 / 首连时更新（契约即如此）：它不是实时活动流，别拿它推断
  /// 「刚刚有没有新派发」。旧宿主缺该键 = 空表 ⇒ 宝会话页不显示任何派活卡。
  List<DispatchedSession> dispatchedSessions = const <DispatchedSession>[];

  /// 派发清单内正在跑流的会话 id（宿主 `session_list_ok.runningIds`）。
  ///
  /// 唯一用途 = 派活卡上的运行中小圆点。**不是**全局在跑集合，也不随会话帧更新；
  /// 列表刷新才变（已知边界，见台账未闭合项）。不要用它判断某会话当前能否发送。
  Set<String> runningSessionIds = const <String>{};

  /// 助手（宝）会话 id（宿主下发；主页「Memora 宝」入口的唯一来源）
  ///
  /// 为什么由宿主给而不是手机推断：宝的 sid 是工作区指针，手机零缓存（方案 §16 口径）；
  /// 指针为空 = 没有任何助手会话，此时主页不显示宝入口（不造一个点了报错的假入口）。
  String? assistantSid;

  /// 最近一次失败原因（可上屏；成功时清空）。
  String? error;

  /// 连接期间 PC 单向声明的能力名集合（来自 `hello_ok.caps`；断开后清空）
  ///
  /// 唯一用途：**决定某个可选帧能不能发**（如旧宿主不认识 `role_list`，发了会被当畸形帧断连）。
  Set<String> _caps = const <String>{};

  /// 一次性提示（如「本平台无法持久化，本次连接关闭后失效」）。
  String? notice;

  /// 当前连接（未连接 = null）。
  RemoteBridge? _client;

  /// 最近一次停止请求的 rid（只做请求-应答相关，不承担「是否在跑」的判定）。
  ///
  /// 宿主 `stop` 成功不回 ack，只推相位增量；只有被拒绝时才回带同 rid 的 `err`。
  /// 用它把 `err` 认成「停止失败」并换成停止专用文案；相位可用性仍只看 `view.phase`。
  String? _pendingStopRid;

  /// 在途插话请求的 rid（宿主受理不回 ack，只推会话更新；拒绝才回带同 rid 的 `err`）。
  ///
  /// 用它把 `stale_phase` 认成「插话相位不符」并换专用文案；`ok` 一侧没有任何回执，
  /// 成败仍以随后的相位 / 快照帧为准。
  String? _pendingInterjectRid;

  /// 在途「继续」（解暂停）请求的 rid。
  ///
  /// 宿主对 `resume` 的答复只有两种：`already_resumed`（幂等成功，需静默重拉纠正视图）
  /// 与 `stale_phase`（还在等回答，换专用文案）；真成功只推相位增量、不回 ack。
  String? _pendingResumeRid;

  /// 在途队列编辑（撤回 / 清空）请求的 rid 集合。
  ///
  /// 为什么是集合而不是单槽：用户可能连点两次撤回，两条回执都要能认领；
  /// 用单槽会让第二笔的 `stale_phase` 被当成无关错误，既不提示也不重拉。
  /// 宿主受理不回 ack（只推队列帧），因此这些 rid 在收到 `err` 时消费、其余永久沉睡
  /// —— 集合按会话重开清空（见 [openSession] / 断开处），不会跨会话累积。
  final Set<String> _pendingQueueEditRids = <String>{};

  /// 帧订阅（连接建立后挂上；断开 / 重连时取消）。
  StreamSubscription<WireFrame>? _frameSub;

  /// 当前打开的会话视图（详情页关闭 = null）。
  SessionView? activeView;

  /// 是否已释放（dispose 后不再 notify，避免「setState after dispose」）。
  bool _disposed = false;

  /// 新会话标题落定探针（只跟踪本端新建并发过首条的 sid；其余会话零开销）。
  ///
  /// 列表读口 / 落地口都指向本控制器的现有真源：不另存标题副本、不新增协议帧。
  late final SessionNamingProbe _namingProbe = SessionNamingProbe(
    readList: () => _client!.requestSessionList(),
    // 必须广播：落地口只换数据不 notify 的话，主页卡片与详情页标题都停在旧值
    onList: (SessionListOkFrame list) {
      _applySessionList(list);
      _notify();
    },
  );

  /// 取宿主下发的会话标题（详情页标题跟随的**唯一读口**，与列表卡片同源）。
  ///
  /// 没有该项（本地即时插入但宿主列表尚未到达）时返回 null，调用方保留既有标题，
  /// 不能用 sid / 占位串冒充事实。
  String? titleFor(String sid) {
    for (final SessionSummary item in sessions) {
      if (item.sessionId == sid) return item.title;
    }
    return null;
  }

  /// 派活卡的展示名：按 sid 查会话列表，查不到回落 sid（不编名字、不空着）。
  ///
  /// 为什么不直接用 `dispatchedSessions[].title`：列表项是同一份宿主标题真源，
  /// 卡片与任务页 / 主页必须显示同一事实；派发清单里的 title 只作契约字段透传。
  String dispatchedTitleFor(String sid) => titleFor(sid) ?? sid;

  /// 文件能力是否由 PC 声明（`hello_ok.caps` 含 `fs`）。
  ///
  /// 旧宿主把未知 `t` 当畸形帧直接断连，所以入口显隐必须以此为准，不能「先试着发」。
  @override
  bool get canBrowseFiles => _caps.contains('fs');

  @override
  Future<List<String>> loadFsRoots() async {
    final FsRootsFrame frame = await _requireClient().requestFsRoots();
    return frame.roots;
  }

  @override
  Future<FsDirFrame> loadFsDir({required int root, required String path}) {
    return _requireClient().requestFsList(root: root, path: path);
  }

  @override
  Future<FsFileFrame> loadFsFile({required int root, required String path}) {
    return _requireClient().requestFsRead(root: root, path: path);
  }

  @override
  Future<Uint8List> loadAttachmentBytes({required String ref, String? mime}) {
    // 与文件面共用 `fs` 能力门：blob 是文件面的下一条通道，旧宿主无 handler 时按超时降级
    return _requireClient().requestBlob(ref: ref, mime: mime);
  }

  /// 取一个**可发文件请求**的客户端（未连接 / 未声明能力即抛，由页面就地显示原因）。
  RemoteBridge _requireClient() {
    final RemoteBridge? client = _client;
    if (client == null) throw StateError('还没有连上 PC。');
    if (!canBrowseFiles) throw StateError('当前连接的 PC 版本不支持浏览文件。');
    return client;
  }

  /// App 启动时恢复档案（列表 + 激活项）。
  ///
  /// @param autoConnect 是否在恢复档案后自动重连（真机入口传 true；测试 / 未授权场景传 false）
  Future<void> loadSaved({bool autoConnect = false}) async {
    final PairingProfileStore? profileStore = store;
    if (profileStore == null) return;
    final PairingProfileSet set = await profileStore.loadSet();
    profiles = set.profiles;
    profile = set.active;
    if (profile == null) return;
    _notify();
    if (autoConnect) {
      await reconnect(userInitiated: true);
      // 冷启动瞬间 Android 的 Wi-Fi 可能还没就绪 / 桌面端对端可能还没起：
      // 失败就进有限次自动重试链（`_scheduleAutoRetry` 自己管次数上限）。
      if (status == BridgeConnectionStatus.failed) _scheduleAutoRetry();
    }
  }

  /// 安排一次自动重连重试（幂等：已有待触发重试时不叠加；次数用尽即停手）。
  ///
  /// 触发面有两个，共用这一条链：冷启动首次连不上、运行期 socket 断掉。
  /// 断线也走这里的理由：桌面版没有「回前台」事件，不安排重试就只能靠用户点。
  void _scheduleAutoRetry() {
    if (_disposed || profile == null) return;
    if (_autoRetryTimer != null) return;
    if (_autoRetryUsed >= autoRetryAttempts) return;
    _autoRetryUsed += 1;
    _autoRetryTimer = Timer(autoRetryDelay, () {
      _autoRetryTimer = null;
      if (_disposed) return;
      // 只在**仍处失败态**时重试。这两秒里用户可能已经手动连上（或另一次尝试在跑），
      // 此时再 reconnect 会 `_closeClient` 掉刚建好的连接重开一遍——多一次断连 + 一次写盘，
      // 界面上表现为「明明连上了又闪一次连接中」。
      if (status != BridgeConnectionStatus.failed) return;
      unawaited(reconnect());
    });
  }

  /// 导入配对连接串并立即连接（首次授权走这里）。
  ///
  /// 失败不抛出：把原因放进 [error] 并置 [BridgeConnectionStatus.failed]，
  /// 页面据此显示，而不是让按钮「点了没反应」。
  ///
  /// 同一身份（同指纹）重复导入 = 刷新该条材料并切为激活；
  /// 不同身份 = 追加为新档案（多 PC 场景的入口）。
  ///
  /// @param raw 用户粘贴的 `memora-pair://v2?...`
  /// @param label 自定义备注名（可空；空 = 不命名，UI 回落 endpoint 展示）
  Future<void> importLinkAndConnect(String raw, {String label = ''}) async {
    // 导入是新身份 / 新意图：把上一次自愈窗口的计数清掉，别让旧失败吃光重试预算
    _autoRetryUsed = 0;
    error = null;
    notice = null;
    if (raw.trim().isEmpty) {
      status = BridgeConnectionStatus.failed;
      error = '请先粘贴 PC 生成的配对连接串。';
      _notify();
      return;
    }
    final PairingLink link;
    try {
      link = PairingLink.parse(raw);
    } on FormatException catch (parseError) {
      status = BridgeConnectionStatus.failed;
      error = parseError.message;
      _notify();
      return;
    }
    if (link.isExpired) {
      status = BridgeConnectionStatus.failed;
      error = '连接串已过期：请在 PC 设置页重新生成后再复制。';
      _notify();
      return;
    }
    status = BridgeConnectionStatus.connecting;
    _notify();
    // 口令只留在内存：首配未完成时「重新连接」要用同一条串重试（宿主未消费它）
    _pendingPairingPasscode = link.passcode;
    final PairingProfileStore? profileStore = store;
    if (profileStore == null) {
      // 无持久化能力也要能连（材料全在内存里），但必须如实说明重启后失效
      profile = PairingProfile(
        host: link.host,
        port: link.port,
        serverCertDerBase64: link.serverCertDerBase64,
        phoneFp: link.clientFingerprint,
        deviceName: _defaultDeviceName(),
        clientCertPem: link.clientCertPem,
        clientKeyPem: link.clientKeyPem,
        pairedAt: DateTime.now().millisecondsSinceEpoch,
        label: label,
      );
      // 内存场景只有一份档案：列表与当前档案同步为它（UI 列表不空转）
      profiles = <PairingProfile>[profile!];
      await _connectSaved(passcode: link.passcode);
      notice = '本次连接不会保存（没有可用的私有目录），关闭 App 后需重新导入连接串。';
      _notify();
      return;
    }
    try {
      await profileStore.saveFromLink(
        link,
        deviceName: _defaultDeviceName(),
        label: label,
      );
      // 落盘后的唯一读口：列表与激活项来自同一次读盘（不在这儿手工拼两份状态）
      await _refreshProfilesFromStore();
    } on FileSystemException catch (saveError) {
      // 写盘失败不该让按钮「静默没反应」：退回内存档案先连，再如实告知不会保存
      profile = PairingProfile(
        host: link.host,
        port: link.port,
        serverCertDerBase64: link.serverCertDerBase64,
        phoneFp: link.clientFingerprint,
        deviceName: _defaultDeviceName(),
        clientCertPem: link.clientCertPem,
        clientKeyPem: link.clientKeyPem,
        pairedAt: DateTime.now().millisecondsSinceEpoch,
        label: label,
      );
      profiles = <PairingProfile>[profile!];
      await _connectSaved(passcode: link.passcode);
      notice = '配对档案写入失败（$saveError），本次连接关闭后需重新导入。';
      _notify();
      return;
    }
    await _connectSaved(passcode: link.passcode);
  }

  /// 从存储刷新档案列表与当前档案（唯一读口，避免各处各拼各的状态）。
  Future<void> _refreshProfilesFromStore() async {
    final PairingProfileStore? profileStore = store;
    if (profileStore == null) return;
    final PairingProfileSet set = await profileStore.loadSet();
    profiles = set.profiles;
    profile = set.active;
  }

  /// 用已保存的档案重连（之后每次启动 / 断线重连都走这里）。
  ///
  /// 首次配对成功后口令已被清空，走无口令 hello（宿主按设备表直接放行）；
  /// 首配未完成时带上导入时保留的口令——同一条串重试是有效路径，不该掉进
  /// 「无口令 → bad_passcode → 只能重新粘贴」的死路。
  ///
  /// 已在连接中就直接返回：生命周期恢复与下拉刷新可能同时触发，
  /// 两路并发建连会让后完成的那条覆盖先完成的连接（并多花一次写盘）。
  ///
  /// @param userInitiated 用户/生命周期显式发起的重连（重连按钮、回前台、切档案、导入）：
  ///   把自动重试计数归零，让「自愈预算」重新可用。自动重试自己调用时传 false，
  ///   否则计数被自己清零就退化成无限重试。
  Future<void> reconnect({bool userInitiated = false}) async {
    if (status == BridgeConnectionStatus.connecting) return;
    if (userInitiated) _autoRetryUsed = 0;
    if (profile == null) {
      error = '还没有导入配对连接串。';
      status = BridgeConnectionStatus.failed;
      _notify();
      return;
    }
    status = BridgeConnectionStatus.connecting;
    error = null;
    _notify();
    await _connectSaved(passcode: _pendingPairingPasscode);
  }

  /// App 回到前台时的按需重连（生命周期入口的唯一落点）。
  ///
  /// 只在「有档案且当前没连上 / 连接已失败」时动手：
  ///   - 已连接：什么都不做（socket 是否真的活着由帧流错误兜底，见 [_onLinkError]）；
  ///   - 正在连接：不重复发起。
  Future<void> reconnectIfNeededOnResume() async {
    if (profile == null) return;
    if (status == BridgeConnectionStatus.connected ||
        status == BridgeConnectionStatus.connecting) {
      return;
    }
    await reconnect(userInitiated: true);
  }

  /// 刷新会话列表（复用现有连接；未连接时退回 [reconnect]）。
  Future<void> refreshSessions() async {
    final RemoteBridge? client = _client;
    if (client == null) {
      await reconnect(userInitiated: true);
      return;
    }
    try {
      final SessionListOkFrame list = await client.requestSessionList();
      _applySessionList(list);
      error = null;
    } on Object catch (refreshError) {
      // 列表拉不回来 = 这条连接实际已不可用；继续显示「已连接」就是谎报
      await _closeClient();
      sessions = const <SessionSummary>[];
      archivedIds = const <String>{};
      status = BridgeConnectionStatus.failed;
      error = describeError(refreshError);
    }
    _notify();
  }

  /// 建会话（手机「＋」的唯一落点）。
  ///
  /// 宿主在创建那一刻生成 sid 并回执（身份归上游）；成功后把新会话插到列表头做**即时可见**，
  /// 下一次刷新列表时由宿主的完整事实覆盖。失败不抛出：原因写进 [error] 并返回 null。
  ///
  /// @param title 可选标题（null = 让宿主用默认标题）
  /// @param role 可选角色包名（null = 不指定，宿主走「用户默认 → 兜底包」链）
  /// @returns 宿主回执；失败 = null
  Future<SessionCreatedFrame?> createSession({
    String? title,
    String? role,
  }) async {
    final RemoteBridge? client = _client;
    if (client == null) {
      error = '还没有连上 PC。';
      _notify();
      return null;
    }
    try {
      final SessionCreatedFrame created = await client.createSession(
        title: title,
        role: role,
      );
      // 手机只能建「用户自助」会话：出生来源恒为 user（与宿主 createSession 缺省同口径），
      // 因此这里用 user 做分组是事实而非猜测；其余字段给最小的即时值，刷新时被覆盖。
      // 角色名用回执里的**宿主实际落成值**，不用自己选的名字（可能被宿主回落成默认包）。
      sessions = <SessionSummary>[
        SessionSummary(
          sessionId: created.sid,
          title: created.title,
          updatedAt: DateTime.now().toIso8601String(),
          messageCount: 0,
          origin: 'user',
          lastOutcome: null,
          activeRolePackName: created.role,
        ),
        ...sessions,
      ];
      // 登记「待落定」：创建回执标题是宿主读侧占位，首轮问答后内核异步写 autoName。
      // 这里只记调度标记（sid → 占位标题），不是标题副本；真源仍是宿主列表。
      _namingProbe.track(created.sid, created.title);
      error = null;
      _notify();
      return created;
    } on Object catch (createError) {
      error = describeError(createError);
      _notify();
      return null;
    }
  }

  /// 取可选角色包列表（「＋」建会话前用）。
  ///
  /// 三条降级路径都不拦建会话：
  /// - 未连接 → 返回 null（调用方直接建会话会再报「没连上」，这里不重复报错）；
  /// - PC 未声明 `role_list` 能力（旧版本）→ 返回 null，跳过选择器（发出去会被旧宿主当畸形帧断连）；
  /// - 请求失败 → 返回 null，原因写进 [error]。
  /// @returns 列表应答；不可用时 null
  Future<RoleListOkFrame?> loadRolePacks() async {
    final RemoteBridge? client = _client;
    if (client == null) return null;
    if (!_caps.contains('role_list')) return null;
    try {
      final RoleListOkFrame list = await client.requestRoleList();
      error = null;
      _notify();
      return list;
    } on Object catch (listError) {
      error = describeError(listError);
      _notify();
      return null;
    }
  }

  /// 主动断开（只影响本地连接；PC 上的配对关系不变）。
  Future<void> disconnect() async {
    await _closeClient();
    sessions = const <SessionSummary>[];
    archivedIds = const <String>{};
    assistantSid = null;
    status = BridgeConnectionStatus.idle;
    _notify();
  }

  /// 打开会话详情：订阅该 sid 并取一份快照。
  ///
  /// 失败不抛出：错误写进 [SessionView.error]，详情页照常渲染（空态 + 原因），
  /// 不让「进会话」变成点了没反应。
  Future<void> openSession(String sid) async {
    // 用户显式打开任何会话 = 覆盖断线恢复意图：不清的话，断线时记下的旧会话
    // 会在重连成功后反过来覆盖用户刚点开的这一个（恢复标记的清除点之一）。
    _resumeSid = null;
    // 换会话后旧的停止 / 插话请求不再有归处：清掉相关，避免迟到 err 改写新会话的错误文案
    _pendingStopRid = null;
    _pendingInterjectRid = null;
    _pendingResumeRid = null;
    _pendingQueueEditRids.clear();
    activeView = SessionView(
      sid: sid,
      phase: 'idle',
      rounds: <Map<String, Object?>>[],
    );
    _notify();
    final RemoteBridge? client = _client;
    if (client == null) {
      activeView?.error = '还没有连上 PC。';
      _notify();
      return;
    }
    try {
      final SnapshotFrame snapshot = await client.subscribe(sid);
      if (activeView?.sid != sid) return;
      _applySnapshot(snapshot);
    } on Object catch (openError) {
      if (activeView?.sid != sid) return;
      activeView?.error = describeError(openError);
    }
    _notify();
  }

  /// 关闭会话详情（停止渲染；订阅留在 PC 侧，重进会重新拉快照覆盖）。
  ///
  /// 必须带 sid 校验：单槽 [activeView] 可能已被别的详情页换成新会话。
  /// 离开旧页时若无条件清空，会把新页刚打开的视图一起清掉（返回后永久转圈）。
  /// 只有「要关的正是当前这份视图」才清——旧页迟到 / 无关的 close 降级为 no-op。
  ///
  /// @param sid 发起关闭的页面所代表的会话 id
  void closeSession(String sid) {
    if (activeView?.sid != sid) return;
    activeView = null;
    // 用户显式离开详情页：断线后不再自动拉起该会话
    _resumeSid = null;
    _notify();
  }

  /// 回答当前会话的提问（`ask_user`）。
  ///
  /// `answers` 必须与 [SessionView.questions] 顺序一一对应：宿主 `readAnswers` 只校验
  /// 「字符串数组」，`toInputMessage` 按位次透传、不 trim / 不过滤 / 不重排。
  /// 数量不一致时宁可拒绝，也不把错位答案送进内核（错位 = 答非所问，且不会报错）。
  ///
  /// @param answers 按提问顺序的作答（未作答项填空串）
  /// @returns 是否已交给宿主
  Future<bool> answerQuestion(List<String> answers) async {
    final SessionView? view = activeView;
    final RemoteBridge? client = _client;
    if (view == null) {
      // 页面已关：没有 view 可挂错误，退回全局提示，不静默
      notice = '会话已关闭，请重新打开会话后再提交回答。';
      _notify();
      return false;
    }
    if (client == null) {
      // 断线但视图被保留（keepView）：必须显式失败，否则用户只看到「点了没反应」
      view.error = '连接已断开，正在自动重连；请稍后再提交回答。';
      _notify();
      return false;
    }
    if (view.questions.isEmpty) {
      view.error = '这条提问已失效（PC 端状态已变化），请下拉刷新后再试。';
      _notify();
      return false;
    }
    // 位次契约闸：数量必须与待答提问一致（缺项用空串占位，不得少传）
    if (answers.length != view.questions.length) {
      view.error = '作答数量与提问数不一致，已拒绝发送';
      _notify();
      return false;
    }
    try {
      final AnswerCommandFrame frame = buildAnswerCommandFrame(
        rid: 'r-${DateTime.now().microsecondsSinceEpoch}',
        sid: view.sid,
        answers: answers,
      );
      view.error = null;
      client.sendRaw(frame.toWireJson());
      // 不乐观清空 questions：等宿主下一帧（相位离开 waiting）确认，避免「已答」假象。
      // 宿主对 answer 不回 ack，只有快照 / err；若两者都没来（半开 / 未受理），
      // 必须把「静默卡住」变成可见提示，否则用户只看到「点了没反应」。
      _answerAckTimer?.cancel();
      final SessionView sentView = view;
      _answerAckTimer = Timer(answerAckTimeout, () {
        _answerAckTimer = null;
        if (_disposed || !identical(activeView, sentView)) return;
        if (sentView.error != null) return;
        sentView.error = 'PC 未响应（可能连接已断开）。请下拉刷新或重新连接后再提交。';
        _notify();
      });
      return true;
    } on Object catch (answerError) {
      view.error = describeError(answerError);
      _notify();
      return false;
    }
  }

  /// 在当前会话发一条提示词（可附已压缩的图片提案）。
  ///
  /// @param text 用户输入（去首尾空白后为空 = 不发）
  /// @param images 已压缩到桥帧预算内的图片提案（真值由宿主落盘复算，本层不碰字节）
  /// @returns 是否已交给宿主（`false` 时 [SessionView.error] 或 [notice] 有原因）
  Future<bool> sendPrompt(String text, [List<ImageProposal>? images]) async {
    final SessionView? view = activeView;
    final RemoteBridge? client = _client;
    if (view == null || client == null) return false;
    final String body = text.trim();
    if (body.isEmpty) return false;
    try {
      final SendCommandFrame frame = buildSendCommandFrame(
        rid: 'r-${DateTime.now().microsecondsSinceEpoch}',
        sid: view.sid,
        text: text,
        images: images,
      );
      // 宿主受理后由它推 status / 正文增量；这里不乐观改相位（不猜 PC 的裁决）
      client.sendRaw(frame.toWireJson());
      // 仅帧成功交出后留影：按提案字节算摘要（与宿主 imageIngest 同一算法），
      // 快照里 attachments[].sha256 到达时即可命中显示；不进协议、不冒充宿主真值。
      if (images != null) {
        for (final ImageProposal proposal in images) {
          sentImages.remember(proposal);
        }
      }
      // 首条落定跟踪：只对本端新建会话生效（未 track 的 sid 探针直接早退）。
      //  与内核 SessionNamer 的 fire-and-forget 同口径 —— 不在发送当刻猜标题。
      _namingProbe.start(view.sid);
      view.error = null;
      _notify();
      return true;
    } on Object catch (sendError) {
      view.error = describeError(sendError);
      _notify();
      return false;
    }
  }

  /// 在当前会话的运行中轮次插话（`cmd.kind:'interject'`，不新开一轮）。
  ///
  /// 与 [sendPrompt] 的分工由调用方按相位决定：运行中走这里，空闲 / 收场仍走 `send`。
  /// 宿主受理（`queued` / `queued-unpersisted`）**不回 ack**，只推一次该会话更新；
  /// 拒绝才回带同 rid 的 `err`（`not_running` / `stale_phase` / `busy` / `no_session` /
  /// `forbidden`）。因此本方法只负责把帧交给宿主：
  ///   - 不乐观插入气泡、不乐观改相位——插话是否落盘由宿主决定，界面等帧；
  ///   - `ok` 不弹提示；错误由 [_onFrame] 写进 [SessionView.error]。
  ///
  /// @param text 插话正文（去首尾空白后为空 = 不发；正文本身不 trim）
  /// @returns 是否已把帧交给宿主（`false` 时失败原因在 [SessionView.error]）
  Future<bool> interjectPrompt(String text) async {
    final SessionView? view = activeView;
    final RemoteBridge? client = _client;
    if (view == null || client == null) return false;
    if (text.trim().isEmpty) return false;
    try {
      final InterjectCommandFrame frame = buildInterjectCommandFrame(
        rid: 'r-${DateTime.now().microsecondsSinceEpoch}',
        sid: view.sid,
        text: text,
      );
      client.sendRaw(frame.toWireJson());
      // 只登记 rid 供失败回执认领；成功没有回执，成败以随后的帧为准
      _pendingInterjectRid = frame.rid;
      view.error = null;
      _notify();
      return true;
    } on Object catch (interjectError) {
      view.error = describeError(interjectError);
      _notify();
      return false;
    }
  }

  /// 请求继续（解暂停）：`cmd.kind:'resume'`，续跑同一轮、**不开新轮**。
  ///
  /// 相位裁决在宿主：仅 `waiting-pause` 放行。三种答复：
  ///   - `already_resumed`（idle / running / confirm-pending）按契约是**幂等成功**——
  ///     不弹错，只重拉一次快照把本端视图纠正过来（截图式假暂停不该让用户看到红字）；
  ///   - `stale_phase`（还在 `waiting-ask`）换 [resumeStalePhaseNotice]；
  ///   - 真成功**不回 ack**，只推相位增量——按钮随相位消失就是回执。
  ///
  /// @returns 是否已把帧交给宿主（`false` 时失败原因在 [SessionView.error]）
  Future<bool> resumeExecution() async {
    final SessionView? view = activeView;
    final RemoteBridge? client = _client;
    if (view == null || client == null) return false;
    try {
      final ResumeExecutionCommandFrame frame =
          buildResumeExecutionCommandFrame(
            rid: 'r-${DateTime.now().microsecondsSinceEpoch}',
            sid: view.sid,
          );
      client.sendRaw(frame.toWireJson());
      _pendingResumeRid = frame.rid;
      view.error = null;
      _notify();
      return true;
    } on Object catch (resumeError) {
      view.error = describeError(resumeError);
      _notify();
      return false;
    }
  }

  /// 请求停止某会话在本窗口的运行（`cmd.kind:'stop'`，独立控制路由）。
  ///
  /// 为什么不走「等待回执」：宿主 `handleCommand` 对成功停止只回推一次相位更新
  /// （`pushUpdate`），**不回 `cmd_ok`**；只有被拒绝时才发带 `rid` 的 `err`。
  /// 因此本方法只负责把帧交给宿主，成败以随后的 [SessionView.phase] / `error` 为准：
  ///   - `ok`（含 `settled` 幂等成功）：不弹成功提示、不乐观改相位；
  ///   - `no_session`：在 `_onFrame` 里换成 [stopNoSessionNotice]（本窗口未装配）；
  ///   - `forbidden`：复用既有权限文案（`describeRemoteCode`）。
  ///
  /// @param sid 发起页面代表的会话 id；与当前视图不一致时拒绝发送（防止停错会话）
  /// @returns 是否已把帧交给宿主（`false` 时失败原因在 [SessionView.error]）
  Future<bool> stopSession(String sid) async {
    final SessionView? view = activeView;
    final RemoteBridge? client = _client;
    // view / sid 不匹配是防御分支（页面守卫已拦，UI 点不到）；client == null 是
    // 重连窗口的可达路径——停止键无 connected 闸，必须写 error 而非静默，
    // 否则与页面注释「失败原因已由控制器写进 error」相悖。
    if (view == null || view.sid != sid) return false;
    if (client == null) {
      view.error = '连接已断开，正在自动重连；请稍后再点停止。';
      _notify();
      return false;
    }
    try {
      final StopCommandFrame frame = buildStopCommandFrame(
        rid: 'r-${DateTime.now().microsecondsSinceEpoch}',
        sid: sid,
      );
      client.sendRaw(frame.toWireJson());
      // 只登记 rid 供失败回执认领；不记阶段、不改 view.phase（真源仍是宿主帧）
      _pendingStopRid = frame.rid;
      view.error = null;
      _notify();
      return true;
    } on Object catch (stopError) {
      view.error = describeError(stopError);
      _notify();
      return false;
    }
  }

  /// 生成一个不与在途队列编辑撞号的 rid。
  ///
  /// 微秒级连点（或测试里同步触发两次）可能落进同一微秒；撞号的后果是第二笔的
  /// `stale_phase` 被第一笔的回执消费掉，**失败既无文案也不重拉**（静默缺陷）。
  /// 因此撞号即补序号，不靠概率。
  String _nextQueueEditRid(String suffix) {
    final String stamp = 'r-${DateTime.now().microsecondsSinceEpoch}-$suffix';
    String rid = stamp;
    int n = 1;
    while (_pendingQueueEditRids.contains(rid)) {
      n += 1;
      rid = '$stamp-$n';
    }
    return rid;
  }

  /// 撤回排队区的一条（`cmd.kind:'remove_queued_input'`）。
  ///
  /// **不做乐观删除**：位置会随服务端变化漂移，本地先删会让越界回执（`stale_phase`）
  /// 表现为「UI 已删、快照又冒出来」。因此只把帧交给宿主，界面等
  /// `delta.p.kind:'queue'` / 快照回推（宿主成功受理后 `repushIfSubscribed` 必推一次）。
  ///
  /// 回执口径与 `stopSession` 一致：成功不回 ack，只有被拒才回带 `rid` 的 `err`；
  /// `stale_phase` 在 `_onFrame` 里换成 [queueStalePhaseNotice] 并重拉快照。
  ///
  /// @param index 位置下标（0-based，对应 [SessionView.queuedInputs] **当前顺序**）
  /// @returns 是否已把帧交给宿主（`false` 时失败原因在 [SessionView.error]）
  Future<bool> removeQueuedInput(int index) async {
    final SessionView? view = activeView;
    if (view == null) return false;
    // 连点保护：上一笔还没落定（既无 err 也无快照/回推）就不发第二帧
    if (_pendingQueueEditRids.isNotEmpty) {
      view.error = queueEditInFlightNotice;
      _notify();
      return false;
    }
    final RemoteBridge? client = _client;
    if (client == null) {
      // 离线必须给可见反馈：此前这里静默 return，用户点完不知道有没有生效
      view.error = offlineQueueEditNotice;
      _notify();
      return false;
    }
    // 本地越界 = 不发（注定被服务端判 `stale_phase`），且**不设文案**：
    // 真正「队列变了」的判断权在服务端回执，端上再写一句就成了第二套判据。
    if (index < 0 || index >= view.queuedInputs.length) return false;
    try {
      final RemoveQueuedInputCommandFrame frame = buildRemoveQueuedInputFrame(
        rid: _nextQueueEditRid('q'),
        sid: view.sid,
        index: index,
      );
      client.sendRaw(frame.toWireJson());
      _pendingQueueEditRids.add(frame.rid);
      view.error = null;
      _notify();
      return true;
    } on Object catch (queueError) {
      view.error = describeError(queueError);
      _notify();
      return false;
    }
  }

  /// 清空整个排队区（`cmd.kind:'clear_queued_inputs'`，无载荷）。
  ///
  /// 语义与逐条撤回同一取舍：不乐观清空，等宿主回推。
  /// 空队列上点清空也照发 —— 宿主 `queueOp` 的 `clear` 在空队列上是幂等成功，
  /// 端上多做一次「假判断」只会多一条本地说法。
  ///
  /// @returns 是否已把帧交给宿主
  Future<bool> clearQueuedInputs() async {
    final SessionView? view = activeView;
    if (view == null) return false;
    if (_pendingQueueEditRids.isNotEmpty) {
      view.error = queueEditInFlightNotice;
      _notify();
      return false;
    }
    final RemoteBridge? client = _client;
    if (client == null) {
      view.error = offlineQueueEditNotice;
      _notify();
      return false;
    }
    try {
      final ClearQueuedInputsCommandFrame frame = buildClearQueuedInputsFrame(
        rid: _nextQueueEditRid('c'),
        sid: view.sid,
      );
      client.sendRaw(frame.toWireJson());
      _pendingQueueEditRids.add(frame.rid);
      view.error = null;
      _notify();
      return true;
    } on Object catch (queueError) {
      view.error = describeError(queueError);
      _notify();
      return false;
    }
  }

  /// 应答一张审批卡（批准 / 拒绝）。
  Future<void> answerConfirm(String requestId, bool approved) async {
    final SessionView? view = activeView;
    final RemoteBridge? client = _client;
    if (view == null) {
      // 卡片随 view 消失，正常点不到；真到这一步也不能静默（与 answerQuestion 同族）
      notice = '会话已关闭，审批卡已失效。';
      _notify();
      return;
    }
    if (client == null) {
      // 重连窗口（视图保留、连接未就绪）点批准：必须显式失败，否则「点了没反应」
      view.error = '连接已断开，正在自动重连；请稍后再处理审批卡。';
      _notify();
      return;
    }
    try {
      final ConfirmAnswerCommandFrame frame = buildConfirmAnswerFrame(
        rid: 'r-${DateTime.now().microsecondsSinceEpoch}',
        sid: view.sid,
        requestId: requestId,
        approved: approved,
      );
      client.sendRaw(frame.toWireJson());
      // 宿主裁决后推快照 / 相位；本端先移除这张卡，等后续帧确认
      view.attention.removeWhere((item) => item.requestId == requestId);
      view.error = null;
      if (view.attention.isEmpty) _setPendingCount(view.sid, 0);
    } on Object catch (answerError) {
      view.error = describeError(answerError);
    }
    _notify();
  }

  /// 切换到另一份档案并立即重连（多 PC 场景的主入口）。
  ///
  /// 边界：
  ///   - 未完成配对的口令随切换丢弃——口令只存内存且属于导入时那一条串，
  ///     与「进程重启即丢失」同一边界，不为切换引入第二份口令槽；
  ///   - 会话态整体清空：另一台 PC 的会话 / 助手指针与目标连接无关，
  ///     留着会短暂渲染成「上一台 PC 的会话」。
  ///
  /// @param phoneFp 目标档案指纹（[profiles] 中的条目）
  Future<void> switchProfile(String phoneFp) async {
    if (status == BridgeConnectionStatus.connecting) return;
    if (profile?.phoneFp == phoneFp) {
      // 已是当前档案：切换退化为重连（点了当前项不该静默无反应）
      await reconnect(userInitiated: true);
      return;
    }
    PairingProfile? target;
    for (final PairingProfile item in profiles) {
      if (item.phoneFp == phoneFp) {
        target = item;
        break;
      }
    }
    if (target == null) {
      status = BridgeConnectionStatus.failed;
      error = '要切换的档案不存在（可能已被删除）。';
      _notify();
      return;
    }
    await _closeClient();
    _clearSessionState();
    profile = target;
    await store?.setActive(phoneFp);
    _notify();
    await reconnect(userInitiated: true);
  }

  /// 删除一份档案（本地身份材料；PC 端设备表条目仍需在 PC 设置页撤销）。
  ///
  /// 删除的是当前档案：断开连接并清会话态，激活由存储层落到首条剩余档案；
  /// 删除后**不自动重连**——静默把失败错误突然上屏比显示「未连接」更难懂。
  ///
  /// @param phoneFp 目标档案指纹
  Future<void> removeProfile(String phoneFp) async {
    final bool wasActive = profile?.phoneFp == phoneFp;
    final PairingProfileStore? profileStore = store;
    if (profileStore == null) {
      // 无持久化：内存里只有导入时那一份，删它 = 清空
      if (wasActive) {
        await _closeClient();
        _clearSessionState();
        profile = null;
        profiles = const <PairingProfile>[];
        _notify();
      }
      return;
    }
    await profileStore.remove(phoneFp);
    await _refreshProfilesFromStore();
    if (wasActive) {
      await _closeClient();
      _clearSessionState();
      // profile 已由刷新落到首条剩余（或 null）；清理段置 idle，状态如实显示「未连接」
    }
    _notify();
  }

  /// 删除当前激活档案（设置页「删除此档案」入口；多档案语义下的单条删除）。
  Future<void> forgetProfile() async {
    final PairingProfile? current = profile;
    if (current == null) return;
    await removeProfile(current.phoneFp);
  }

  /// 给档案改备注名（纯本地展示字段，不进任何帧）。
  ///
  /// @param phoneFp 目标档案指纹
  /// @param label 新名字（空串 = 取消命名，UI 回落 endpoint 展示）
  Future<void> renameProfile(String phoneFp, String label) async {
    final PairingProfileStore? profileStore = store;
    if (profileStore == null) {
      // 内存场景只有一份档案：改内存里的那份即可
      final PairingProfile? current = profile;
      if (current != null && current.phoneFp == phoneFp) {
        profile = current.withLabel(label);
        profiles = <PairingProfile>[profile!];
        _notify();
      }
      return;
    }
    PairingProfile? target;
    for (final PairingProfile item in profiles) {
      if (item.phoneFp == phoneFp) {
        target = item;
        break;
      }
    }
    if (target == null) return; // 已被并发删除：无事可做
    await profileStore.save(target.withLabel(label));
    await _refreshProfilesFromStore();
    _notify();
  }

  /// 断开后清空会话级状态（切换 / 删除当前档案共用；不碰档案本身与档案列表）。
  ///
  /// 清理面 = 旧 forgetProfile 的范围 + 派发清单与在途请求 rid：
  /// 这些字段都属于「上一条连接」，切换后留着会渲染成另一台 PC 的残留
  /// （派活卡清单、误匹配的停止回执）。`_caps` 不清——下次连接成功时随
  /// `hello_ok.caps` 全量覆盖，清它反而制造「能力窗口期」假象。
  void _clearSessionState() {
    _pendingPairingPasscode = null;
    _resumeSid = null;
    sessions = const <SessionSummary>[];
    archivedIds = const <String>{};
    dispatchedSessions = const <DispatchedSession>[];
    runningSessionIds = const <String>{};
    assistantSid = null;
    activeView = null;
    _pendingStopRid = null;
    _pendingInterjectRid = null;
    _pendingResumeRid = null;
    status = BridgeConnectionStatus.idle;
    error = null;
    notice = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _autoRetryTimer?.cancel();
    _autoRetryTimer = null;
    _answerAckTimer?.cancel();
    _answerAckTimer = null;
    _namingProbe.dispose();
    unawaited(_closeClient());
    super.dispose();
  }

  /// 用当前档案建连（口令只在首次导入时非空）。
  ///
  /// 端点顺序 = 档案首选 → 附加候选（`hp` 落盘后的顺序）。命中端点会被提升为首选并
  /// 落盘（仅顺序变化时写），下次启动先试它。
  ///
  /// 时限分两段（真源 = `transport/remote_timeouts.dart`）：
  ///   - 连接阶段（建连 + 未配对握手）用短时限，拨不通的地址要快速换下一个；
  ///   - 首次配对的批准阶段单独给长时限——PC 用户看见弹窗、核对指纹、点「允许」
  ///     是人的操作，不是网络耗时；把它塞进 4 秒会让首装必失败（原始缺陷）。
  ///
  /// 失败分类（不合并成一句「连接失败」）：
  ///   - 宿主有语义应答（`BridgeErrorException`）/ 证书身份不符（TLS 握手）：立即中止，
  ///     **不换端点重试**——换了地址也是同一身份同一决定，重试只会掩盖问题；
  ///   - 首次配对的 hello 超时（[HandshakeTimeoutException]）：已连上这台 PC，
  ///     只是没等到批准，换端点只会再弹一次窗，同样中止；
  ///   - 网络不可达 / 建连超时：继续下一个端点，全部失败后回报「试过哪些地址」。
  Future<void> _connectSaved({required String? passcode}) async {
    final PairingProfile? saved = profile;
    if (saved == null) return;
    // 重连前把上一条连接关干净——只关连接不碰视图：断线后用户可能已点开新会话
    await _closeClient(keepView: true);
    // 首次配对（带口令）要等 PC 人工批准：总预算必须把批准窗口包进去
    final bool pairing = passcode != null;
    final Duration totalBudget = pairing
        ? remotePairingTotalBudget
        : endpointTotalBudget;
    final DateTime startedAt = DateTime.now();
    final List<String> attempted = <String>[];
    Object? lastError;
    // 总预算剩余（首次配对的批准窗口会吃掉连接阶段预算，取列表要按总预算算）
    Duration remainingTotal() {
      final Duration rest = totalBudget - DateTime.now().difference(startedAt);
      return rest.isNegative ? Duration.zero : rest;
    }

    for (final PairingEndpoint candidate in saved.endpoints) {
      final Duration remaining = remainingTotal();
      if (remaining <= Duration.zero) break;
      attempted.add(candidate.text);
      // 单次尝试的连接阶段时限：不超过单端点上限，也不超过总预算剩余
      final Duration attemptTimeout = remaining < endpointAttemptTimeout
          ? remaining
          : endpointAttemptTimeout;
      final DateTime attemptDeadline = DateTime.now().add(attemptTimeout);
      // 连接阶段还剩多少时间（建连与未配对握手共享；配对的批准等待不占它）
      Duration left() {
        final Duration rest = attemptDeadline.difference(DateTime.now());
        return rest.isNegative ? Duration.zero : rest;
      }

      final RemoteBridge client = _sessionFactory(
        host: candidate.host,
        port: candidate.port,
        profile: saved,
        passcode: passcode,
      );
      try {
        final HelloOkFrame hello = await client.open(
          connectTimeout: left(),
          // 首次配对：hello 要等 PC 弹窗批准，用独立的批准时限（null = 沿用建连剩余）
          helloTimeout: pairing ? remoteApprovalPhaseTimeout : null,
        );
        // 配对的批准窗口可能已耗光连接阶段预算：取列表改用总预算剩余
        final Duration listTimeout = pairing ? remainingTotal() : left();
        if (listTimeout <= Duration.zero) {
          throw TimeoutException('端点 ${candidate.text} 建连后已无剩余时间取会话列表');
        }
        final SessionListOkFrame list = await client.requestSessionList(
          timeout: listTimeout,
        );
        // 能力声明随连接生效：旧宿主没有 role_list 就不发（发出去是断线，不是降级）
        _caps = hello.caps.toSet();
        _applySessionList(list);
        _client = client;
        status = BridgeConnectionStatus.connected;
        error = null;
        // 连上了 = 自愈窗口结束：把自动重试预算还回去（下次断线还能自愈）
        _autoRetryUsed = 0;
        // 连接成功 = 首次配对已完成（口令已被宿主消费）：内存里的待用口令到此为止
        _pendingPairingPasscode = null;
        // 帧旁听：详情页的增量 / 审批提醒 / 错误都从这里进（请求-应答仍走各自 await）。
        // onError 必须有：socket 静默断掉时把「已连接」如实改成「连接失败」，
        // 否则 UI 会永远显示已连接，生命周期恢复也不会重连。
        await _frameSub?.cancel();
        _frameSub = client.frames.listen(
          _onFrame,
          onError: (Object error) => _onLinkError(client, error),
        );
        // 顺序提升先在内存生效：状态区立刻显示真正命中的端点；
        // 落盘随后进行，不让磁盘 IO 拖延「已连接」上屏。
        final PairingProfile promoted = saved.promotedTo(
          host: candidate.host,
          port: candidate.port,
        );
        final bool orderChanged = !identical(promoted, saved);
        if (orderChanged) profile = promoted;
        _notify();
        if (orderChanged) await _persistProfile(promoted);
        // 断线恢复：订阅是连接级的（宿主 conn.subs 随连接销毁），重连后不重订阅，
        // 用户所在的详情页就会停在空态 / 断线时的错误态。目标取二者之一：
        //   - 断线时视图已被清（_closeClient 不 keepView）→ 凭 _resumeSid 回到原会话；
        //   - 视图还在（断线期间用户手动点开的新会话）→ 直接按 activeView 补订阅。
        // 两者不会同时有值：openSession 开头必清 _resumeSid，用户点开会话时视图必换新。
        // 只恢复一次：失败由详情页 error 承接，不无限重试。
        // 水位 resume 的增量恢复暂不接：宿主 sub 无条件推全量快照
        // （remoteBridge.ts subs.add + pushSnapshot 同批），现在接通只会走
        // reset_required 或重复回放，等宿主具备 delta-only 恢复能力再接（台账观察项）。
        final String? resumeTarget = _resumeSid ?? activeView?.sid;
        _resumeSid = null;
        if (resumeTarget != null) unawaited(openSession(resumeTarget));
        return;
      } on Object catch (connectError) {
        await client.close();
        // 宿主明确拒绝了口令（错误 / 过期 / 次数耗尽 / 封禁）：同一口令重试没有意义。
        // 清掉待用口令，「重新连接」回到「必须重新导入连接串」的语义（错误文案已写明）。
        if (connectError is BridgeErrorException &&
            connectError.code == 'bad_passcode') {
          _pendingPairingPasscode = null;
        }
        // 首次配对的 hello 超时 = 已连上 PC、只是没等到批准：换端点只会再弹一次窗
        final bool pairingReplyTimedOut =
            pairing && connectError is HandshakeTimeoutException;
        if (_abortsEndpointFallback(connectError) || pairingReplyTimedOut) {
          status = BridgeConnectionStatus.failed;
          error = describeError(connectError);
          _notify();
          // 身份/批准类失败也排重试是错的：那类失败重试一次仍必败。真正的自愈入口
          // 在下面「全部端点失败」的尾巴上。
          return;
        }
        lastError = connectError;
      }
    }
    status = BridgeConnectionStatus.failed;
    error = _describeAllEndpointsFailed(attempted, lastError);
    _notify();
    // 自动重试的**唯一**排程点：任何一次连接尝试以「全都连不上」收尾，就排下一拍。
    // 次数上限在 `_scheduleAutoRetry` 里判（用户显式动作会把计数归零）。
    _scheduleAutoRetry();
  }

  /// 连接在运行期死掉：把「已连接」如实改成「连接失败」，留给 UI 重连 / 生命周期恢复。
  ///
  /// 只处理当前连接的错误：旧连接的迟到错误不能把新连接标成失败。
  void _onLinkError(RemoteBridge failedClient, Object error) {
    if (_disposed || !identical(_client, failedClient)) return;
    // 断线瞬间记下用户所在的会话：_closeClient 会清视图（旧内容不该停留），
    // 重连成功后凭此回到原处重新订阅——视图已清时保留旧记录（重连失败循环里
    // 不许把上一次的位置覆盖成 null）。
    final SessionView? openView = activeView;
    if (openView != null) _resumeSid = openView.sid;
    status = BridgeConnectionStatus.failed;
    // 注意：参数名 error 会遮蔽同名字段，必须写 this.error（否则失败原因上不了屏）
    this.error = describeError(error);
    // 连接已不可用：关掉它，下次 reconnect 从干净状态开始。
    // 断线后**排一次有限次自动重试**：桌面版没有「回前台」，靠用户点就把
    // 「宿主重启了、客户端还停在连接失败」变成永不解的死局
    // （`MOBILE-RECONNECT-DESKTOP-1` 真机：杀宿主到恢复之间空等 70 秒）。
    // 抖动保护靠次数上限（`autoRetryAttempts`），不是靠「干脆不重试」。
    unawaited(_closeClient());
    _scheduleAutoRetry();
    _notify();
  }

  /// 命中端点是否应当「立即中止回退」。
  ///
  /// 证书身份不符（pin 不变但握手失败）绝不换端点重试：换地址若成功了，
  /// 等于用回退掩盖「这个地址后面不是同一台 PC」——安全不变量优先于连通率。
  bool _abortsEndpointFallback(Object error) {
    return error is BridgeErrorException ||
        error is TlsException ||
        error is HandshakeException ||
        error is StateError;
  }

  /// 把命中端点的顺序落盘（顺序未变时不写）。
  ///
  /// 写盘失败不回滚已建立的连接：只是下次少了「先试上次成功地址」的优化。
  Future<void> _persistProfile(PairingProfile promoted) async {
    final PairingProfileStore? profileStore = store;
    if (profileStore == null) return;
    // 写盘前档案可能已被切换 / 删除（用户在「已连接」后立刻操作设置页）：
    // 只在该指纹仍是当前激活档案时写顺序，避免把旧档案的端点顺序覆盖到新状态上，
    // 也避免 save 与 remove 交错把已删除的档案写回（自然生长的最小守卫，不引入写队列）。
    if (profile?.phoneFp != promoted.phoneFp) return;
    try {
      await profileStore.save(promoted);
    } on Object {
      // 失败静默：档案顺序只是优化项，不影响本次连接与身份材料
    }
  }

  /// 全部端点失败时的上屏文案（列出已尝试地址，便于用户判断该改哪一端）。
  ///
  /// 网络类失败（[SocketException]）不在这里复述单个地址：`describeError` 会绑定
  /// `profile.endpoint`（档案首选），但失败可能来自最后一个附加端点——那是错的归因。
  /// 具体试过哪些地址由括号里的清单给出，主句只说事实：「连不上 PC」。
  String _describeAllEndpointsFailed(
    List<String> attempted,
    Object? lastError,
  ) {
    final String base;
    if (lastError == null) {
      base = '连接失败：没有可用的 PC 地址。';
    } else if (lastError is SocketException) {
      base = '连不上 PC：请确认地址 / 端口 / 防火墙，或重新导入连接串。';
    } else {
      base = describeError(lastError);
    }
    if (attempted.length <= 1) return base;
    return '$base（已尝试 ${attempted.join('、')}）';
  }

  /// 把会话列表应答落进 [sessions]（只剔除助手会话；留存档保留给主页分档）。
  ///
  /// 两处调用（首连 / 下拉刷新）共用这一份判据；分组交给 `session_groups.dart`。
  void _applySessionList(SessionListOkFrame list) {
    archivedIds = list.archivedIds.toSet();
    sessions = list.sessions
        .where((SessionSummary item) => item.sessionId != list.assistantSid)
        .toList(growable: false);
    assistantSid = list.assistantSid;
    // 派发清单 / 在跑集合与列表同批到达：一起落、一起被下一次列表覆盖（不另存副本）。
    dispatchedSessions = list.dispatchedSessions;
    runningSessionIds = list.runningIds.toSet();
    // 列表行的待裁决数（`pendingConfirmCount`）新宿主恒写、含 0：0 就是「一条都没了」。
    // 这是审批卡在 PC 端被裁决后手机侧唯一能收到的证据——status 增量只带内核四值相位，
    // 说不出「还有没有待裁决」，所以清卡不能靠它（见 `_onFrame` 的相位分支注释）。
    // 旧宿主省略该键（读到 null）不走清卡：缺省与「旧宿主没这个字段」不可区分，
    // 保守留卡，等快照或列表计数 0 抵达（三态口径见 `_setPendingCount`）。
    final SessionView? view = activeView;
    if (view != null) {
      for (final SessionSummary item in sessions) {
        if (item.sessionId != view.sid) continue;
        if (item.pendingConfirmCount == 0) view.attention.clear();
        break;
      }
    }
  }

  /// 局部更新某会话的待审批数（提醒到达 / 裁决完成时用；不重拉整张列表）。
  ///
  /// @param onlyIfZero 只在该项当前为 0 时才写入（`true` = 仅点亮角标，不用猜测值覆盖
  ///   宿主下发的准确计数）。`attention` 帧只带单个 `requestId`、不带 count，
  ///   若直接写 1，会把列表刷新得到的「2 个待审批」改错成 1。
  void _setPendingCount(String sid, int count, {bool onlyIfZero = false}) {
    bool changed = false;
    sessions = sessions
        .map((SessionSummary item) {
          if (item.sessionId != sid) return item;
          final int current = item.pendingConfirmCount ?? 0;
          if (onlyIfZero && current > 0) return item; // 已有准确值，不覆盖
          if (current == count) return item; // 同值不重写，避免无关帧触发整页重建
          changed = true;
          return item.withPendingConfirmCount(count > 0 ? count : null);
        })
        .toList(growable: false);
    if (changed) _notify();
  }

  /// 关闭现有连接（幂等；失败不打断新连接流程）。
  Future<void> _closeClient({bool keepView = false}) async {
    // 连接没了，在途的标题探查也失效：静默撤销，不用过期列表覆盖新连接的事实
    _namingProbe.cancelAll();
    // 停止 / 插话请求的失败回执也随连接失效（迟到 err 不该落到下一条连接）
    _pendingStopRid = null;
    _pendingInterjectRid = null;
    _pendingResumeRid = null;
    // 排队编辑的 rid 集合同属这条连接：断开后迟到的回执不该落到下一条连接
    _pendingQueueEditRids.clear();
    // 关闭启动时的那份视图：下面有 await，恢复后若用户已点开新会话
    // （activeView 换了对象），迟到的清空不许把新视图一起抹掉。
    final SessionView? viewAtClose = activeView;
    await _frameSub?.cancel();
    _frameSub = null;
    // 连接没了，打开的会话视图也不再有数据来源：清掉，避免界面停留在旧内容上
    if (!keepView && identical(activeView, viewAtClose)) activeView = null;
    // 派发清单 / 在跑集合同属这条连接的列表快照：断开即失效，不让小圆点在断线后继续转
    dispatchedSessions = const <DispatchedSession>[];
    runningSessionIds = const <String>{};
    // 能力声明属于这条连接：断开即失效（新连接由新的 hello_ok 重新声明）
    _caps = const <String>{};
    final RemoteBridge? client = _client;
    _client = null;
    if (client != null) {
      try {
        await client.close();
      } on Object {
        // 关闭失败不影响后续：socket 已由 close 内部尽力释放
      }
    }
  }

  /// 帧旁听：先更新「跨会话」事实（列表角标），再处理当前打开会话的细节。
  ///
  /// 为什么要分两层：待审批角标属于主页（可能没有任何会话被打开），若和详情页逻辑
  /// 挤在同一个 `activeView == null` 早退里，主页的角标永远不会亮。
  void _onFrame(WireFrame frame) {
    // 任何下行帧都说明链路活着且宿主在回应：撤销「等待回答确认」的超时提示
    _answerAckTimer?.cancel();
    _answerAckTimer = null;
    // ── 跨会话：待审批数（主页角标的唯一更新点）──
    switch (frame) {
      case SessionListOkFrame list:
        // 非请求触发的列表帧：宿主在派活清单 / 运行集合变化时主动重推，
        // 与首连 / 下拉刷新走同一落盘口，已渲染的派活卡即时更新运行态（不重建页面）。
        // 这里只做帧分发——**不**登记 / 消费任何「等这条列表」的请求状态：
        // 在途 `requestSessionList` 的应答配对仍由传输层按 rid 处理，本层不替它认领。
        _applySessionList(list);
        _notify();
      case ConfirmAttentionFrame attention:
        // 只保证角标「亮」，不猜数量：宿主 attention 帧无 count，覆盖会把准确值改坏
        // （精确值来自列表刷新 / 快照里的 pendingConfirmCount）
        _setPendingCount(attention.sid, 1, onlyIfZero: true);
      default:
        break;
    }
    final SessionView? view = activeView;
    if (view == null) return;
    switch (frame) {
      case SnapshotFrame snapshot when snapshot.sid == view.sid:
        _applySnapshot(snapshot);
      case StatusDeltaFrame status when status.sid == view.sid:
        view.phase = status.phase;
        // 暂停事实与相位同源同帧：漏这一步会让「已暂停」永远停在快照那一刻的值
        _applyPauseFacts(view, status.state);
        // 相位离开 waiting(ask) 时宿主下发空 questions ⇒ 提问卡随帧消失
        view.questions = List<PendingQuestion>.of(status.questions);
        // status 增量的 `phase` 是**内核 `TurnState` 四值**（`idle` / `running` / `waiting` /
        // `settled`），宿主五值 `RemotePhase` 的 `confirm-pending` 根本不在其中——拿
        // `!= 'confirm-pending'` 判「审批已裁决」条件恒真，会把还在等裁决的卡在跑一轮的中途清掉。
        // 收场 / 空闲是唯一能自证的两种相位（没有活轮次就没有待裁决），其余一律保留卡片；
        // 裁决完成后的清卡证据由快照 / 列表的 `pendingConfirmCount === 0` 给出。
        if (status.phase == 'settled' || status.phase == 'idle') {
          view.attention.clear();
        }
      case UserMessageDeltaFrame message when message.sid == view.sid:
        // 轮锚确立即上屏用户气泡（不等任务结束）；幂等合并，收场快照仍整体覆盖
        view.rounds = mergeUserMessage(
          rounds: view.rounds,
          roundId: message.roundId,
          userMessage: message.userMessage,
          createdAt: message.createdAt,
        );
      case AppendTextDeltaFrame append when append.sid == view.sid:
        _appendText(view, append.roundId, append.text);
      case ProcessEventDeltaFrame delta when delta.sid == view.sid:
        // 过程事件增量：只做数据入列（幂等 / 排序 / 占位轮判据在纯函数里，可离线单测）
        view.rounds = mergeProcessEvent(
          rounds: view.rounds,
          roundId: delta.roundId,
          eventSeq: delta.eventSeq,
          event: delta.event,
        );
      case QueueDeltaFrame queue when queue.sid == view.sid:
        // 整份替换（宿主 `buildQueueDeltaFrame` 的 `items` 就是完整队列）：
        // 空数组也照抄，它表示「队列已清空」——不做本地 diff，也不乐观合并
        view.queuedInputs = List<QueuedInputItem>.of(queue.items);
      case ConfirmAttentionFrame attention when attention.sid == view.sid:
        // 同一 requestId 不重复入列（宿主可能重发提醒）
        if (!view.attention.any(
          (item) => item.requestId == attention.requestId,
        )) {
          view.attention.add(attention);
        }
        view.phase = 'confirm-pending';
      case ResetRequiredFrame reset when reset.sid == view.sid:
        // 水位不可补：重拉快照（不拿旧数据冒充最新）
        unawaited(openSession(view.sid));
      case ErrFrame err when err.sid == view.sid:
        // 停止的拒绝回执带请求 rid：`no_session` 在停止面是「本窗口未装配」，
        // 与列表面的「会话已删除」不是同一件事，必须换文案（不引导用户去刷新列表）。
        final bool isStopReply =
            _pendingStopRid != null && err.rid == _pendingStopRid;
        if (isStopReply) _pendingStopRid = null;
        // 插话的 `stale_phase` 是「当前相位不允许插话」，与 answer / resume 的
        // 「状态刚变化」不是同一句提示；其余码（not_running / no_session /
        // forbidden / busy）沿用既有翻译。
        final bool isInterjectReply =
            _pendingInterjectRid != null && err.rid == _pendingInterjectRid;
        if (isInterjectReply) _pendingInterjectRid = null;
        // 队列编辑（撤回 / 清空）的 `stale_phase` 只有一个来源：**位置越界**
        // （宿主 `routeQueueEdit` 把越界 index 映射成 `stale_phase`）。它不是说
        // 「现在不能操作」，而是「你看到的队列已经变了」——所以文案指向刷新，
        // 并且必须**立即重拉快照**；重发同一帧只会再越界一次。
        final String? errRid = err.rid;
        final bool isQueueEditReply =
            errRid != null && _pendingQueueEditRids.remove(errRid);
        final bool isResumeReply =
            _pendingResumeRid != null && errRid == _pendingResumeRid;
        if (isResumeReply) _pendingResumeRid = null;
        view.error = isStopReply && err.code == 'no_session'
            ? stopNoSessionNotice
            : isQueueEditReply && err.code == 'stale_phase'
            ? queueStalePhaseNotice
            : isInterjectReply && err.code == 'stale_phase'
            ? interjectStalePhaseNotice
            : isResumeReply && err.code == 'stale_phase'
            ? resumeStalePhaseNotice
            : _describeCode(err.code, err.msg);
        if (isResumeReply && err.code == 'already_resumed') {
          // 幂等成功（会话本就不在暂停态）：本端视图是旧的，用户点了「继续」说明他看到的
          // 界面对不上——静默重拉一次把相位纠正回来，不把「其实是成功」写成红字。
          view.error = null;
          unawaited(openSession(view.sid));
        }
        if (isQueueEditReply && err.code == 'stale_phase') {
          // 重拉会**新建** SessionView（`error` 初值 null），只设一次的话提示刚亮就被清掉。
          // 因此在快照落地后把同一句文案写回新视图：它的生命周期绑定「本次越界」，
          // 下一条快照（`error = null`）照常清掉，不制造粘性假告警。
          final String staleSid = view.sid;
          unawaited(
            openSession(staleSid).then((_) {
              final SessionView? fresh = activeView;
              if (fresh == null || fresh.sid != staleSid) return;
              // 重拉自己会写失败文案（`还没有连上 PC` / `describeError`）。此前无条件覆盖成
              // 「正在刷新…」，用户看不到刷新失败的原因。现在只在成功时写提示，失败时保留原因
              // 并追加一句刷新未完成——两种信息都不许丢。
              fresh.error = fresh.error == null
                  ? queueStalePhaseNotice
                  : '$queueStalePhaseNotice（刷新未成功：${fresh.error}）';
              _notify();
            }),
          );
        }
      default:
        return;
    }
    _notify();
  }

  /// 快照落地：全量替换轮次与相位（收场 / 重同步都走这里）。
  void _applySnapshot(SnapshotFrame snapshot) {
    final SessionView? view = activeView;
    if (view == null || view.sid != snapshot.sid) return;
    // 快照 = 宿主受理后的最新状态：走到这里说明队列编辑已落定（无论成败），
    // 清掉在途标记，否则连点保护会一直挂着，后续撤回再也发不出去。
    _pendingQueueEditRids.clear();
    // 快照仍是全量替换（不合并、不叠加旧轮），只在消费侧取尾部窗口：
    // 与 PC historyLoad 的 60 轮口径对齐，避免长会话拖慢首屏与滚动。
    view.rounds = recentRoundsWindow(snapshot.rounds);
    view.phase = snapshot.phase;
    _applyPauseFacts(view, snapshot.state);
    // 提问随快照整体替换（快照是唯一可靠真相；不做增量合并，避免残留已答题目）
    view.questions = List<PendingQuestion>.of(snapshot.questions);
    // 队列同样整份替换：快照里缺该键 = **空队列**（清空正是这么表达的）。
    // 这里绝不能写成「有值才覆盖」——那会让清空永远到不了界面。
    view.queuedInputs = List<QueuedInputItem>.of(snapshot.queuedInputs);
    // 快照里的相位是内核 `TurnState` 四值（`idle` / `running` / `waiting` / `settled`），
    // **没有**宿主 `RemotePhase` 的 `confirm-pending`。此前拿 `!= 'confirm-pending'` 判「旧审批卡
    // 已失效」，条件恒真 ⇒ 每一次重拉快照都会把还在等裁决的卡连角标一起清掉。
    // 快照能自证的只有两种相位「不可能还有待裁决」：轮已收场（`settled`）/ 会话空闲（`idle`）。
    // 其余相位保守保留——审批卡的增删由 `attention` 帧与 status 增量维护（后者比的是五值
    // `RemotePhase`，见上方 `ConfirmAttentionFrame` 分支）；用户误点已被处理的旧卡时，
    // 宿主回的错误码会给出可见反馈，比「卡凭空消失」可诊断。
    //
    // 有了宿主下发的确切计数（`pendingConfirmCount`，新宿主恒写含 0）就不必再靠相位反推：
    // 读到 0 = 可以精确清卡；读到正数只校角标，不凭空造卡（造卡需要 requestId，快照里没有）。
    // 旧宿主没有该键（null）才退回相位判据——把 null 当 0 会在旧宿主上误清活卡。
    final String snapshotPhase = snapshot.phase;
    final int? pendingConfirmCount = snapshot.pendingConfirmCount;
    if (pendingConfirmCount != null) {
      if (pendingConfirmCount == 0) view.attention.clear();
      _setPendingCount(view.sid, pendingConfirmCount);
    } else if (snapshotPhase == 'settled' || snapshotPhase == 'idle') {
      view.attention.clear();
    }
    view.error = null;
  }

  /// 把 `TurnState` 的暂停事实写进视图（快照与状态增量共用同一派生，见 [pauseFactsOf]）。
  void _applyPauseFacts(SessionView view, Map<String, Object?> state) {
    final ({bool paused, bool pausePending}) facts = pauseFactsOf(state);
    view.paused = facts.paused;
    view.pausePending = facts.pausePending;
  }

  /// 正文增量：按 `roundId` 追加到最后一段（轮不存在则新建一轮，避免首帧前丢字）。
  void _appendText(SessionView view, String roundId, String suffix) {
    Map<String, Object?>? target;
    for (final Map<String, Object?> round in view.rounds) {
      if (round['id'] == roundId) {
        target = round;
        break;
      }
    }
    if (target == null) {
      // 快照还没到 / 首帧先到：先落一轮占位，后续快照会整体覆盖
      target = <String, Object?>{
        'id': roundId,
        'userMessage': <String, Object?>{'role': 'user', 'content': ''},
        'status': 'running',
      };
      view.rounds.add(target);
    }
    final Object? rawAssistant = target['assistantMessage'];
    final Map<String, Object?> assistant = rawAssistant is Map<String, Object?>
        ? rawAssistant
        : <String, Object?>{'role': 'assistant', 'content': ''};
    assistant['content'] = '${assistant['content'] ?? ''}$suffix';
    target['assistantMessage'] = assistant;
    if (target['status'] is! String) target['status'] = 'running';
  }

  /// 把异常翻译成用户能懂的一句话（不暴露内部类型名）。
  @override
  String describeError(Object error) {
    if (error is FormatException) return error.message;
    if (error is StateError) return error.message;
    if (error is BridgeErrorException)
      return _describeCode(error.code, error.message);
    if (error is HandshakeTimeoutException) {
      // 与「拨不通」分开说：socket 已连上，缺的是 PC 侧人工批准。
      // 口令在批准成功前不会被宿主消费，所以「重新连接」可直接重试同一条串。
      return '已连上 PC，但在等待配对批准时超时：请让 PC 上的人点「允许」，然后点「重新连接」重试（同一条连接串仍然有效）。';
    }
    if (error is TimeoutException) {
      return '连接超时：请确认手机能访问该地址（同一局域网，或公网地址 / 端口映射正确），且 PC 上的远程桥正在运行。';
    }
    if (error is SocketException) {
      return '连不上 ${profile?.endpoint ?? 'PC'}：请确认地址 / 端口 / 防火墙，或重新导入连接串。';
    }
    if (error is TlsException || error is HandshakeException) {
      return '证书校验失败：PC 身份已变化（换地址也不能绕过）。请让 PC 重新生成配对连接串后再导入。';
    }
    return '连接失败：$error';
  }

  /// 宿主错误码 → 用户可读的一句话（翻译单点在顶层 [describeRemoteCode]）
  String _describeCode(String code, String? message) =>
      describeRemoteCode(code, message);

  /// 默认设备展示名（宿主设备表里显示；不承担身份判据）。
  ///
  /// ⚠️ `Platform.localHostname` 在 Android / iOS 恒为 `localhost`（平台限制），
  /// 直接拼进去只会得到 `memora (localhost)`——对辨认设备毫无帮助，还会被误读成
  /// 「这台电脑叫 localhost」。故移动端只报平台类别；拿真实机型需平台通道或新依赖，
  /// 当前不为一个展示名引入。
  String _defaultDeviceName() {
    final String hostname = Platform.localHostname.trim();
    final bool hostnameUsable =
        hostname.isNotEmpty &&
        hostname != 'localhost' &&
        hostname != '127.0.0.1';
    if (!hostnameUsable) {
      if (Platform.isAndroid) return 'Android 手机';
      if (Platform.isIOS) return 'iPhone';
      return 'memora phone';
    }
    return 'memora ($hostname)';
  }

  /// 通知监听者（dispose 后静默，避免页面已销毁还 setState）。
  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }
}
