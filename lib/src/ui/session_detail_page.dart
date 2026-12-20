/// 会话详情页 —— 手机端的**操作面**：看轮次、看流式输出、发提示词、处理审批。
///
/// 数据真源：`BridgeConnectionController` 里的 [SessionView]（快照全量 + 增量合并的唯一产物）。
/// 本页不解析帧、不维护连接，只做两件事：渲染 [SessionView]、把用户动作交回控制器。
///
/// 边界（如实写清，避免被读成「手机端已完全对齐 PC」）：
///   - 过程事件以 `ProcessTimeline` 呈现（一行摘要 + 点开看明细）；
///   - 审批卡来自 `attention` 提醒：宿主在 `sub` 时会为在挂的卡补发一次（2026-11-28），
///     因此进入会话即可拿到 requestId；只有与未实现补发的旧宿主配对时才需等下一张卡。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'process_detail_model.dart';
import 'process_timeline.dart';
import 'package:memora_mobile/memora_mobile.dart';

import 'assistant_tasks_page.dart';
import 'attachment_picker.dart';
import 'connection_controller.dart';
// 宝对话流内的派活卡：时间线排布判据（纯函数）与卡片组件分开，页面只负责接线。
import 'dispatch_cards.dart';
import 'dispatch_session_card.dart';
// 改动清单点击 → 文件预览（同一套只读文件面，root 固定 0 = 主工作区）
import 'files_page.dart';

/// 停止键的**相位**判据（唯一真源 = 订阅来的 `view.phase`）。
///
/// ⚠️ 本函数只回答「相位上是否可停」，**不回答「这是不是宝会话」**：宝形态按宿主语义
/// 没有运行时（脱手模型），调用点必须再叠加形态门（见 build 里 `canStop` 的判据）。
///
/// 为什么不用 `runningIds` / `lastOutcome`：前者是派发清单的拉取快照、后者是上一轮结果，
/// 都不能回答「这一轮现在是否还在跑」；用它们会让停止键在错误时机出现 / 消失。
///
/// 相位有两套词表（见 [_PhaseBar]）：快照给 `waiting`，状态增量给 `waiting-ask` /
/// `waiting-pause`。三者都是「会话仍活跃」，同一逻辑态不能因帧来源不同而显隐不同，
/// 故一并视为可停。
///
/// `confirm-pending` 明确不显示：宿主此时 abort 能让本轮收场，但审批条目没有取消入口，
/// 会留到回答或 30 分钟超时——此时停止是「停不彻底」的假动作，不给用户这个按钮。
bool isStoppablePhase(String? phase) => switch (phase) {
  'running' || 'waiting' || 'waiting-ask' || 'waiting-pause' => true,
  _ => false,
};

/// 会话详情页。
///
/// 两种入口共用一个页面（避免把输入区 / 轮次渲染复制成两份）：
///   - 真实会话：默认构造，进入即订阅 sid 并拉快照；
///   - 新建草稿：`SessionDetailPage.draft`，**不碰宿主**，首条消息发送时才建会话
///     （与 PC 对话面板「＋」同语义：先给空白页，首次发送才落会话记录）。
class SessionDetailPage extends StatefulWidget {
  /// 构造详情页（真实会话）。
  ///
  /// @param controller       连接控制器（与列表页同一份）
  /// @param sid              会话定址
  /// @param title            列表页带来的标题（仅展示；不承担定址）
  /// @param initialFocusText 派活卡点击带来的「派活原文」：快照落地后滚到该轮；
  ///                         null = 停在最新轮（默认行为）
  const SessionDetailPage({
    super.key,
    required this.controller,
    required this.sid,
    required this.title,
    this.initialFocusText,
  }) : draftRole = null;

  /// 构造草稿页（新建会话的空白页，尚未在 PC 上创建任何会话）。
  ///
  /// @param controller 连接控制器
  /// @param draftRole  用户选定的角色包名（null = 不指定，建会话时由宿主走默认链）
  const SessionDetailPage.draft({
    super.key,
    required this.controller,
    this.draftRole,
  }) : sid = '',
       title = '新对话',
       initialFocusText = null;

  /// 连接控制器。
  final BridgeConnectionController controller;

  /// 会话定址（草稿页为空串 = 尚未创建）。
  final String sid;

  /// 会话标题（展示用）。
  final String title;

  /// 草稿页选定的角色包名；真实会话页恒为 null。
  final String? draftRole;

  /// 打开后要定位的派活原文（null = 不定位，停在最新轮）。
  final String? initialFocusText;

  @override
  State<SessionDetailPage> createState() => _SessionDetailPageState();
}

/// [SessionDetailPage] 的状态：输入框 + 订阅控制器 + 进入即订阅（草稿页进入不订阅）。
class _SessionDetailPageState extends State<SessionDetailPage> {
  /// 提示词输入框（文本的唯一真源）。
  final TextEditingController _input = TextEditingController();

  /// 待发送图片提案（图片的唯一读口：只由 [_onPick] 写入、[_send] 消费并清空）。
  ///
  /// 与 `_input.text` 是「两条内容通道」而非「同一事实两处登记」：文本与图片是不同类型，
  /// 天然不会漂移；两者同在 [_send] 成功回执后一次性清空，生命周期对齐。
  List<ImageProposal> _pendingImages = <ImageProposal>[];

  /// 引用快照（单槽，页面本地态）：文本快照，不落盘、不下发、不进协议。
  ///
  /// 再引用 = 覆盖；发送成功 / 点 ✕ / 离开本页即清空。切会话天然清空——
  /// 每个会话一个 [SessionDetailPage] 实例，State 不跨会话复用。
  String _quoteText = '';

  /// 滚动控制器（打开定位、发送后、一键到底共用同一份位置与目标读取点）。
  final ScrollController _scroll = ScrollController();

  /// 当前已定位到底部的会话 sid；空串 = 尚未定位。
  ///
  /// 为什么按 sid 记而不是 bool：`openSession` 先建空 view（rounds 空）再异步取快照，
  /// 两次都 notify；且生成中的每个增量也 notify。只有「快照落地后第一次」才该瞬移到底，
  /// 否则用户翻历史看旧轮时会被增量反复拽回底部。sid 变化即新会话，重新定位一次。
  String _bottomSnappedSid = '';

  /// 待定位的派活原文（从派活卡点进来时由 `initialFocusText` 带入；定位一次即消费）。
  ///
  /// 为什么不直接用 `widget.initialFocusText`：定位要等快照落地，且只做一次；
  /// 每次 `_onChanged` 都读 widget 值会在快照替换后反复把用户拽回同一轮。
  late String? _pendingFocusText;

  /// 已定位轮 id（ListView 用它把 [GlobalKey] 挂到目标轮上，做 `ensureVisible`）。
  String? _focusRoundId;

  /// 目标轮的定位钥匙（每次定位新建；不跨会话 / 跨轮复用）。
  GlobalKey _focusKey = GlobalKey();

  /// 距底部是否超过阈值（决定「一键到底」按钮显隐；在底部时按钮是死键，不显示）。
  bool _awayFromBottom = false;

  /// 当前会话 id：草稿页首次发送建会话成功后替换成宿主下发的真实 sid。
  late String _sid = widget.sid;

  /// 当前标题：草稿页建会话后换成宿主回执里的标题。
  late String _title = widget.title;

  /// 草稿页是否正在建会话（在途时禁用输入，避免重复点击建出多个空会话）。
  bool _creating = false;

  /// 停止键的本地防连点标记（**不是**「是否在跑」的第二份真源）。
  ///
  /// 只表示「这次点击已经发出、还在等宿主反应」：相位离开可停态即复位；
  /// 宿主若迟迟不推相位帧，用 [_stopCooldown] 兜底复位，避免按钮永久变灰。
  bool _stopping = false;

  /// 防连点兜底计时器（3s；宿主不推相位时不让停止键永久禁用）。
  Timer? _stopCooldown;

  /// 是否仍是草稿页（没有 sid = 宿主上还没有这个会话）。
  bool get _isDraft => _sid.isEmpty;

  /// 本页可渲染的会话视图（唯一读口）。
  ///
  /// 控制器只有一份单槽 [BridgeConnectionController.activeView]，会被别的详情页覆盖。
  /// 不比对 sid 就会把别的会话的轮次 / 相位画到本页，输入也会发到别人的 sid。
  /// 只有 activeView 的 sid 与本页 `_sid` 一致才算数，其余一律按「未载入」处理。
  SessionView? _sessionView() {
    final SessionView? view = widget.controller.activeView;
    if (_isDraft || view == null || view.sid != _sid) return null;
    return view;
  }

  @override
  void initState() {
    super.initState();
    // 派活原文只在打开时取一次：后续 `didUpdateWidget` 不刷新定位目标（同页不换会话）。
    _pendingFocusText = widget.initialFocusText;
    widget.controller.addListener(_onChanged);
    _scroll.addListener(_onScroll);
    // 只有真实会话才订阅；草稿页此时在 PC 上还不存在，发 sub 会被宿主拒绝。
    //
    // ⚠️ 必须推迟到首帧之后：`openSession` 会同步 `notifyListeners`，监听方 HomeView 随即
    // `setState`，而此刻本页仍在 `initState` → `_firstBuild`（构建期）⇒ Flutter 抛
    // 「setState() or markNeedsBuild() called during build」（2026-11-29 桌面端真机栈实证：
    // initState → openSession → _notify → HomeView._onChanged → setState）。
    final String sid = widget.sid;
    if (sid.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.controller.openSession(sid);
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    _scroll.removeListener(_onScroll);
    // 延后到本帧结束再关会话：closeSession() 会 _notify()，而此刻正处在
    // `finalizeTree`（widget 树锁定期），监听者 HomeView.setState 会抛
    // 「setState() called when widget tree was locked」。下一帧树已解锁，安全。
    // 会话订阅本身留在 PC 侧，晚一帧关闭语义无差（重进会重新拉快照覆盖）。
    final BridgeConnectionController controller = widget.controller;
    // 带上本页 sid：控制器单槽 activeView 可能已被任务页里的详情覆盖，
    // 无条件关闭会清掉别人的视图（见 connection_controller.closeSession 注释）。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => controller.closeSession(_sid),
    );
    _input.dispose();
    _scroll.dispose();
    _stopCooldown?.cancel();
    super.dispose();
  }

