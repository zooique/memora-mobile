/// 配对档案 —— 「一次授权，永久重连」在手机端的**唯一持久化载体**
///
/// 保存什么：PC 地址与端口、服务端证书 DER（pin）、客户端证书 / 私钥 PEM、客户端证书指纹。
/// 不保存什么：配对口令（一次性，批准后宿主不再校验；留在磁盘上只会延长泄露窗口）。
///
/// 为什么单独一层：
///   - `PairingLink` 是**传输形态**（base64url / 口令 / 过期），用完即弃；
///   - 本文件是**本地形态**（PEM 正文 / 无口令 / 无过期），决定 App 重启后能不能直接重连；
///   - 两者语义不同，混成一个类会让「口令是否已持久化」这类问题没有唯一答案。
///
/// 为什么 PEM 直接写进 JSON 而不是拆成独立文件：`SecurityContext` 有
/// `useCertificateChainBytes` / `usePrivateKeyBytes` 内存入口（见 `PinnedTlsClient`），
/// 拆文件只会多出「路径失效 / 只写了私钥没写证书」这类无用状态；密码学材料本来就是一份档案。
///
/// 安全边界：客户端私钥只有一份落盘位置 = 本档案目录（应用私有目录）；
/// 目录解析失败时返回 null，由上层如实告知「本次连接不会保存」，绝不悄悄落到临时目录。
library;

import 'dart:convert';
import 'dart:io';

import '../contract/pairing_link.dart';

/// 已导入的配对档案（可持久化形态）。
final class PairingProfile {
  /// 构造（仅供 [load] / [saveFromLink] 使用）。
  const PairingProfile({
    required this.host,
    required this.port,
    required this.serverCertDerBase64,
    required this.phoneFp,
    required this.deviceName,
    required this.clientCertPem,
    required this.clientKeyPem,
    required this.pairedAt,
  });

  /// 从 JSON 恢复；任何字段不合法都返回 null（坏档案按「没有档案」处理，不抛错拖死启动）。
  static PairingProfile? fromJson(Map<String, Object?> json) {
    final Object? host = json['host'];
    final Object? port = json['port'];
    final Object? serverCertDerBase64 = json['serverCertDerBase64'];
    final Object? phoneFp = json['phoneFp'];
    final Object? deviceName = json['deviceName'];
    final Object? clientCertPem = json['clientCertPem'];
    final Object? clientKeyPem = json['clientKeyPem'];
    final Object? pairedAt = json['pairedAt'];
    if (host is! String || host.isEmpty) return null;
    if (port is! int || port <= 0 || port > 65535) return null;
    if (serverCertDerBase64 is! String || serverCertDerBase64.isEmpty) return null;
    if (phoneFp is! String || phoneFp.isEmpty) return null;
    if (deviceName is! String || deviceName.isEmpty) return null;
    if (clientCertPem is! String || !clientCertPem.contains('-----BEGIN ')) return null;
    if (clientKeyPem is! String || !clientKeyPem.contains('-----BEGIN ')) return null;
    if (pairedAt is! int) return null;
    return PairingProfile(
      host: host,
      port: port,
      serverCertDerBase64: serverCertDerBase64,
      phoneFp: phoneFp,
      deviceName: deviceName,
      clientCertPem: clientCertPem,
      clientKeyPem: clientKeyPem,
      pairedAt: pairedAt,
    );
  }

  /// PC 地址。
  final String host;

  /// PC 监听端口。
  final int port;

  /// 服务端证书 DER 的标准 base64（mTLS 等值固定输入）。
  final String serverCertDerBase64;

  /// 客户端证书 DER 的 SHA-256（全大写 hex）——`hello.phoneFp`。
  final String phoneFp;

  /// 设备展示名（宿主设备表里显示；不是身份判据）。
  final String deviceName;

  /// 客户端证书 PEM（身份材料；只允许留在应用私有档案里）。
  final String clientCertPem;

  /// 客户端私钥 PEM（敏感材料；禁止日志 / 剪贴板回显）。
  final String clientKeyPem;

  /// 导入时刻（epoch ms；仅展示用）。
  final int pairedAt;

  /// `host:port`（展示用）。
  String get endpoint => '$host:$port';

