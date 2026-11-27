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
import '../contract/pairing_link.dart';
import '../transport/bridge_client.dart';
import '../transport/pairing_profile.dart';
import '../transport/pinned_tls_client.dart';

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

/// 连接控制器（一个 App 实例一份）。
final class BridgeConnectionController extends ChangeNotifier {
  /// 构造。
  ///
  /// @param store 档案存储；null = 本平台没有可靠私有目录（本次连接不会保存）
  BridgeConnectionController({required this.store});

  /// 档案存储（持久化真源）。
  final PairingProfileStore? store;

  /// 当前状态。
  BridgeConnectionStatus status = BridgeConnectionStatus.idle;

  /// 当前档案（未导入 = null）。
  PairingProfile? profile;

  /// 会话列表（宿主顺序；已归档与助手会话已剔除）。
  List<SessionSummary> sessions = const <SessionSummary>[];

  /// 最近一次失败原因（可上屏；成功时清空）。
  String? error;

  /// 一次性提示（如「本平台无法持久化，本次连接关闭后失效」）。
  String? notice;

  /// 当前连接（未连接 = null）。
  BridgeClient? _client;

  /// 是否已释放（dispose 后不再 notify，避免「setState after dispose」）。
  bool _disposed = false;

  /// App 启动时恢复档案。
  ///
  /// @param autoConnect 是否在恢复档案后自动重连（真机入口传 true；测试 / 未授权场景传 false）
  Future<void> loadSaved({bool autoConnect = false}) async {
    final PairingProfileStore? profileStore = store;
    if (profileStore == null) return;
    final PairingProfile? saved = await profileStore.load();
    if (saved == null) return;
    profile = saved;
    _notify();
    if (autoConnect) await reconnect();
  }

  /// 导入配对连接串并立即连接（首次授权走这里）。
  ///
  /// 失败不抛出：把原因放进 [error] 并置 [BridgeConnectionStatus.failed]，
  /// 页面据此显示，而不是让按钮「点了没反应」。
  ///
  /// @param raw 用户粘贴的 `memora-pair://v2?...`
  Future<void> importLinkAndConnect(String raw) async {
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
      );
      await _connectSaved(passcode: link.passcode);
      notice = '本次连接不会保存（本平台暂不支持私有目录），关闭 App 后需重新导入连接串。';
      _notify();
      return;
    }
    try {
      profile = await profileStore.saveFromLink(link, deviceName: _defaultDeviceName());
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
      );
      await _connectSaved(passcode: link.passcode);
      notice = '配对档案写入失败（$saveError），本次连接关闭后需重新导入。';
      _notify();
      return;
    }
    await _connectSaved(passcode: link.passcode);
  }
  /// 用已保存的档案重连（之后每次启动 / 断线重连都走这里，**不需要口令**）。
  Future<void> reconnect() async {
    if (profile == null) {
      error = '还没有导入配对连接串。';
      status = BridgeConnectionStatus.failed;
      _notify();
      return;
    }
    status = BridgeConnectionStatus.connecting;
    error = null;
    _notify();
    await _connectSaved(passcode: null);
  }

  /// 刷新会话列表（复用现有连接；未连接时退回 [reconnect]）。
  Future<void> refreshSessions() async {
    final BridgeClient? client = _client;
    if (client == null) {
      await reconnect();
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
      status = BridgeConnectionStatus.failed;
      error = _describeError(refreshError);
    }
    _notify();
  }

  /// 主动断开（只影响本地连接；PC 上的配对关系不变）。
  Future<void> disconnect() async {
    await _closeClient();
    sessions = const <SessionSummary>[];
    status = BridgeConnectionStatus.idle;
    _notify();
  }

  /// 清除本地档案（PC 端仍需在设置页撤销设备，AB 两侧各管各的）。
  Future<void> forgetProfile() async {
    await _closeClient();
    await store?.clear();
    profile = null;
    sessions = const <SessionSummary>[];
    status = BridgeConnectionStatus.idle;
    error = null;
    notice = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_closeClient());
    super.dispose();
  }

  /// 用当前档案建连（口令只在首次导入时非空）。
  Future<void> _connectSaved({required String? passcode}) async {
    final PairingProfile? saved = profile;
    if (saved == null) return;
    await _closeClient();
    final BridgeClient client = BridgeClient(
      host: saved.host,
      port: saved.port,
      pinned: PinnedTlsClient(
        expectedServerCertificateDerBase64: saved.serverCertDerBase64,
        clientCertificatePem: saved.clientCertPem,
        clientKeyPem: saved.clientKeyPem,
      ),
      deviceId: saved.deviceName,
      phoneFp: saved.phoneFp,
      passcode: passcode,
    );
    try {
      await client.open();
      final SessionListOkFrame list = await client.requestSessionList();
      _applySessionList(list);
      _client = client;
      status = BridgeConnectionStatus.connected;
      error = null;
    } on Object catch (connectError) {
      await client.close();
      status = BridgeConnectionStatus.failed;
      error = _describeError(connectError);
    }
    _notify();
  }

  /// 把会话列表应答落进 [sessions]（剔除已归档与助手会话；两处调用共用一份判据）。
  void _applySessionList(SessionListOkFrame list) {
    final Set<String> archived = list.archivedIds.toSet();
    sessions = list.sessions
        .where((SessionSummary item) => !archived.contains(item.sessionId))
        .where((SessionSummary item) => item.sessionId != list.assistantSid)
        .toList(growable: false);
  }

  /// 关闭现有连接（幂等；失败不打断新连接流程）。
  Future<void> _closeClient() async {
    final BridgeClient? client = _client;
    _client = null;
    if (client != null) {
      try {
        await client.close();
      } on Object {
        // 关闭失败不影响后续：socket 已由 close 内部尽力释放
      }
    }
  }

  /// 把异常翻译成用户能懂的一句话（不暴露内部类型名）。
  String _describeError(Object error) {
    if (error is FormatException) return error.message;
    if (error is BridgeErrorException) {
      switch (error.code) {
        case 'bad_passcode':
          return '配对口令无效或已过期。请在 PC 设置页重新生成配对连接串后再导入。';
        case 'forbidden':
          return '这台设备当前只有只读权限，或宿主未开放该命令。';
        default:
          return '宿主拒绝了请求：${error.code}';
      }
    }
    if (error is TimeoutException) {
      return '连接超时：请确认手机与 PC 在同一局域网，且 PC 上的 memora 远程桥（lan 档）正在运行。';
    }
    if (error is SocketException) {
      return '连不上 ${profile?.endpoint ?? 'PC'}：请确认地址 / 端口 / 防火墙，或重新导入连接串。';
    }
    if (error is TlsException) {
      return '证书校验失败：PC 证书已变化；若 PC 换过身份，请重新生成连接串。';
    }
    return '连接失败：$error';
  }

  /// 默认设备展示名（宿主设备表里显示；不承担身份判据）。
  String _defaultDeviceName() {
    final String hostname = Platform.localHostname.trim();
    return hostname.isEmpty ? 'memora phone' : 'memora ($hostname)';
  }

  /// 通知监听者（dispose 后静默，避免页面已销毁还 setState）。
  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }
}