  /// 控制器状态变化时重建（相位 / 增量 / 错误都从这里来）。
  ///
  /// 快照落地后做**一次**瞬移定位：判据 = 本会话 sid 尚未 snap 且 rounds 已有内容。
  /// 放 postFrame 而非当场跳——列表刚 setState 还没布局，此刻 maxScrollExtent 是旧值。
  void _onChanged() {
    if (!mounted) return;
    // 标题跟随宿主列表的同一份事实：新会话首轮后内核异步命名，控制器有界重拉列表，
    // 这里只从单一读口取已落地标题；列表尚未到达时保留既有标题，不拿 sid 冒充事实。
    if (_sid.isNotEmpty) {
      final String? landed = widget.controller.titleFor(_sid);
      if (landed != null && landed != _title) _title = landed;
    }
    final SessionView? view = _sessionView();
    if (view != null &&
        view.rounds.isNotEmpty &&
        _bottomSnappedSid != view.sid) {
      _bottomSnappedSid = view.sid;
      final String? focus = _pendingFocusText;
      final int focusIndex = focus == null
          ? -1
          : roundIndexForText(view.rounds, focus);
      // 原文只消费一次：快照后续增量替换轮次时不重复拽回同一轮。
      _pendingFocusText = null;
      final Object? focusRoundId = focusIndex >= 0
          ? view.rounds[focusIndex]['id']
          : null;
      if (focusRoundId is String && focusRoundId.isNotEmpty) {
        _focusRoundId = focusRoundId;
        _focusKey = GlobalKey();
        // 先让本次 setState 把目标轮（带 key）构建出来，再按实际布局滚动。
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _scrollToFocusKey(),
        );
      } else {
        // 没有派活原文 / 目标轮不在当前窗口：停在最新轮（打开会话的默认行为）。
        _scrollToBottom(animated: false);
      }
    }
    // 相位已离开可停态（宿主受理停止后推帧）：解除防连点，按钮随显隐判据一起消失
    if (_stopping && !isStoppablePhase(view?.phase)) {
      _stopCooldown?.cancel();
      _stopCooldown = null;
      _stopping = false;
    }
    setState(() {});
  }

  /// 滚动位置变化时更新「一键到底」按钮显隐。
  ///
  /// 阈值 96px（约一条消息的身高）：离底不到一条消息时按钮不冒出来打扰；
  /// 真翻上去看历史才出现。只在布尔翻转时 setState，避免每帧重建整页。
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final double remaining =
        _scroll.position.maxScrollExtent - _scroll.position.pixels;
    final bool away = remaining > 96;
    if (away != _awayFromBottom) setState(() => _awayFromBottom = away);
  }

  /// 是否允许输入 / 选择附件（同一判据，避免输入条与弹窗各判一份）。
  ///
  /// 草稿页没有视图，可发条件只看连接与建会话是否在途；
  /// 真实会话仍要等视图载入，ask 等待态不放开普通文本（只能走提问卡逐题作答）。
  ///
  /// `running` / `confirm-pending` 都允许文本补充：远程 `interject` 真值表放行这两相，
  /// 审批期的补充进内核队列、审批后消费，不替代上方审批卡。只有 ask 等待态锁住普通
  /// 输入（必须逐题作答）。附件在插话态仍禁用：该通道只承载文本，带着图片发送会造出
  /// 「图已随插话投递」的假象。
  bool _canSend(bool connected, SessionView? view) =>
      connected &&
      !_creating &&
      (_isDraft || (view != null && !view.hasQuestions));

  /// 写入引用快照（单槽：再引用覆盖，空串不建立快照）。
  ///
  /// 「引用此回答」与「引用此气泡」共用这一个出口——快照只认文本，不认来源；
  /// 谁引用都落到同一枚胶囊，避免两套引用状态漂移。
  void _setQuote(String text) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;
    setState(() => _quoteText = trimmed);
  }

  /// 清空引用快照（胶囊 ✕）。
  void _clearQuote() {
    if (_quoteText.isEmpty) return;
    setState(() => _quoteText = '');
  }

  /// 发送提示词：成功才清空输入框（失败保留内容，用户不必重打）。
  ///
  /// 运行中有文本走 `interject`：语义是**补充到当前轮**，不是排队等收场后另开一轮。
  ///
  /// PC 默认档的「运行中回车」进入宿主下一轮排队队列，收场后自动开新轮；远程 `send`
  /// 在 running 相位仍回 `busy`。手机已有该队列的读面、单条撤回与清空
  /// （`queuedInputs` / `QueueDeltaFrame` / `remove_queued_input` / `clear_queued_inputs`），
  /// 但没有向它追加条目的入队帧。因此这里**不能**把 interject 改名成 send，
  /// 也不能在手机本地另排一份（两份队列会对同一条文本重复发轮）。
  /// 其余可新轮的相位仍走普通 `send`；空文本在运行中由停止键占位，不会落到这里。
  Future<void> _send() async {
    if (_isDraft) {
      await _createAndSend();
      return;
    }
    // 视图已被别的会话覆盖（还没重新订阅回来）时不发：
    // sendPrompt 读的是控制器单槽 activeView，绕过本页守卫就会发到别人的 sid。
    final SessionView? view = _sessionView();
    if (view == null) return;
    if (view.canInterject) {
      await _interject();
      return;
    }
    final bool sent = await widget.controller.sendPrompt(
      // 引用块在**发送时**才拼进文本（不写回控制器）：避免组字期改选区，
      // 也让「改主意」只需点 ✕ 清快照，不必从输入框里删引用行。
      composeQuotedMessage(_quoteText, _input.text),
      _pendingImages,
    );
    if (!sent) return;
    // 成功才清空：文本 / 引用 / 图片同一时点复位，不存在「发了但胶囊还在」的漂移态。
    _input.clear();
    _quoteText = '';
    _pendingImages = <ImageProposal>[];
    if (mounted) setState(() {});
    _scrollToBottom();
  }

  /// 补充到当前轮：只把 `cmd{kind:'interject'}` 交给宿主，不做乐观插入。
  ///
  /// 适用相位由 [SessionView.canInterject] 给出（running / confirm-pending）。
  /// 文本是否落盘 / 是否排队由宿主决定（内核 `pendingInterjections` 是唯一队列真源），
  /// 界面等后续相位 / 快照帧。图片不随插话发送（宿主插话面只收文本），留在待发列表。
  Future<void> _interject() async {
    final String text = composeQuotedMessage(_quoteText, _input.text);
    if (text.trim().isEmpty) return;
    final bool handed = await widget.controller.interjectPrompt(text);
    if (!handed) return;
    _input.clear();
    _quoteText = '';
    if (mounted) setState(() {});
  }

  /// 点「继续」：只把 `cmd.kind:'resume'` 交给宿主，不做乐观相位变更。
  ///
  /// 成功不回 ack，相位帧到达后按钮自己消失（那是唯一的回执）；失败原因由控制器
  /// 写进 [SessionView.error]，页面沿用既有错误条展示，不再另做一套提示。
  Future<void> _resume() async {
    final SessionView? view = _sessionView();
    if (view == null || !view.canResume) return;
    await widget.controller.resumeExecution();
  }

  /// 点击停止键：只把 `cmd.stop` 交给宿主，不做乐观状态变更。
  ///
  /// 可用性已在按钮侧按 [isStoppablePhase] 判过；这里再判一次是防「点击与相位帧赛跑」时
  /// 把停止发到已经收场的会话上（宿主虽然幂等，但没必要发）。
  /// 成功不弹提示：PC 会推相位帧，按钮随相位消失就是最好的回执。
  Future<void> _stop() async {
    if (_stopping) return;
    final SessionView? view = _sessionView();
    if (view == null || !isStoppablePhase(view.phase)) return;
    setState(() => _stopping = true);
    final bool handed = await widget.controller.stopSession(_sid);
    if (!mounted) return;
    if (!handed) {
      // 发送失败（未连接 / 帧构造失败）：失败原因已由控制器写进 error，允许立即重试
      setState(() => _stopping = false);
      return;
    }
    // 相位通常随后就到并在 _onChanged 复位；这里是「宿主不推帧」的兜底
    if (!_stopping) return;
    _stopCooldown?.cancel();
    _stopCooldown = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() => _stopping = false);
    });
  }

  /// 打开宝任务页；返回后按本页 sid 重新订阅。
  ///
  /// 任务页里的详情会占用控制器单槽 activeView，关闭时把它清空；
  /// 回到本页必须重新拉一次本页快照（不新增第二份视图状态）。
  Future<void> _openAssistantTasks() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            AssistantTasksPage(controller: widget.controller),
      ),
    );
    if (!mounted || _sid.isEmpty) return;
    // 只看了任务列表、没进任务详情 ⇒ 本页视图还在，不需要重拉（避免闪一次加载态）。
    if (_sessionView() != null) return;
    // 重新订阅后允许再做一次「落地即贴底」：本页 State 没销毁，旧标记会挡住定位。
    _bottomSnappedSid = '';
    unawaited(widget.controller.openSession(_sid));
  }

  /// 处理「＋」弹窗选择：文件引用插入输入框，图片加入待发列表。
  Future<void> _onPick() async {
    final AttachmentPick? pick = await showAttachmentPicker(
      context: context,
      controller: widget.controller,
      canPickFiles: widget.controller.canBrowseFiles,
    );
    if (pick == null || !mounted) return;
    if (pick is FileReferencePick) {
      // 注入为纯文本引用（不是 PC 的 ChatRef）：模型要读内容自行调 read_file。
      // 这是「指针」不是「内容快照」，与 files_page.dart 不缓存文件的纪律一致。
      final String ref = '@${pick.path}';
      final String current = _input.text;
      final String next = current.isEmpty
          ? ref
          : '${current.endsWith(' ') || current.endsWith('\n') ? '' : ' '}$ref';
      _input.value = _input.value.copyWith(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
      return;
    }
    if (pick is ImagePicks) {
      // 累加也走同一前置判据：多次选图不能靠 State 突破一轮上限（SSOT 单点）。
      final List<ImageProposal> kept = capImagesToTurnLimit(
        _pendingImages.length,
        pick.images,
      );
      setState(
        () => _pendingImages = <ImageProposal>[..._pendingImages, ...kept],
      );
      final int dropped = pick.images.length - kept.length;
      if (dropped > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('本轮最多 $maxSendImages 张，另有 $dropped 张未加入')),
        );
      }
    }
  }

  /// 草稿页的发送：先建会话（带上用户选的角色），再订阅、再发首条消息。
  ///
  /// 顺序是契约：`session_create` 必须先于 `send`（宿主按 sid 定址，sid 只能由创建回执给出）。
  /// 建会话失败就留在草稿页——不拿临时 sid 继续发，也不退化成「先建了空会话再说」。
  Future<void> _createAndSend() async {
    final String text = _input.text;
    if (text.trim().isEmpty || _creating) return;
    setState(() => _creating = true);
    final SessionCreatedFrame? created = await widget.controller.createSession(
      role: widget.draftRole,
    );
    if (!mounted) return;
    if (created == null) {
      // 失败原因由控制器写进 error（页面上方红条），这里只恢复输入
      setState(() => _creating = false);
      return;
    }
    setState(() {
      _sid = created.sid;
      _title = created.title;
    });
    // 先订阅拿到视图，再发首条消息（控制器 sendPrompt 依赖 activeView）
    await widget.controller.openSession(created.sid);
    if (!mounted) return;
    final bool sent = await widget.controller.sendPrompt(
      composeQuotedMessage(_quoteText, text),
      _pendingImages,
    );
    if (!mounted) return;
    setState(() => _creating = false);
    if (!sent) return;
    _input.clear();
    _quoteText = '';
    _pendingImages = <ImageProposal>[];
    _scrollToBottom();
  }

  /// 滚到底（**唯一目标读取点**：`maxScrollExtent` 只在这里取一次）。
  ///
  /// - [animated] = false：打开会话快照落地后的瞬移定位，不能有动画（否则用户看见
  ///   页面从顶滑到底，像被拽了一把）；发送后 / 一键到底用 true 保留滚动反馈。
  /// - 等一帧布局完成再滚：新消息上屏后才拿得到真实的最大滚动位置。
  void _scrollToBottom({bool animated = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final double target = _scroll.position.maxScrollExtent;
      if (animated) {
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      } else {
        _scroll.jumpTo(target);
        // 首帧的 maxScrollExtent 是 ListView 对未构建 item 的估算高度；Markdown 正文
        // 上屏后真实高度变大，底部会「往下长」。补一帧用稳定后的位置再贴一次，
        // 否则长会话打开时停在估算底上方，看起来像「拉不到底」。两帧间隔不足一帧，
        // 用户来不及干预；snap 仍按 sid 只做一次（这组补帧是同一次 snap 的延续）。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_scroll.hasClients) return;
          final double settled = _scroll.position.maxScrollExtent;
          if ((settled - _scroll.position.pixels).abs() > 1) {
            _scroll.jumpTo(settled);
          }
        });
      }
    });
  }

  /// 滚动到派活卡对应的目标轮（通过挂在目标轮上的 [GlobalKey] 精确定位）。
  ///
  /// 为什么逐屏扫描而不是 `index * 固定行高`：一轮正文高度可能从几十到几千像素
  /// （Markdown / 工具时间线），估算偏移会把用户丢到错误位置；这里每次只前进约一屏，
  /// 目标轮被 `ListView.builder` 构建后立刻 `ensureVisible` 命中即停（有界 64 步）。
  Future<void> _scrollToFocusKey() async {
    for (int step = 0; step < 64; step++) {
      if (!mounted || !_scroll.hasClients) return;
      final BuildContext? target = _focusKey.currentContext;
      if (target != null) {
        await Scrollable.ensureVisible(
          target,
          // 目标轮停在视口上方 15% 处：能看到它前面的上下文，不是贴顶。
          alignment: 0.15,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
        return;
      }
      final ScrollPosition position = _scroll.position;
      if (position.pixels >= position.maxScrollExtent - 1) return;
      position.jumpTo(
        (position.pixels + position.viewportDimension * 0.8).clamp(
          0.0,
          position.maxScrollExtent,
        ),
      );
      // 等这一帧布局完成，目标轮才可能进入 builder 的构建范围。
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  /// 打开派活卡指向的会话（本地导航，不发任何远程命令）。
  ///
  /// 拿到派活原文 [DispatchCardSpec.text] 时带进详情页做轮次定位；拿不到就打开并停在
  /// 最新轮。返回后与「宝任务页」同一套补救：单槽 activeView 可能已被别的详情页覆盖，
  /// 需要按本页 sid 重新订阅（否则返回后永久转圈）。
  Future<void> _openDispatched(DispatchCardSpec card) async {
    final String? focusText = card.text;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => SessionDetailPage(
          controller: widget.controller,
          sid: card.sid,
          title: card.title,
          initialFocusText: (focusText == null || focusText.isEmpty)
              ? null
              : focusText,
        ),
      ),
    );
    if (!mounted || _sid.isEmpty) return;
    // 只看了目标会话的列表 / 没真正替换本页视图时不需要重拉，避免闪一次加载态。
    if (_sessionView() != null) return;
    _bottomSnappedSid = '';
    unawaited(widget.controller.openSession(_sid));
  }

  /// 会话级角色名：会话列表里记录的 `SessionMeta.activeRolePackName`（没有 = null）。
  ///
  /// 为什么不拿轮上的 meta 当会话角色：快照裁剪只留尾部 N 条，长轮重开时 meta 早已被裁掉。
  String? _recordedRole() {
    for (final SessionSummary item in widget.controller.sessions) {
      if (item.sessionId == _sid) return item.activeRolePackName;
    }
    return null;
  }

  /// 最近一轮的身份角色（从后往前找第一个带 meta 的轮；都没有 = null）。
  String? _latestRoundRole(SessionView view) {
    for (final Map<String, Object?> round in view.rounds.reversed) {
      final String? role = _roundIdentity(round).role;
      if (role != null) return role;
    }
    return null;
  }

  /// 构建一轮对话（工作会话与宝共用同一组件，形态由 [RoundForm] 分叉）。
  ///
  /// 抽成方法的原因：宝会话的时间线要在轮之间插派活卡，`itemBuilder` 仍按「轮下标」
  /// 复用同一份构造；复制一份 RoundCard 会让形态 / 附件 / 改动清单判据长出第二处。
  ///
  /// @param view         当前会话视图（唯一数据源）
  /// @param index        `view.rounds` 里的轮下标
  /// @param recordedRole 会话级角色（本轮 meta 被裁剪时的兜底）
  Widget _buildRoundCard(SessionView view, int index, String? recordedRole) {
    final Map<String, Object?> round = view.rounds[index];
    final Object? roundId = round['id'];
    // 只有派活卡点进来的目标轮挂 GlobalKey：每轮都挂会让 key 频繁换主、丢失元素复用。
    final bool focused =
        _focusRoundId != null && roundId is String && roundId == _focusRoundId;
    return RoundCard(
      key: focused ? _focusKey : null,
      round: round,
      // 本轮 meta 缺失（快照裁剪只留尾部）时用会话级角色兜底
      sessionRole: recordedRole,
      // 形态分叉唯一判据：宿主下发的宝会话指针（手机零推断、不靠标题猜）。
      // 用当前 _sid 而非 widget.sid：草稿页首条发送后会换成真实 sid。
      form: _sid == widget.controller.assistantSid
          ? RoundForm.assistant
          : RoundForm.self,
      // 已发图的本地留影（显示投影；宿主 ImageRef 仍是唯一真值）
      imageCache: widget.controller.sentImages,
      // 历史 / PC 图按需从宿主取字节（blob 通道）
      imageLoader: (String ref, String? mime) =>
          widget.controller.loadAttachmentBytes(ref: ref, mime: mime),
      // 引用快照出口：助手「引用此回答」与用户「引用此气泡」共用同一单槽。
      // 两个按钮都只在宝形态出现（判据在卡片内按 form 收敛），这里不重复分叉。
      onQuoteAssistant: _setQuote,
      onQuoteUser: _setQuote,
      // 改动清单点击 → 现有文件预览页；root 0 = 主根（与宿主 tracker 同源）
      onOpenChangedFile: (String path) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                FileViewPage(api: widget.controller, root: 0, path: path),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final SessionView? view = _sessionView();
    final bool connected =
        widget.controller.status == BridgeConnectionStatus.connected;
    final ColorScheme colors = Theme.of(context).colorScheme;
    // 派活卡只在宝会话页渲染：判据与「宝任务」入口同一事实（宿主下发的 assistantSid），
    // 普通工作会话没有派发语义，不能把宝的派发卡画进别人的流里。
    final bool isAssistantSession =
        !_isDraft &&
        widget.controller.assistantSid != null &&
        _sid == widget.controller.assistantSid;
    final List<DispatchTimelineItem>? dispatchTimeline =
        (view != null && isAssistantSession)
        ? buildDispatchTimeline(
            rounds: view.rounds,
            dispatchedSessions: widget.controller.dispatchedSessions,
            runningIds: widget.controller.runningSessionIds,
            titleFor: widget.controller.dispatchedTitleFor,
          )
        : null;
    // 会话级角色：先看最近一轮的身份（PC 中途切换角色后最新），再看会话元数据记录。
    // 两处都没有就不显示——不编一个 'AI' 占位冒充当前角色。
    // 草稿页还没有任何会话事实，只能显示**用户刚选的角色**（这是输入，不是对 PC 落成值的断言）。
    final String? recordedRole = _recordedRole();
    final String? currentRole = _isDraft
        ? widget.draftRole
        : ((view == null ? null : _latestRoundRole(view)) ?? recordedRole);
    return Scaffold(
      appBar: AppBar(
        // 有角色名时加高一行放副标题（两行标题在默认 56 高里会被裁）
        toolbarHeight: currentRole == null ? null : 64,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (currentRole != null)
              Text(
                currentRole,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
          ],
        ),
        actions: <Widget>[
          // 宝任务入口只在「本页就是宝会话」时出现：别的会话没有宝的派发语义。
          // 判据用当前 _sid（草稿页建会话后会更新）与宿主下发的 assistantSid 同一事实。
          if (widget.controller.assistantSid != null &&
              _sid == widget.controller.assistantSid)
            IconButton(
              onPressed: _openAssistantTasks,
              // 列表图标表达「查看派发出去的任务清单」，比勾选图标更贴切；
              // tooltip 同时充当语义标签（读屏朗读「宝任务」）。
              icon: const Icon(Icons.list_alt),
              tooltip: '宝任务',
            ),
        ],
      ),
      body: Column(
        children: <Widget>[
          // 草稿页还没有相位可报；建会话后视图存在，相位条恢复
          if (!_isDraft) _PhaseBar(view: view, onResume: _resume),
          if (view?.attention.isNotEmpty ?? false)
            ...view!.attention.map(
              (ConfirmAttentionFrame item) => _AttentionCard(
                attention: item,
                onApprove: () =>
                    widget.controller.answerConfirm(item.requestId, true),
                onReject: () =>
                    widget.controller.answerConfirm(item.requestId, false),
              ),
            ),
          Expanded(
            // Stack 而非在 Column 里多插一行：按钮浮在列表上、紧贴输入区上沿，
            // 不占列表高度（插一行会把消息区压短，且按钮消失时页面会跳动）。
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: _isDraft && view == null
                      // 草稿页不是「加载中」：宿主上还没有这个会话，转圈会误导成正在打开
                      ? _DraftHint(role: widget.draftRole)
                      : view == null
                      ? const Center(child: CircularProgressIndicator())
                      : ListView.builder(
                          // 稳定定位 key：正文里的 MarkdownBody 也可能自带 Scrollable，
                          // 组件测试按类型找会命中多个；此处给会话消息流一个唯一锚。
                          key: const ValueKey<String>('session-rounds-scroll'),
                          controller: _scroll,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          // 宝会话用「轮 + 派活卡」的扁平时间线；普通会话仍是纯轮次列表。
                          itemCount:
                              dispatchTimeline?.length ?? view.rounds.length,
                          itemBuilder: (BuildContext context, int index) {
                            final List<DispatchTimelineItem>? timeline =
                                dispatchTimeline;
                            if (timeline == null) {
                              return _buildRoundCard(view, index, recordedRole);
                            }
                            final DispatchTimelineItem item = timeline[index];
                            if (item is DispatchCardItem) {
                              return DispatchSessionCard(
                                key: ValueKey<String>(
                                  'dispatch-card-${item.card.identity}',
                                ),
                                card: item.card,
                                onTap: () => _openDispatched(item.card),
                              );
                            }
                            return _buildRoundCard(
                              view,
                              (item as DispatchRoundItem).roundIndex,
                              recordedRole,
                            );
                          },
                        ),
                ),
                // 一键到底：只在离底超过阈值时显形（在底部时是死键，不显示）。
                // 两种形态共用——这是「滚动位置」不是「会话形态」的职责，不分叉。
                if (_awayFromBottom)
                  Positioned(
                    right: 12,
                    bottom: 8,
                    child: FloatingActionButton.small(
                      heroTag: null, // 匿名 hero，避免多实例共享页面时 hero 冲突
                      onPressed: () => _scrollToBottom(),
                      tooltip: '拉到底部',
                      child: const Icon(Icons.keyboard_arrow_down),
                    ),
                  ),
              ],
            ),
          ),
          // 提问卡贴着输入区：顶部固定会挤压正文阅读区，且离「动手的地方」更远
          if (view?.questions.isNotEmpty ?? false)
            QuestionCard(
              // 刻意不给 key：题目集合变化由组件自己的 didUpdateWidget 判定。
              // 这里再挂一个按 slot 序列的 key，同一判据就有两处 —— 且 key 一变元素即换，
              // 组件内那条判据在生产路径上永远走不到（只有测试能走到 = 假绿）
              questions: view!.questions,
              onSubmit: (List<String> answers) {
                // 失败原因由控制器写入 view.error（页面已有红条），此处不重复提示
                unawaited(widget.controller.answerQuestion(answers));
              },
            ),
          if (view?.error != null)
            Container(
              width: double.infinity,
              color: colors.errorContainer,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                view!.error!,
                style: TextStyle(color: colors.onErrorContainer),
              ),
            ),
          // 待发送队列贴着输入栏上沿：它是「下一条要发的东西」，离动手处最近。
          // 空队列整条不渲染（`_QueuedInputBar` 自带早退，不显示「0 条」空壳）。
          if (view != null)
            _QueuedInputBar(
              items: view.queuedInputs,
              // 只发帧，不做本地删除：真源是服务端的队列回推（见组件注释判据②）
              onRemove: (int index) =>
                  unawaited(widget.controller.removeQueuedInput(index)),
              onClear: () => unawaited(widget.controller.clearQueuedInputs()),
            ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _input,
            builder:
                (BuildContext context, TextEditingValue value, Widget? child) {
                  final bool hasText = value.text.trim().isNotEmpty;
                  final bool composerEnabled = _canSend(connected, view);
                  final bool interjecting = view?.canInterject ?? false;
                  // 可补充到当前轮时：有文本 = 插话发送；空文本 = 工作会话停止。
                  // 审批相位本就不显示停止键（见 isStoppablePhase），空文本保留发送位并禁用。
                  // 宝会话没有停止键（宿主 assistant 形态只有发送语义），同样保留禁用发送位。
                  final bool showStop =
                      !isAssistantSession &&
                      isStoppablePhase(view?.phase) &&
                      !(interjecting && hasText);
                  return _InputBar(
                    controller: _input,
                    // 输入框在插话态不再整体禁用；「能不能发」由 sendEnabled 单独判
                    enabled: composerEnabled,
                    sendEnabled: composerEnabled && (!interjecting || hasText),
                    hint: _inputHint(view, connected),
                    onSend: _send,
                    canStop: showStop,
                    stopping: _stopping,
                    onStop: _stop,
                    // 插话只承载文本：该态不给附件入口，避免图片被静默留下
                    onPick: composerEnabled && !interjecting ? _onPick : null,
                    pendingImages: _pendingImages,
                    quotedText: _quoteText,
                    onRemoveQuote: _clearQuote,
                    onRemoveImage: (int index) {
                      setState(
                        () => _pendingImages = <ImageProposal>[
                          ..._pendingImages.sublist(0, index),
                          ..._pendingImages.sublist(index + 1),
                        ],
                      );
                    },
                  );
                },
          ),
        ],
      ),
    );
  }

  /// 输入框提示：把「为什么现在不能发」写在框里，而不是默默禁用。
  String _inputHint(SessionView? view, bool connected) {
    if (!connected) return '未连接 PC';
    if (_creating) return '正在创建会话…';
    if (_isDraft) return '发送第一条消息后，才会在 PC 上创建会话';
    if (view == null) return '正在载入会话…';
    if (view.hasQuestions) return '等待回答：请先处理上方提问';
    if (view.isConfirmPending) return '等待审批：可发送补充，审批后随本轮处理';
    if (view.isRunning) return '生成中：发送即补充到本轮';
    return '输入提示词，发送后由 PC 执行';
  }
}

