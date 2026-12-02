/// 手机新建会话的「标题自动落定」探针（有界、零协议改动）。
///
/// 为什么需要：内核 `SessionNamer.ensureSessionTitle` 在首轮问答后 **fire-and-forget**
/// 写 `autoName`（另起一次 LLM，落盘时刻不定）；桥的 `snapshot` / `status` 帧**不带 title**，
/// 手机创建回执 `session_created.title` 只是创建那一刻的读侧占位。若手机不重拉列表，
/// 标题就一直停在占位，直到用户手动下拉。
///
/// 真源纪律：本探针**不猜标题、不缓存标题、不写回假值**。它只记一个调度标记
/// （sid → 创建回执里的占位标题），重拉宿主 `session_list_ok`，把整张列表原样交给
/// 调用方；一旦宿主下发的同名会话标题脱离占位即停。标题的唯一真源始终是宿主列表，
/// 与 PC 标题条 / 历史列表同源（`sessionTitleFor`）。
///
/// 不带伤：只跟踪 `track()` 登记过的 sid（即手机「＋」新建且首条已发送的会话），
/// 其余会话零调度；失败静默且有界，探查失败不改连接状态、不当断连处理。
library;

import 'dart:async';

import '../contract/frame.dart';

/// 有界命名探查器：重拉列表直到宿主标题落定，或额度用尽。
final class SessionNamingProbe {
  /// @param readList 列表读取口（生产 = 当前连接的 `requestSessionList`）
  /// @param onList   列表落地口（生产 = 控制器的 `_applySessionList`，整张替换不合并）
  /// @param delays   每次重拉前的等待；可注入以在测试中压缩时间
  SessionNamingProbe({
    required Future<SessionListOkFrame> Function() readList,
    required void Function(SessionListOkFrame) onList,
    List<Duration>? delays,
  }) : _readList = readList,
       _onList = onList,
       _delays =
           delays ??
           const <Duration>[
             Duration(seconds: 2),
             Duration(seconds: 4),
             Duration(seconds: 6),
           ];

  /// 列表读取口。
  final Future<SessionListOkFrame> Function() _readList;

  /// 列表落地口。
  final void Function(SessionListOkFrame) _onList;

  /// 重拉时刻表（总 12s：覆盖首轮回答期间命名 LLM 的常见落盘窗口）。
  final List<Duration> _delays;

  /// 调度标记：sid → 创建回执里的占位标题（不是标题副本，只做「是否落定」判据）。
  final Map<String, String> _pending = <String, String>{};

  /// 每 sid 至多一个在途定时器（重新武装前先撤旧的，避免并发重拉同一会话）。
  final Map<String, Timer> _timers = <String, Timer>{};

  /// 登记一个待命名会话（手机建会话回执到达时调用）。
  void track(String sid, String placeholderTitle) {
    _pending[sid] = placeholderTitle;
  }

  /// 首条发送成功后启动（只认已登记的 sid；普通会话发消息不会触发）。
  void start(String sid) {
    if (!_pending.containsKey(sid)) return;
    _arm(sid, 0);
  }

  /// 武装第 [index] 次重拉。
  void _arm(String sid, int index) {
    if (index >= _delays.length || !_pending.containsKey(sid)) return;
    _timers.remove(sid)?.cancel();
    late final Timer timer = Timer(_delays[index], () {
      _timers.remove(sid);
      unawaited(_probe(sid, index));
    });
    _timers[sid] = timer;
  }

  /// 一次重拉：列表原样交给落地口；标题已落定则销标记，否则排下一次。
  Future<void> _probe(String sid, int index) async {
    final String? placeholder = _pending[sid];
    if (placeholder == null) return;
    try {
      final SessionListOkFrame list = await _readList();
      // 等待应答期间可能已断开 / 被销项：不再落地过期列表
      if (!_pending.containsKey(sid)) return;
      _onList(list);
      for (final SessionSummary item in list.sessions) {
        if (item.sessionId == sid && item.title != placeholder) {
          _pending.remove(sid);
          return;
        }
      }
    } on Object {
      // 探查失败静默：连接真值由正常刷新 / 重连路径判定，不借探针改状态
    }
    _arm(sid, index + 1);
  }

  /// 撤销某个会话的探查（断开 / 重连时调用；下次刷新仍可取回真源）。
  void cancel(String sid) {
    _pending.remove(sid);
    _timers.remove(sid)?.cancel();
  }

  /// 撤销全部（连接关闭）。
  void cancelAll() {
    _pending.clear();
    for (final Timer timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
  }

  /// 释放（控制器 dispose）。
  void dispose() => cancelAll();
}