  /// 序列化为 JSON（与 [fromJson] 严格互逆）。
  Map<String, Object?> toJson() => <String, Object?>{
    'host': host,
    'port': port,
    'serverCertDerBase64': serverCertDerBase64,
    'phoneFp': phoneFp,
    'deviceName': deviceName,
    'clientCertPem': clientCertPem,
    'clientKeyPem': clientKeyPem,
    'pairedAt': pairedAt,
  };
}

/// 档案读写接口（UI / 控制器只依赖这个接口；测试注入临时目录实现）。
abstract interface class PairingProfileStore {
  /// 读档案；没有 / 损坏 = null。
  Future<PairingProfile?> load();

  /// 从连接串落盘一份新档案（覆盖旧档案）。
  Future<PairingProfile> saveFromLink(PairingLink link, {required String deviceName});

  /// 删除档案（幂等）。
  Future<void> clear();
}

/// 文件系统实现：目录下只有一个 `profile.json`（含全部材料）。
final class FilePairingProfileStore implements PairingProfileStore {
  /// 构造。
  ///
  /// @param directory 档案目录（应用私有目录；由 [resolveDefaultProfileDirectory] 解析）
  FilePairingProfileStore(this.directory);

  /// 档案目录。
  final Directory directory;

  /// 档案文件名（结构变更须换名，避免旧结构被误读）。
  static const String profileFileName = 'profile.json';

  /// 档案 JSON 的绝对路径。
  String get _profilePath => '${directory.path}${Platform.pathSeparator}$profileFileName';

  @override
  Future<PairingProfile?> load() async {
    final File file = File(_profilePath);
    try {
      if (!await file.exists()) return null;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, Object?>) return PairingProfile.fromJson(decoded);
    } on FormatException {
      // 坏 JSON 与「没有档案」同处理：让用户重新导入，而不是启动即崩
      return null;
    } on FileSystemException {
      // 无权限 / 被锁 / 路径异常：同样按「没有档案」降级（启动不该被一份缓存文件拖死）
      return null;
    }
    return null;
  }

  @override
  Future<PairingProfile> saveFromLink(PairingLink link, {required String deviceName}) async {
    await directory.create(recursive: true);
    final PairingProfile profile = PairingProfile(
      host: link.host,
      port: link.port,
      serverCertDerBase64: link.serverCertDerBase64,
      phoneFp: link.clientFingerprint,
      deviceName: deviceName,
      clientCertPem: link.clientCertPem,
      clientKeyPem: link.clientKeyPem,
      pairedAt: DateTime.now().millisecondsSinceEpoch,
    );
    // 覆盖写整份档案：新身份与旧身份不能各存一半（半新半旧 = 指纹与私钥不匹配）
    await File(_profilePath).writeAsString(jsonEncode(profile.toJson()), flush: true);
    return profile;
  }

  @override
  Future<void> clear() async {
    final File file = File(_profilePath);
    if (await file.exists()) await file.delete();
  }
}

/// 解析**桌面**本平台的默认档案目录。
///
/// ⚠️ 本函数刻意不依赖 Flutter 插件：transport 层要保持纯 Dart，
/// 否则 `dart run tool/contract_smoke.dart` 这类工具会因编译 Flutter 的
/// `dart:ui` 依赖而失败（契约冒烟 / fixture 断言都在 check_all 里）。
///
/// 移动端的应用私有目录需经平台通道（`path_provider`），由 **App 入口**（`main.dart`）
/// 解析后注入 —— 那才是唯一该出现 Flutter 插件的地方。
///
/// @returns 桌面可用目录；移动端与未知平台返回 null（由调用方决定是否注入）
Directory? resolveDefaultProfileDirectory() {
  final String separator = Platform.pathSeparator;
  if (Platform.isWindows) {
    final String? appData = Platform.environment['APPDATA'];
    if (appData == null || appData.isEmpty) return null;
    return Directory('$appData${separator}memora-mobile');
  }
  if (Platform.isMacOS) {
    final String? home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return Directory(
      '$home${separator}Library${separator}Application Support${separator}memora-mobile',
    );
  }
  if (Platform.isLinux) {
    final String? config = Platform.environment['XDG_CONFIG_HOME'];
    final String? home = Platform.environment['HOME'];
    if (config != null && config.isNotEmpty) return Directory('$config${separator}memora-mobile');
    if (home == null || home.isEmpty) return null;
    return Directory('$home${separator}.config${separator}memora-mobile');
  }
  return null;
}