/// 草稿页空白态：说明「还没建会话、发送后才建」，并复述选定的角色。
class _DraftHint extends StatelessWidget {
  /// 构造草稿空白态。
  const _DraftHint({required this.role});

  /// 草稿页选定的角色包名（null = 不指定）。
  final String? role;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.edit_note_outlined, size: 48, color: colors.outline),
            const SizedBox(height: 12),
            Text('新对话', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              role == null
                  ? '还没有创建会话：发送第一条消息后才会在 PC 上创建。'
                  : '角色：$role\n发送第一条消息后才会在 PC 上创建会话。',
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.outline),
            ),
          ],
        ),
      ),
    );
  }
}

/// 相位条（如实展示 PC 端这一轮的运行状态）。
class _PhaseBar extends StatelessWidget {
  /// 构造相位条。
  const _PhaseBar({required this.view, required this.onResume});

  /// 当前会话视图（null = 尚未载入）。
  final SessionView? view;

  /// 点「继续」：把 `cmd.kind:'resume'` 交给宿主（成败由相位帧与 `error` 说话）。
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final String phase = view?.phase ?? 'loading';
    // 暂停必须先于相位词表判定：宿主下发的 `TurnState` 只把暂停折成
    // `waiting`（真因在 `state.reason === 'pause'`），只看相位会把「已暂停」显示成
    // 「等待输入」，用户既不知道它停着、也找不到继续的出口。
    final bool paused = view?.paused ?? false;
    final bool pausePending = view?.pausePending ?? false;
    // ⚠️ 相位有两套词表，本字段会同时收到二者，映射必须全覆盖（2026-11-28 排雷）：
    //   · 快照帧 / 状态增量的 `state.phase`（内核 TurnState）：idle / running /
    //     waiting / settled（`waiting` 的真因在 `state.reason`）
    //   · 宿主 `remotePhaseOf` 折算值：waiting-ask / waiting-pause / confirm-pending
    //     （只在命令裁决与列表用，生产帧里到不了这里；留着仅为兼容旧样本）
    // 只照其中一套写，另一套会落到 default 显示「载入中」——暂停时看起来像卡死。
    final (String label, Color color) = paused
        ? ('已暂停', Colors.orange)
        : pausePending
        ? ('正在暂停…', Colors.orange)
        : switch (phase) {
            'running' => ('生成中', Colors.blue),
            'waiting' => ('等待输入', Colors.orange),
            'waiting-ask' => ('等你回答', Colors.orange),
            'waiting-pause' => ('已暂停', Colors.orange),
            'settled' => ('已收场', Colors.green),
            'confirm-pending' => ('待审批', Colors.deepOrange),
            'idle' => ('空闲', Colors.grey),
            _ => ('载入中', Colors.grey),
          };
    return Container(
      width: double.infinity,
      // 状态条只做「一条细提示」，不抢正文注意力：低高度 + 小圆点 + 小字号
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      color: color.withValues(alpha: 0.10),
      child: Row(
        children: <Widget>[
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          // 继续只认「真挂起」：暂停申请在途时点它必然撞 already_resumed，
          // 给一个按不动的按钮比不给更糟（见 `SessionView.canResume`）。
          if (paused) ...<Widget>[
            const Spacer(),
            TextButton(
              onPressed: onResume,
              style: TextButton.styleFrom(
                foregroundColor: color,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('继续', style: TextStyle(fontSize: 12)),
            ),
          ],
        ],
      ),
    );
  }
}

/// 待发送队列条（宿主排队区的手机镜像，紧贴输入栏）。
///
/// 判据来自台账 `REMOTE-QUEUE-UI-1`：
///  ① **位置即下标**：条目不重排、不排序，`index` 直接是列表下标——与上行
///     `remove_queued_input` 的 `index` 同一序（拿 `id` 当地址在旧快照上必然错位）；
///  ② 撤回 / 清空**成功后以服务端回推为准**：本组件不做乐观删除，点完按钮界面不变，
///     等 `delta.p.kind:'queue'`（或快照）覆盖——否则 `stale_phase` 时会出现
///     「UI 已删、快照又冒出来」；
///  ③ 空队列整条不渲染（不显示「0 条」的空壳）。
class _QueuedInputBar extends StatelessWidget {
  /// 构造排队条。
  const _QueuedInputBar({
    required this.items,
    required this.onRemove,
    required this.onClear,
  });

  /// 当前队列（顺序即撤回下标序）。
  final List<QueuedInputItem> items;

  /// 撤回第 [index] 条（0-based）。
  final void Function(int index) onRemove;

  /// 清空整个队列。
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey<String>('session-queued-input-bar'),
      width: double.infinity,
      color: colors.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '待发送 ${items.length} 条',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey<String>('session-queue-clear'),
                onPressed: onClear,
                child: const Text('清空'),
              ),
            ],
          ),
          for (int index = 0; index < items.length; index += 1)
            Row(
              key: ValueKey<String>('session-queue-item-$index'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      items[index].text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
                IconButton(
                  key: ValueKey<String>('session-queue-remove-$index'),
                  onPressed: () => onRemove(index),
                  iconSize: 18,
                  tooltip: '撤回这条',
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// 审批卡（批准 / 拒绝直接回执宿主）。
class _AttentionCard extends StatelessWidget {
  /// 构造审批卡。
  const _AttentionCard({
    required this.attention,
    required this.onApprove,
    required this.onReject,
  });

  /// 提醒帧（含应答所需的 requestId）。
  final ConfirmAttentionFrame attention;

  /// 批准。
  final VoidCallback onApprove;

  /// 拒绝。
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      color: colors.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('PC 上有待批准的操作', style: Theme.of(context).textTheme.titleSmall),
            if (attention.label != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                attention.label!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton(onPressed: onReject, child: const Text('拒绝')),
                const SizedBox(width: 8),
                FilledButton(onPressed: onApprove, child: const Text('批准')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 提问卡（`ask_user`）：逐题给选项 / 自由输入，统一提交。
///
/// 为什么统一提交而不是逐题即时发送：宿主 `answer` 一次收**整组** `answers`
/// （按位次对应提问顺序），逐题发会在第一题就把后几题答成空串。
class QuestionCard extends StatefulWidget {
  /// 构造提问卡。
  const QuestionCard({
    super.key,
    required this.questions,
    required this.onSubmit,
  });

  /// 待答提问（顺序即答案位次）。
  final List<PendingQuestion> questions;

  /// 提交回调（`answers` 与 [questions] 一一对应）。
  final ValueChanged<List<String>> onSubmit;

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<QuestionCard> {
  /// 每题的自由输入框（与 `questions` 同序）。
  late List<TextEditingController> _custom;

  /// 每题当前选中的选项（空串 = 未选）。
  late List<String> _selected;

  /// 题目区滚动控制器：换一组提问时回到顶部。
  ///
  /// 没有它，元素会被复用、沿用上一次的滚动偏移——用户答完第一批、第二批题目到达时
  /// 直接落在中间某题，看不到第一题（误以为题目没换）。
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // 首次构建必须直接建控制器：不能走 _reset（它先遍历 _custom 做 dispose，
    // 而 late 字段此刻尚未初始化 ⇒ LateInitializationError，整棵子树构建失败）
    _custom = widget.questions
        .map((PendingQuestion _) => TextEditingController())
        .toList(growable: false);
    _selected = List<String>.filled(widget.questions.length, '');
  }

  @override
  void didUpdateWidget(covariant QuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 题目集合变化（slot 序列不同）才重建作答状态；序列相同保留用户已填内容
    final String before = oldWidget.questions
        .map((PendingQuestion item) => item.slot)
        .join('|');
    final String after = widget.questions
        .map((PendingQuestion item) => item.slot)
        .join('|');
    if (before != after) _reset();
  }

  /// 按当前题目数量重建作答状态（只允许在 `_custom` 已初始化后调用）。
  void _reset() {
    for (final TextEditingController controller in _custom) {
      controller.dispose();
    }
    _custom = widget.questions
        .map((PendingQuestion _) => TextEditingController())
        .toList(growable: false);
    _selected = List<String>.filled(widget.questions.length, '');
    // 新一组提问从第一题看起（元素复用会带着上一次的滚动偏移）
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    for (final TextEditingController controller in _custom) {
      controller.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  /// 本题是否提供自由输入口（ASK-ALLOWCUSTOM-ALIGN-1）。
  ///
  /// 真源 = `ask_user` 工具声明：`allowCustom` 默认 false ⇒ 有选项时只接受点选；
  /// `options` 为空时天然只能自由输入。PC 端同一判据（askDockView 的 acceptsCustom，
  /// 非自由输入题把输入框锁成只读 + maxLength 0），两端必须一致。
  bool _allowsFreeText(int index) {
    final PendingQuestion q = widget.questions[index];
    return q.options.isEmpty || q.allowCustom;
  }

  /// 收集答案：允许自由输入的题自定义输入优先、否则用所选选项；只接受点选的题只认选项。
  List<String> _collect() {
    return List<String>.generate(widget.questions.length, (int index) {
      if (!_allowsFreeText(index)) return _selected[index];
      final String custom = _custom[index].text.trim();
      return custom.isNotEmpty ? custom : _selected[index];
    });
  }

  /// 是否每题都已有答案（空答案会让内核收到空串，故前置拦截）。
  bool get _complete => !_collect().any((String answer) => answer.isEmpty);

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    // 多题时卡片会超过半个屏幕：限制最大高度并让题目区内部滚动，
    // 「提交回答」固定在卡片底部——否则按钮被挤出屏幕，用户根本无法提交
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.5,
      ),
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        color: colors.tertiaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('PC 端在等你回答', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              // 题目区限高（约屏幕 1/3）+ 内部滚动：多题时不会把卡片撑爆，
              // 也不会把「提交回答」挤出屏幕（外层卡片另有 50% 上限兜底）
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.26,
                ),
                child: SingleChildScrollView(
                  controller: _scroll,
                  // 稳定定位 key：题目区子树里还有 8 个 TextField 各自的 Scrollable，
                  // 测试若按类型全局找会命中多个（Bad state: Too many elements）
                  key: const ValueKey<String>('question-scroll'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      for (
                        int index = 0;
                        index < widget.questions.length;
                        index++
                      ) ...<Widget>[
                        Text(widget.questions[index].question),
                        if (widget.questions[index].options.isNotEmpty)
                          Wrap(
                            spacing: 8,
                            children: <Widget>[
                              for (final String option
                                  in widget.questions[index].options)
                                ChoiceChip(
                                  label: Text(option),
                                  selected: _selected[index] == option,
                                  onSelected: (bool picked) => setState(() {
                                    _selected[index] = picked ? option : '';
                                    if (picked) _custom[index].clear();
                                  }),
                                ),
                            ],
                          ),
                        // 自由输入口：无选项时天然自由输入；有选项时看 allowCustom
                        // （默认 false ⇒ 只接受点选）。旧注释「与 PC 端同口径，选项之外总能
                        // 直接作答」是假事实——PC 端恰恰是锁住输入框的，见 _allowsFreeText。
                        if (_allowsFreeText(index))
                          TextField(
                            controller: _custom[index],
                            decoration: const InputDecoration(
                              hintText: '输入回答',
                            ),
                            onChanged: (String _) => setState(() {}),
                          )
                        else
                          // 只接受点选：不给输入框，也不假装能自填。
                          // 措辞是引导（该做什么）而非限制，与 PC 端占位同一口吻（ASK-PLACEHOLDER-TONE-1）
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              '点选上方选项即可作答',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        if (index != widget.questions.length - 1)
                          const Divider(),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _complete
                      ? () => widget.onSubmit(_collect())
                      : null,
                  child: const Text('提交回答'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 从一轮的 `processEvents` 读本轮身份（`meta` 首条）：角色 / 模型显示名。
///
/// 读不到就返回两个 null（不猜、不拿会话角色冒充本轮）——快照裁剪只留尾部 N 条，
/// 长轮重开时 meta 已被裁掉，调用方用会话级角色兜底。
({String? role, String? llm}) _roundIdentity(Object? round) {
  const ({String? role, String? llm}) none = (role: null, llm: null);
  if (round is! Map<String, Object?>) return none;
  final Object? events = round['processEvents'];
  if (events is! List<Object?>) return none;
  for (final Object? event in events) {
    if (event is! Map<String, Object?> || event['type'] != 'meta') continue;
    final Object? payload = event['payload'];
    if (payload is! Map<String, Object?>) return none;
    final Object? role = payload['role'];
    final Object? llm = payload['llm'];
    return (
      role: role is String && role.isNotEmpty ? role : null,
      llm: llm is String && llm.isNotEmpty ? llm : null,
    );
  }
  return none;
}

/// 轮次底栏时间：ISO 8601 起点 ts → 本地时区 `HH:MM`（与 PC `fmtTime` 同口径）。
///
/// 真源对齐：PC 端 `roundFooterView` 取 `lastUserTs`（本轮用户输入 ts）→ `dataset.ts` →
/// `fmtTime`；宿主的 `toRoundView` 把同一事实写成 `createdAt = userMessage.timestamp`。
/// 所以这里读 `round['createdAt']`，不拿 `completedAt`（生成中是 undefined）也不拿手机当前时间
/// （那是「看到的时刻」，不是「提问的时刻」）。空串 / 非法格式返回 null = 底栏不显示该行。
String? _clockTime(Object? raw) {
  if (raw is! String) return null;
  final DateTime? at = DateTime.tryParse(raw)?.toLocal();
  if (at == null) return null;
  return '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
}

/// 整链复制文本：本轮用户提问 + 本轮全部回答正文（含暂停-续跑的前序段），空行分隔。
///
/// 对齐 PC `roundFooterView.ts` 的 `roundChainText`：复制的是**本轮**问答的原始
/// Markdown，不是整个会话所有轮次（那是另一个动作，PC 没有）。各段 trim 后过滤空段，
/// 与宿主「空段不进链」口径一致；全空返回空串（不往剪贴板塞空白）。
String _roundChainText(String userText, List<String> assistantSegments) {
  final List<String> parts = <String>[
    if (userText.trim().isNotEmpty) userText.trim(),
    for (final String segment in assistantSegments)
      if (segment.trim().isNotEmpty) segment.trim(),
  ];
  return parts.join('\n\n');
}

/// 引用胶囊摘要的可见字符上限（与插件端 `quoteDraft.SUMMARY_MAX` 同值）。
///
/// 摘要只负责「认得出是哪条」；全文仍在 tooltip / 快照里，截断不丢内容。
const int _QUOTE_SUMMARY_MAX = 24;

/// 引用快照摘要：首行 trim，超限截断加省略号。
///
/// 多行引用时首行往往不是语义主体，所以摘要只是**可见性**投影，绝不回写快照。
String _quoteSummary(String text) {
  final String firstLine = text.trim().split(RegExp(r'\r?\n')).first;
  return firstLine.length > _QUOTE_SUMMARY_MAX
      ? '${firstLine.substring(0, _QUOTE_SUMMARY_MAX)}…'
      : firstLine;
}

/// 把引用快照与用户输入拼成最终发送文本（与 PC `quoteDraft.consumeFor` 同口径）。
///
/// 引用块**每行**都加 `> `：Markdown blockquote 要求逐行前缀，只给首行加会让
/// 第二行起掉出引用块混进正文。块与原文之间空一行；引用为空 ⇒ 原样返回；
/// 原文为空 ⇒ 只发引用块（不补多余空行）。纯函数，UI 与测试共用同一实现。
String composeQuotedMessage(String quotedText, String userText) {
  final String quote = quotedText.trim();
  if (quote.isEmpty) return userText;
  final String block = quote
      .replaceAll('\r\n', '\n')
      .split('\n')
      .map((String line) => '> $line')
      .join('\n');
  if (userText.trim().isEmpty) return block;
  return '$block\n\n$userText';
}

/// 宝内部种子的发送者名（与宿主 `shared/constants.ts` 的 `INTERNAL_SEED_SENDER` **逐字同值**）。
///
/// 为什么必须镜像而不是自造标记：宿主已用这一个判据让「实时回声」与「历史重放」两路同时
/// 跳过该 user 气泡（2026-11-18 / 11-20 真机实锤：内部唤醒指令被画成用户输入）。手机是
/// 第三个消费面，若另立字段或另写字面量，就会在某一侧漏掉而同屏出现「不是用户输入的用户气泡」。
/// 真正的用户托管输入 `name` 是 `memora宝`（`HOSTED_SENDER_NAME`），与本值不同，不会误伤。
const String _INTERNAL_SEED_SENDER = '__internal_settlement_seed__';

/// 这条 user 输入是否为宝内部种子（判据 = `RoundMessage.name`，与宿主 `isInternalSeedSender` 同口径）。
bool _isInternalSeed(Object? message) {
  if (message is! Map<String, Object?>) return false;
  return message['name'] == _INTERNAL_SEED_SENDER;
}

/// 读前序回答段（`round.assistantLog`）：只取有正文的段，坏条目跳过。
List<String> _assistantSegments(Object? raw) {
  if (raw is! List<Object?>) return const <String>[];
  final List<String> out = <String>[];
  for (final Object? item in raw) {
    if (item is! Map<String, Object?>) continue;
    final Object? content = item['content'];
    if (content is String && content.trim().isNotEmpty) out.add(content);
  }
  return out;
}

/// 读宿主裁剪计数（`round.truncated` 是对象，不是布尔）。
///
/// 宿主 `trimRound` 只在真发生裁剪时带该字段：`{ processEvents, assistantLog }`。
/// 缺省 / 非对象 / 两个计数都为 0 ⇒ null（不显示提示）。
({int processEvents, int assistantLog})? _truncatedCounts(Object? raw) {
  if (raw is! Map<String, Object?>) return null;
  final Object? events = raw['processEvents'];
  final Object? log = raw['assistantLog'];
  final int droppedEvents = events is int && events > 0 ? events : 0;
  final int droppedLog = log is int && log > 0 ? log : 0;
  if (droppedEvents == 0 && droppedLog == 0) return null;
  return (processEvents: droppedEvents, assistantLog: droppedLog);
}

/// 本轮正文是否被模型输出预算截断。
///
/// 唯一判据 = 内核落盘证据 `evidence` 中的 `output_truncated`（宿主
/// `replyTruncation.isTruncatedReply` 同口径）。不能按正文长短猜测：短回答也可能
/// 是正常结束，且截断轮仍以 `complete` 收场，只看 `status` 会把半截汇报当成完整交付。
/// 旧轮 / 缺字段 = 未标记，保持原渲染，不反推成「当时没有截断」。
bool hasOutputTruncatedEvidence(Object? rawEvidence) {
  if (rawEvidence is! List<Object?>) return false;
  for (final Object? item in rawEvidence) {
    if (item is Map<String, Object?> && item['type'] == 'output_truncated') {
      return true;
    }
  }
  return false;
}

/// 本轮「没交付出去」的原因与一句人话（讲给用户，不讲给模型）。
///
/// 唯一判据 = 内核落盘证据 `evidence` 中的 `delivery_failed`，原因取 `payload.reason`
/// 四值（`empty-response` / `dropped-tool-calls` / `request-failed` /
/// `stream-interrupted`，字面量真源在内核 `DeliveryFailureReason`）。为什么必须按证据读、
/// 不能按 `status` 判：交付失败轮的收场与「用户主动停」在 status 面完全同态（都是
/// `interrupted`），盘面上只有这条证据能把两件事分开。
///
/// 未识别的 reason（旧宿主 / 未来新增因）回落到通用句而不是不显示——「这轮没交付」这个
/// 事实本身仍然成立，只是归因未知；空数组 / 非数组 / 缺字段一律 null（旧轮保持原渲染，
/// 不反推成「当时交付成功了」）。
({String reason, String text})? deliveryFailureNotice(Object? rawEvidence) {
  if (rawEvidence is! List<Object?>) return null;
  for (final Object? item in rawEvidence) {
    if (item is! Map<String, Object?> || item['type'] != 'delivery_failed') {
      continue;
    }
    final Object? payload = item['payload'];
    final Object? reason = payload is Map<String, Object?>
        ? payload['reason']
        : null;
    final String key = reason is String && reason.isNotEmpty ? reason : '';
    final String text = switch (key) {
      'empty-response' => '这一轮模型没返回任何内容，等于没交付。重试一次通常就好。',
      'dropped-tool-calls' => '这一轮模型只发了工具调用就断了，没有结论产出。重试；反复出现要查工具是否可读。',
      'request-failed' => '请求没送到上游或被拒，这一轮没有产出。多为网络或额度问题，稍后重试。',
      'stream-interrupted' => '输出中途断了，这一轮没交付完整内容。重试可重新生成。',
      _ => '这一轮没有交付结果（原因未标记）。重试一次；反复出现请到 PC 端看诊断。',
    };
    return (reason: key.isEmpty ? 'unknown' : key, text: text);
  }
  return null;
}

/// 本轮「步数撞顶」的一句人话（讲给用户，不讲给模型）。
///
/// 唯一判据 = 内核落盘证据 `evidence` 中的 `step_limit_reached`（payload 带
/// `iteration` / `limit`，字面量真源在内核 `RoundEvidence`；快照裁剪只裁三键，
/// 证据原样透传到手机）。为什么单独一条：撞顶轮仍以 `complete` 收场
/// （incomplete 与 failed 互斥），它与 `output_truncated` 是两个因、同一
/// 「交出了半截」档——但步数上限的语义是「模型还想继续、被步数闸掐断」，
/// 说成截断或失败都不准，文案必须明说「不是出错」。
///
/// payload 缺数字（旧轮 / 坏载荷）回落通用句：撞顶事实本身仍成立，只丢数字；
/// 空数组 / 非数组 / 缺字段一律 null（旧轮保持原渲染，不反推成「当时没撞顶」）。
String? stepLimitNotice(Object? rawEvidence) {
  if (rawEvidence is! List<Object?>) return null;
  for (final Object? item in rawEvidence) {
    if (item is! Map<String, Object?> || item['type'] != 'step_limit_reached') {
      continue;
    }
    final Object? payload = item['payload'];
    final Object? limit = payload is Map<String, Object?> ? payload['limit'] : null;
    if (limit is int && limit > 0) {
      return '这一轮已跑满 $limit 步（思考与工具的往返），模型还想继续但被步数上限停下，'
          '本轮只交付到这里——不是出错。想继续可在 PC 端调大步数预算后重试。';
    }
    return '这一轮因步数达到上限而停下，内容没讲完——不是出错。'
        '想继续可在 PC 端调大步数预算后重试。';
  }
  return null;
}

/// 截断提示文案：说清「没显示多少」，不冒充看到了全部。
String _truncatedText(({int processEvents, int assistantLog}) counts) {
  final List<String> parts = <String>[
    if (counts.processEvents > 0) '更早的 ${counts.processEvents} 条过程',
    if (counts.assistantLog > 0) '${counts.assistantLog} 段前序回答',
  ];
  return '（这一轮内容过长，手机端未显示 ${parts.join('与')}）';
}

/// 轮卡片形态（与 PC `body[data-form]` 同构：**一套组件两种形态**，不复制两份渲染代码）。
///
/// - [self]：工作会话。身份行 + 过程时间线 + 正文全宽平铺；工程操作面完整。
/// - [assistant]：memora 宝。微信心智——过程轨迹整段隐藏、每轮身份行隐藏
///   （PC 唯例外「主动开口」标记不下发到手机，故手机一律隐藏）、正文走灰底圆角卡片。
///   底栏复制整链保留（PC 助手形态也有，只是 hover 才显；手机无 hover 恒显）。
enum RoundForm { self, assistant }

/// 一轮对话卡片（用户消息 + 身份行 + 过程时间线 + 助手正文；裁剪时如实标注）。
///
/// 为什么公开而不是私有：渲染顺序是本轮真机回归的焦点（「思考」曾跑到身份行上面），
/// 需要组件级测试直接 lock 顺序，走整页 pump 会被 `initState` 的视图重置打断。
class RoundCard extends StatelessWidget {
  /// 构造轮卡片。
  const RoundCard({
    super.key,
    required this.round,
    required this.sessionRole,
    this.form = RoundForm.self,
    this.onOpenChangedFile,
    this.imageCache,
    this.imageLoader,
    this.onQuoteAssistant,
    this.onQuoteUser,
  });

  /// 宿主裁剪后的轮对象（`id` / `userMessage` / `assistantMessage` / `status` / `truncated`）。
  final Map<String, Object?> round;

  /// 会话级角色名（本轮 meta 被裁剪掉时兜底；null = 不知道该说谁）。
  final String? sessionRole;

  /// 形态：工作会话（self，默认）/ memora 宝（assistant）。分叉信号来自宿主的 assistantSid。
  final RoundForm form;

  /// 点击本轮改动文件时的回调（父层负责导航到文件预览；null = 行不可点）。
  ///
  /// 组件只上报路径，不直接依赖 FilesApi / Navigator——展示与导航解耦，
  /// 测试可注入假回调，页面层换导航实现不牵动卡片。
  final ValueChanged<String>? onOpenChangedFile;

  /// 已发图片的本地留影（null = 只渲染文字卡；测试可注入假缓存）。
  ///
  /// 只用于**显示**：快照里的 `attachments[].sha256` 是查表键，
  /// 宿主落盘的 `ImageRef` 仍是唯一真值，本字段不参与任何判定。
  final SentImageCache? imageCache;

  /// 历史 / PC 图按需取字节（blob 通道；null = 只显示文字卡，测试可注入假实现）。
  ///
  /// 与 [imageCache] 分工：缓存命中的图直接显示；miss 时才调本回调从宿主取，
  /// 取回后写回 [imageCache]，后续同一张图不再请求。
  final Future<Uint8List> Function(String ref, String? mime)? imageLoader;

  /// 「引用此回答」回调（拿到本轮全部助手正文；null = 不建该按钮）。
  ///
  /// 仅宝形态（[RoundForm.assistant]）渲染该按钮：工作会话是工程操作面，
  /// 不挂「引用回答」；判据仍是 [form]，调用方传 null 只是一道冗余保险。
  /// 回调只上报文本快照，状态（单槽 / 覆盖 / 清空）由页面持有。
  final ValueChanged<String>? onQuoteAssistant;

  /// 「引用此气泡」回调（拿到该条用户原文；null = 不建该按钮）。
  ///
  /// 仅宝形态（[RoundForm.assistant]）渲染该按钮：工作会话是工程操作面，
  /// 不挂引用气泡；判据仍是 [form]，调用方传 null 只是一道冗余保险。
  /// 与 [onQuoteAssistant] 共用同一份快照出口：谁引用都只上报文本，
  /// 「怎么存、怎么拼、何时清」全在页面单点，卡片不持引用状态。
  final ValueChanged<String>? onQuoteUser;

  /// 读取消息正文（字段缺失按空串；不猜结构）。
  String _contentOf(Object? message) {
    if (message is! Map<String, Object?>) return '';
    final Object? content = message['content'];
    return content is String ? content : '';
  }

  /// 把用户消息的附件投影成缩略图或诚实文字卡。
  ///
  /// 只按 `sha256` 命中本地留影：位次 / 状态都不参与（宿主会拒收坏图，位次会错位）。
  /// 未命中且有 [imageLoader] 时，由 [_AttachmentImage] 按需向宿主取字节（历史 / PC 图）；
  /// 取不到 / 无 loader 时显示文字卡——不造空 src、不显示破图。
  List<Widget> _imagePreviews(Object? message, ColorScheme colors) {
    if (message is! Map<String, Object?>) return const <Widget>[];
    final Object? raw = message['attachments'];
    if (raw is! List<Object?>) return const <Widget>[];
    final List<Widget> out = <Widget>[];
    for (final Object? item in raw) {
      if (item is! Map<String, Object?>) continue;
      final Object? value = item['sha256'];
      if (value is! String || value.isEmpty) continue;
      final Object? nameValue = item['name'];
      final String name = nameValue is String && nameValue.isNotEmpty
          ? nameValue
          : '图片';
      final Object? mimeValue = item['mime'];
      final String? mime = mimeValue is String && mimeValue.isNotEmpty
          ? mimeValue
          : null;
      out.add(
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: _AttachmentImage(
            // 键按 sha：同一张图在列表滚动 / 重建中复用同一个 State，不重复发起取字节
            key: ValueKey<String>(value),
            sha: value,
            mime: mime,
            name: name,
            cache: imageCache,
            loader: imageLoader,
            textColor: colors.onPrimaryContainer,
          ),
        ),
      );
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    // 宝内部种子轮（唤醒 / 补派等内部触发）：按宿主同一判据只进模型上下文、不进用户时间线。
    // 宿主实时回声与历史重放都跳过该 user 气泡；手机若不跟判，内部提示词会被伪装成用户输入。
    final bool internalSeed = _isInternalSeed(round['userMessage']);
    final String userText = internalSeed
        ? ''
        : _contentOf(round['userMessage']);
    // 用户附件按 sha256 查本地留影：命中显示缩略图，miss 显示诚实文字卡。
    // 不按位次对齐（宿主可能拒收某张图），不造空 src。内部种子轮整块不画（含附件）。
    final List<Widget> imagePreviews = internalSeed
        ? const <Widget>[]
        : _imagePreviews(round['userMessage'], colors);
    final String assistantText = _contentOf(round['assistantMessage']);
    // 暂停-续跑的前序回答段（宿主 `assistantLog`）：只画末段会让用户看不到前半截。
    // 逐段原样渲染，段与段之间留一点缝；空段不占位。
    final List<String> assistantSegments = <String>[
      ..._assistantSegments(round['assistantLog']),
      if (assistantText.isNotEmpty) assistantText,
    ];
    // 「引用此回答」的文本快照 = 本轮全部助手段（前序 + 末段），空行分隔。
    // 与整链复制同源，但**不含用户提问**——引用的语义是「引用这类气泡的正文」。
    final String answerText = assistantSegments
        .map((String segment) => segment.trim())
        .where((String segment) => segment.isNotEmpty)
        .join('\n\n');
    // 截断信号是**对象**（宿主 `trimRound` 的计数），不是布尔——按对象读，读不到即未裁剪。
    final ({int processEvents, int assistantLog})? truncated = _truncatedCounts(
      round['truncated'],
    );
    // 输出预算截断与「手机端裁剪了多少过程」是两件事：前者是模型没写完，必须明示；
    // 后者只是远程快照为控帧大小少发了早期明细。两者可同时出现，不能合并成一句。
    final bool outputTruncated = hasOutputTruncatedEvidence(round['evidence']);
    // 「这一轮根本没交付」与「交付了但被截断」是两件事，各读各的证据、各占一行提示，
    // 不合并也不互相压制：前者是内容没交出来，后者是交了一半。
    final ({String reason, String text})? deliveryFailure =
        deliveryFailureNotice(round['evidence']);
    // 步数撞顶与输出截断是两个因、同一「不完整」档：各读各的证据、各占一行，
    // 不合并也不互相压制（内核 `judgeRoundDelivery` 五档同序）；它不判失败，
    // 故提示语明说「不是出错」。
    final String? stepLimit = stepLimitNotice(round['evidence']);
    // 搜索失败与「零命中」靠证据载荷的 degraded 区分；只用于过程区事实提示，
    // 不改工具执行的 ok / 失败计数（那是内核 outcome 的语义，不能由展示层重判）。
    final int degradedSearchCount = degradedWebSearchCount(round['evidence']);
    final bool running = round['status'] == 'running';
    // 每轮文件改动清单：宿主落盘快照（主根相对 POSIX）。缺省 / 非数组 / 坏条目一律跳过——
    // 展示字段的问题不拒整帧（与提问解析同一宽容口径）。仅已收场轮显示，运行中不闪。
    final Object? rawChangedFiles = round['changedFiles'];
    final List<String> changedFiles = rawChangedFiles is List<Object?>
        ? rawChangedFiles
              .whereType<String>()
              .where((String p) => p.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    final Object? rawStatus = round['status'];
    final bool settled =
        rawStatus is String && rawStatus != 'running' && rawStatus != 'pending';
    // 过程事件：快照里的原始数组；缺失 / 非数组按空表（不是错误）
    final Object? rawEvents = round['processEvents'];
    final List<Object?> processEvents = rawEvents is List<Object?>
        ? rawEvents
        : const <Object?>[];
    final ({String? role, String? llm}) identity = _roundIdentity(round);
    final String roleLabel = identity.role ?? sessionRole ?? 'Memora';
    // 底栏时间只在本轮有合法起点 ts 时才算出来；空 ts / 非法格式 = null（不显示）。
    final String? clock = _clockTime(round['createdAt']);
    // 整链文本在 build 期算一次：底栏复制按钮消费；空串时不建按钮（不往剪贴板塞空白）。
    final String chainText = _roundChainText(userText, assistantSegments);
    // 形态分叉单点：assistant = memora 宝微信心智（隐藏身份行与过程轨迹、正文包卡片）。
    final bool isAssistant = form == RoundForm.assistant;
    return Padding(
      // 轮与轮的间距放大：长对话里靠留白分轮，不靠分隔线（分隔线会碎片化长文）
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (userText.isNotEmpty || imagePreviews.isNotEmpty)
            Align(
              // 用户气泡右对齐（微信 / PC 同心智）：提问靠右、回答靠左，一眼分清谁在说。
              // maxWidth 85%：留右侧空隙，长提问不铺满整屏（PC 用户气泡同档）。
              alignment: Alignment.centerRight,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.85,
                ),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.primaryContainer.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      // 用户气泡也用 SelectableText：长按可弹系统复制菜单，与助手正文同一套机制。
                      // 不造自定义「长按复制按钮」——系统会出 Copy/Select all，自定义菜单是第二套并会与它打架。
                      if (userText.isNotEmpty)
                        SelectableText(
                          userText,
                          style: const TextStyle(height: 1.45),
                        ),
                      ...imagePreviews,
                    ],
                  ),
                ),
              ),
            ),
          // 用户气泡 footer：按钮在气泡**外**的一行，不叠进 SelectableText
          // （长按选区菜单与按钮手势会互相抢事件）。复制 / 引用只上报该条用户原文；
          // 时间与轮底栏同源（本轮起点 ts），对齐 PC `.msg-user-actions`。
          if (userText.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: _UserMessageFooter(
                text: userText,
                clock: clock,
                // 引用只在宝形态出现，与轮底「引用此回答」同一判据；
                // 工作会话的用户气泡只保留复制本条与时间。
                onQuote: isAssistant ? onQuoteUser : null,
              ),
            ),
          // 身份行只在工作会话显形（PC 助手形态隐藏普通回答的来源标签；手机无 proactive
          // 标记，一律隐藏）。身份行必须在过程时间线**之前**：先说「谁在干活」再说「在干什么」。
          // 生成中也要出现（否则整轮只有过程、没有主语），所以不挂在「有正文」分支里。
          if (!isAssistant) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                CircleAvatar(
                  radius: 9,
                  backgroundColor: colors.secondaryContainer,
                  child: Icon(
                    Icons.smart_toy_outlined,
                    size: 11,
                    color: colors.onSecondaryContainer,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    roleLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colors.outline,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (identity.llm != null)
                  Flexible(
                    child: Text(
                      ' · ${identity.llm}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(
                        context,
                      ).textTheme.labelSmall?.copyWith(color: colors.outline),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          // 过程时间线只在工作会话显形（PC 助手形态整段 CSS 隐藏：发送即脱手，过程不上屏）。
          // 生成中时正文还没到，过程是唯一「它在干活」的证据——但这条只对 self 成立。
          if (!isAssistant &&
              (processEvents.isNotEmpty || degradedSearchCount > 0))
            ProcessTimeline(
              events: processEvents,
              degradedSearchCount: degradedSearchCount,
            ),
          if (assistantSegments.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            // 助手正文走 Markdown 渲染（对齐 PC webview）：粗体 / 列表 / 代码块不再裸着显示
            // `**` 星号。selectable=true 保留系统长按复制菜单——不因渲染富文本丢掉复制能力。
            // 样式说明：不传 styleSheet。markdown_plus 的 MarkdownStyleSheet.fromTheme
            // 收 SDK `flutter/material` 的 ThemeData，与本仓 `material_ui` 的同名类型不同源
            // （实测类型错误），手造整套 styleSheet 又是第二份样式真源——故走包默认主题。
            // 多段 = 暂停-续跑的前序回答 + 末段；按出现顺序逐段渲染，段间留 10px。
            if (isAssistant)
              // 宝页：灰底圆角卡片（PC 助手窗微信心智），右留空不铺满；正文组件与 self 同一份。
              Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * 0.88,
                  ),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest.withValues(
                        alpha: 0.45,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        for (
                          int index = 0;
                          index < assistantSegments.length;
                          index++
                        ) ...<Widget>[
                          if (index > 0) const SizedBox(height: 10),
                          MarkdownBody(
                            data: assistantSegments[index],
                            selectable: true,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              )
            else
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (
                    int index = 0;
                    index < assistantSegments.length;
                    index++
                  ) ...<Widget>[
                    if (index > 0) const SizedBox(height: 10),
                    MarkdownBody(
                      data: assistantSegments[index],
                      selectable: true,
                    ),
                  ],
                ],
              ),
          ] else if (running)
            Text('生成中…', style: TextStyle(color: colors.outline)),
          if (deliveryFailure != null) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(Icons.error_outline, size: 15, color: colors.error),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    deliveryFailure.text,
                    key: const ValueKey<String>('round-delivery-failed'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (outputTruncated) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.warning_amber_rounded,
                  size: 15,
                  color: colors.error,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    '本轮回复被模型输出上限截断，内容不完整；'
                    '可调大输出上限后重试。',
                    key: const ValueKey<String>('round-output-truncated'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (stepLimit != null) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.warning_amber_rounded,
                  size: 15,
                  color: colors.error,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    stepLimit,
                    key: const ValueKey<String>('round-step-limit'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (truncated != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              _truncatedText(truncated),
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.outline),
            ),
          ],
          // 每轮文件改动清单（只读）：正文底部、过程时间线之外；摘要行即折叠开关。
          // 默认折叠（对齐 TRAE 工作集：摘要一行不占地方）；点击展开后才出现文件名。
          // 宝形态整段隐藏（微信心智，与 PC body[data-form='assistant'] 同口径）。
          if (!isAssistant && settled && changedFiles.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            _ChangedFilesList(
              files: changedFiles,
              onOpenChangedFile: onOpenChangedFile,
            ),
          ],
          // 底栏：左对齐成组 [复制整链]（宝形态再加 [引用此回答]）[时间]，
          // 与 PC roundFooterView 的「操作 + 时间」同源。时间取本轮起点 ts
          // （round.createdAt），格式 HH:MM 本地时区（PC fmtTime 同口径）；
          // ts 缺失 / 非法只显示操作按钮，不拿当前时间冒充。
          if (chainText.isNotEmpty || clock != null) ...<Widget>[
            // 底栏间距两种形态共用：真机反馈工作会话与宝会话应对齐，间距是滚动/布局职责，
            // 不是会话形态职责——不分叉就是少一处判据。
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (chainText.isNotEmpty)
                  // 复制动作单点：两种形态共用同一个 onTap。
                  _CardIconButton(
                    key: const ValueKey<String>('round-copy-chain'),
                    tooltip: '复制整轮问答',
                    icon: Icons.copy_outlined,
                    color: colors.outline,
                    onTap: () =>
                        Clipboard.setData(ClipboardData(text: chainText)),
                  ),
                // 引用此回答（仅宝形态）：插在复制与时间之间，与 PC assistant 底栏同序。
                // 没有正文（生成中 / 空回答）时不建按钮——引用空串没有意义。
                if (isAssistant &&
                    onQuoteAssistant != null &&
                    answerText.isNotEmpty)
                  _CardIconButton(
                    key: const ValueKey<String>('round-quote-answer'),
                    tooltip: '引用此回答',
                    icon: Icons.format_quote,
                    color: colors.outline,
                    onTap: () => onQuoteAssistant!(answerText),
                  ),
                // 图标与时间留一点缝（6px）：不紧贴死也不散开。
                if (clock != null) const SizedBox(width: 2),
                if (clock != null)
                  Text(
                    clock,
                    key: const ValueKey<String>('round-clock'),
                    style: Theme.of(
                      context,
                    ).textTheme.labelSmall?.copyWith(color: colors.outline),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 卡片内的小图标动作（Tooltip + 24×24 点击热区 + 16px 图标）。
///
/// 为什么不用 IconButton：Material3 的 minimumSize 会覆盖 tightFor，按钮实际占 28 宽，
/// 图标居中后缝隙不可控。Tooltip + GestureDetector + Padding(4) 让视觉宽 = 图标宽
/// （左右各内缩 4），点击热区仍为 24×24；底栏与气泡 footer 共用同一份度量。
class _CardIconButton extends StatelessWidget {
  /// 构造图标动作。
  const _CardIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  /// 无障碍 / 长按提示文案（测试也按它定位）。
  final String tooltip;

  /// 图标。
  final IconData icon;

  /// 图标颜色（视觉弱化到 outline）。
  final Color color;

  /// 点击动作。
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }
}

/// 用户气泡外的一行 footer：复制本条 / 引用此气泡（仅宝形态）/ 时间。
///
/// 不塞进 `SelectableText`：长按选区菜单与按钮手势会互相抢事件。时间与轮底栏
/// 同源（本轮起点 `createdAt` → `HH:MM`），对应 PC `.msg-user-actions` 的三件套。
/// 工作会话只保留复制与时间：引用属于宝会话的对话心智，工程操作面不挂。
class _UserMessageFooter extends StatelessWidget {
  /// 构造用户气泡 footer。
  const _UserMessageFooter({
    required this.text,
    required this.clock,
    this.onQuote,
  });

  /// 该条用户原文（复制 / 引用的唯一文本来源，不含附件与身份）。
  final String text;

  /// 本轮起点时间（`HH:MM`；null = 该轮没有合法 ts，不显示时间）。
  final String? clock;

  /// 「引用此气泡」回调（null = 不建该按钮，但仍显示复制与时间）。
  ///
  /// 是否传值由调用方按形态收敛（宝形态才传），本组件不做形态判断。
  final ValueChanged<String>? onQuote;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _CardIconButton(
            key: const ValueKey<String>('user-copy-message'),
            tooltip: '复制本条',
            // 用 content_copy 而非底栏的 copy_outlined：两个动作范围不同，
            // 图标可区分，也避免组件测试按图标计数时把两处混成一处。
            icon: Icons.content_copy,
            color: colors.outline,
            onTap: () => Clipboard.setData(ClipboardData(text: text)),
          ),
          if (onQuote != null)
            _CardIconButton(
              key: const ValueKey<String>('user-quote-message'),
              tooltip: '引用此气泡',
              icon: Icons.format_quote,
              color: colors.outline,
              onTap: () => onQuote!(text),
            ),
          if (clock != null) const SizedBox(width: 2),
          if (clock != null)
            Text(
              clock!,
              key: const ValueKey<String>('user-clock'),
              style: Theme.of(
                context,
              ).textTheme.labelSmall?.copyWith(color: colors.outline),
            ),
        ],
      ),
    );
  }
}

/// 输入区上方的引用胶囊：「引用：首行摘要」+ ✕。
///
/// 外观刻意与 `@path` 文件引用区分：文件引用是**插进输入框的纯文本指针**（`@路径`），
/// 本胶囊是**文本快照**（发送时展开为 `> ` 引用块），不落盘、不下发、单槽覆盖。
/// 用 tertiary 容器 + 引号图标 + 「引用：」前缀，一眼分清两种「引用」。
class _QuoteCapsule extends StatelessWidget {
  /// 构造引用胶囊。
  const _QuoteCapsule({super.key, required this.text, required this.onRemove});

  /// 快照原文（摘要截断 / 全文 tooltip 都从这里取）。
  final String text;

  /// 移除快照（清空单槽，不碰输入框文本）。
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final String summary = _quoteSummary(text);
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 3, 3, 3),
      decoration: BoxDecoration(
        color: colors.tertiaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.tertiary.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.format_quote, size: 14, color: colors.onTertiaryContainer),
          const SizedBox(width: 4),
          Flexible(
            child: Tooltip(
              // 摘要被截断时，全文仍可从这里读到（与 PC quoteDraft 的 title 同口径）。
              message: text,
              child: Text(
                '引用：$summary',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onTertiaryContainer,
                ),
              ),
            ),
          ),
          Tooltip(
            message: '移除引用',
            child: InkWell(
              key: const ValueKey<String>('quote-capsule-remove'),
              onTap: onRemove,
              customBorder: const CircleBorder(),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(
                  Icons.close,
                  size: 14,
                  color: colors.onTertiaryContainer,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 底部输入条（发送 / 停止按钮 + 提示词输入）。
class _InputBar extends StatelessWidget {
  /// 构造输入条。
  const _InputBar({
    required this.controller,
    required this.enabled,
    required this.sendEnabled,
    required this.hint,
    required this.onSend,
    required this.canStop,
    required this.stopping,
    required this.onStop,
    required this.onPick,
    required this.pendingImages,
    required this.onRemoveImage,
    required this.quotedText,
    required this.onRemoveQuote,
  });

  /// 输入框控制器。
  final TextEditingController controller;

  /// 输入框是否可编辑（运行中也可编辑：有文本走插话）。
  final bool enabled;

  /// 发送键是否可点（运行中要求有文本；空文本时工作会话显示停止键）。
  final bool sendEnabled;

  /// 输入框提示（说明当前不可发的原因）。
  final String hint;

  /// 发送回调。
  final Future<void> Function() onSend;

  /// 是否把发送位换成停止键（判据 = 页面按 `view.phase` + 输入文本 + 会话形态给出；
  /// 宝会话恒为 false——宿主宝形态没有运行时，只有工作会话才有停止）。
  final bool canStop;

  /// 停止请求是否在途（本地防连点；不是相位真源）。
  final bool stopping;

  /// 点击停止键。
  final Future<void> Function() onStop;

  /// 「＋」选择回调（null = 当前不可选，按钮置灰）。
  final Future<void> Function()? onPick;

  /// 待发送图片（只在此展示 chip；唯一读口在页面 State）。
  final List<ImageProposal> pendingImages;

  /// 移除某张待发图片（按位次）。
  final void Function(int index) onRemoveImage;

  /// 引用快照（空串 = 无引用；唯一读口在页面 State，本组件只展示）。
  final String quotedText;

  /// 移除引用快照（清单槽，不碰输入框文本）。
  final VoidCallback onRemoveQuote;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        // Column 外层：引用胶囊 / 附件预览在上、原输入 Row 在下，
        // 避免「＋」挤掉 Expanded 宽度。
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // 引用胶囊在输入框**上方**，不进输入框文本：快照与输入是两条通道，
            // 混进文本会让用户误以为引用可以随手编辑，且中文输入法组字期改写文本会抢选区。
            if (quotedText.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _QuoteCapsule(
                    key: const ValueKey<String>('quote-capsule'),
                    text: quotedText,
                    onRemove: onRemoveQuote,
                  ),
                ),
              ),
            if (pendingImages.isNotEmpty)
              SizedBox(
                height: 64,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: pendingImages.length,
                  itemBuilder: (BuildContext context, int index) => Padding(
                    padding: const EdgeInsets.only(right: 8, bottom: 4),
                    child: Chip(
                      // 已压缩的提案只报声明尺寸；真值由宿主落盘复算，这里不猜 sha。
                      label: Text(
                        '图片 ${index + 1} · ${pendingImages[index].width}×${pendingImages[index].height}',
                      ),
                      onDeleted: () => onRemoveImage(index),
                    ),
                  ),
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                IconButton(
                  onPressed: onPick != null ? () => onPick!() : null,
                  icon: const Icon(Icons.add_circle_outline),
                  tooltip: '添加图片或项目文件',
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: TextField(
                    controller: controller,
                    enabled: enabled,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      hintText: hint,
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // 发送位：运行中空输入换成方形停止键（与 PC「空输入=停止」一致）；
                // 运行中有文本 / 其它相位仍保留发送位。宝会话没有停止键（canStop 已含形态门）。
                if (canStop)
                  IconButton.filled(
                    key: const ValueKey<String>('session-stop-button'),
                    onPressed: stopping ? null : () => onStop(),
                    icon: const Icon(Icons.stop),
                    tooltip: '停止本轮',
                    style: IconButton.styleFrom(
                      backgroundColor: colors.error,
                      foregroundColor: colors.onError,
                      // 方形圆角而非圆形：一眼区分「停止」与「发送」两个动作
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  )
                else
                  IconButton.filled(
                    key: const ValueKey<String>('session-send-button'),
                    onPressed: sendEnabled ? () => onSend() : null,
                    icon: const Icon(Icons.send),
                    tooltip: '发送',
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 每轮文件改动清单（消息级只读，**默认折叠**）
///
/// 折叠态只存在于本 widget 的 State 里：重进会话 / 重放回到默认折叠（不落盘、不新增存储），
/// 与 TRAE 工作集「切换会话重置折叠」同口径。摘要行即开关，展开后才出现文件行。
class _ChangedFilesList extends StatefulWidget {
  const _ChangedFilesList({required this.files, this.onOpenChangedFile});

  /// 主根相对 POSIX 路径（调用方已过滤坏条目）
  final List<String> files;

  /// 点击文件行回调（父层导航到文件预览；null = 行不可点）
  final ValueChanged<String>? onOpenChangedFile;

  @override
  State<_ChangedFilesList> createState() => _ChangedFilesListState();
}

class _ChangedFilesListState extends State<_ChangedFilesList> {
  /// 是否展开文件列表（默认折叠：摘要只占一行）
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // 摘要行 = 折叠开关；chevron 指示当前状态
        InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  _expanded ? Icons.expand_more : Icons.chevron_right,
                  size: 16,
                  color: colors.outline,
                ),
                Text(
                  '本轮改动了 ${widget.files.length} 个文件',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.outline,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_expanded)
          for (final String path in widget.files)
            InkWell(
              onTap: widget.onOpenChangedFile == null
                  ? null
                  : () => widget.onOpenChangedFile!(path),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.primary,
                  ),
                ),
              ),
            ),
      ],
    );
  }
}

/// 单张附件的懒加载缩略图（历史 / PC 图回看的显示单元）。
///
/// 数据来源：先查 [SentImageCache]（本机留影）；miss 且有 [loader] 时按 `sha256` + `mime`
/// 经 blob 通道向宿主取字节，取回后写回缓存。取不到 / 无 loader / 超时 → 诚实文字卡。
///
/// 为什么是 stateful：取字节是异步的，文字卡与图之间要能切换；用 [ValueKey]（按 sha）保证
/// 列表重建复用同一个 State，不会每帧重复发请求。
class _AttachmentImage extends StatefulWidget {
  const _AttachmentImage({
    super.key,
    required this.sha,
    required this.mime,
    required this.name,
    required this.cache,
    required this.loader,
    required this.textColor,
  });

  /// 图片摘要（`ImageRef.sha256`；缓存键与取字节的 ref）。
  final String sha;

  /// 图片 MIME（取字节时用于定位扩展名；null = 未声明）。
  final String? mime;

  /// 展示名（文字卡用）。
  final String name;

  /// 本地字节缓存（可空：旧调用点 / 测试不注入时只能显示文字卡）。
  final SentImageCache? cache;

  /// 取字节回调（null = 只查缓存，miss 即文字卡）。
  final Future<Uint8List> Function(String ref, String? mime)? loader;

  /// 文字卡颜色（跟随气泡前景色）。
  final Color textColor;

  @override
  State<_AttachmentImage> createState() => _AttachmentImageState();
}

/// [_AttachmentImage] 的状态：缓存命中直接出图；否则异步请求一次。
class _AttachmentImageState extends State<_AttachmentImage> {
  /// 已就绪的字节（缓存命中 / 取回成功）；null = 还没拿到。
  Uint8List? _bytes;

  /// 取不到时的诚实文案（null = 尚未失败）。
  String? _error;

  @override
  void initState() {
    super.initState();
    final Uint8List? cached = widget.cache?.bytesFor(widget.sha);
    if (cached != null) {
      _bytes = cached;
      return;
    }
    // 无 loader：不发起请求，直接记下文字卡原因（在 initState 里直接赋值，不调 setState）
    if (widget.loader == null) {
      _error = '本机未留存';
      return;
    }
    _fetch();
  }

  /// 按需向宿主取字节；成功写回缓存。失败保留真因（宿主 msg）供文字卡显示。
  Future<void> _fetch() async {
    final Future<Uint8List> Function(String, String?)? loader = widget.loader;
    // 调用前提：loader 非空（initState 已分流）；这里再判一次只为类型收窄
    if (loader == null) return;
    try {
      final Uint8List bytes = await loader(widget.sha, widget.mime);
      if (!mounted) return;
      // 空字节按失败处理：不把空图当成功（Image.memory 会抛）
      if (bytes.isEmpty) {
        setState(() => _error = '图片为空');
        return;
      }
      widget.cache?.rememberBytes(widget.sha, bytes);
      setState(() => _bytes = bytes);
    } on Object catch (err) {
      if (!mounted) return;
      setState(() => _error = _errorText(err));
    }
  }

  /// 失败原因 → 用户可读文案（宿主真因优先，其次超时，最后兜底）。
  String _errorText(Object err) {
    if (err is BridgeErrorException &&
        err.message != null &&
        err.message!.isNotEmpty) {
      return err.message!;
    }
    if (err is TimeoutException) return '加载超时，暂不预览';
    return '本机未留存';
  }

  @override
  Widget build(BuildContext context) {
    final Uint8List? bytes = _bytes;
    if (bytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 180,
          height: 140,
          child: Image.memory(bytes, fit: BoxFit.cover),
        ),
      );
    }
    final String? error = _error;
    // 还没结果 = 加载中占位（与文字卡同尺寸，避免布局跳动）
    final String text = error ?? '图片 ${widget.name} 加载中…';
    return Text(
      error == null ? text : '图片 ${widget.name}（$error）',
      style: TextStyle(fontSize: 12, color: widget.textColor),
    );
  }
}
