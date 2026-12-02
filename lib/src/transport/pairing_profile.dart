/// 配对档案 —— 「一次授权，永久重连」在手机端的**唯一持久化载体**
///
/// 保存什么：PC 地址与端口、服务端证书 DER（pin）、客户端证书 / 私钥 PEM、客户端证书指纹、
/// 用户自定义备注名（`label`，纯本地展示字段，不进任何帧）。
/// 不保存什么：配对口令（一次性，批准后宿主不再校验；留在磁盘上只会延长泄露窗口）。
///
/// 多档案：一台手机可同时登记多台 PC（每份档案 = 一个独立客户端身份 = 宿主设备表一行），
/// 激活标记（`activeFp`）记录「当前在用哪一份」，随 [PairingProfileSet] 一起落盘。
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
/// 安全边界：客户端私钥的落盘位置 = 本档案目录（应用私有目录）；
/// 目录解析失败时返回 null，由上层如实告知「本次连接不会保存」，绝不悄悄落到临时目录。
library;

import 'dart:convert';
import 'dart:io';

import '../contract/pairing_link.dart';

/// 已导入的配对档案（可持久化形态）。
final class PairingProfile {
  /// 构造（仅供 [loadSet] / [saveFromLink] / 档案派生方法使用）。
  const PairingProfile({
    required this.host,
    required this.port,
    required this.serverCertDerBase64,
    required this.phoneFp,
    required this.deviceName,
    required this.clientCertPem,
    required this.clientKeyPem,
    required this.pairedAt,
    this.extraEndpoints = const <PairingEndpoint>[],
    this.label = '',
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
    if (serverCertDerBase64 is! String || serverCertDerBase64.isEmpty)
      return null;
    if (phoneFp is! String || phoneFp.isEmpty) return null;
    if (deviceName is! String || deviceName.isEmpty) return null;
    if (clientCertPem is! String || !clientCertPem.contains('-----BEGIN '))
      return null;
    if (clientKeyPem is! String || !clientKeyPem.contains('-----BEGIN '))
      return null;
    if (pairedAt is! int) return null;
    // 备注名：无键 = 旧档案零迁移（空串）；有键但形状坏 = 整份作废（与 extraEndpoints 同纪律）
    final Object? rawLabel = json['label'];
    if (rawLabel != null && rawLabel is! String) return null;
    final String label = rawLabel is String ? rawLabel : '';
    // 附加候选（旧档案没有该键 ⇒ 空列表，零迁移）；有键但形状坏 ⇒ 整份档案作废
    final List<PairingEndpoint> extraEndpoints = <PairingEndpoint>[];
    final Object? rawExtras = json['extraEndpoints'];
    if (rawExtras != null) {
      if (rawExtras is! List) return null;
      for (final Object? item in rawExtras) {
        if (item is! Map) return null;
        final Object? extraHost = item['host'];
        final Object? extraPort = item['port'];
        if (extraHost is! String || extraHost.isEmpty) return null;
        if (extraPort is! int || extraPort <= 0 || extraPort > 65535)
          return null;
        final PairingEndpoint endpoint = PairingEndpoint(
          host: extraHost,
          port: extraPort,
        );
        // 与主端点重复 / 自身重复：忽略（不算坏档案）
        if (endpoint.host == host && endpoint.port == port) continue;
        if (!extraEndpoints.contains(endpoint)) extraEndpoints.add(endpoint);
      }
    }
    return PairingProfile(
      host: host,
      port: port,
      serverCertDerBase64: serverCertDerBase64,
      phoneFp: phoneFp,
      deviceName: deviceName,
      clientCertPem: clientCertPem,
      clientKeyPem: clientKeyPem,
      pairedAt: pairedAt,
      extraEndpoints: List<PairingEndpoint>.unmodifiable(extraEndpoints),
      label: label,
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

  /// 附加候选端点（`hp` 落盘后的形态；旧档案 = 空列表）。
  final List<PairingEndpoint> extraEndpoints;

  /// 用户自定义备注名（如「家里 PC」；纯本地展示，不进任何帧）。
  /// 空串 = 未命名，UI 回落到 endpoint 展示。
  final String label;

  /// 依次尝试的端点：首选在前，附加候选随后（顺序即「上次成功」的持久化结果）。
  List<PairingEndpoint> get endpoints => <PairingEndpoint>[
    PairingEndpoint(host: host, port: port),
    ...extraEndpoints,
  ];

  /// `host:port`（展示用）。
  String get endpoint => '$host:$port';

  /// 把命中的端点提升为首选（其余端点顺延；材料原样不动）。
  ///
  /// 为什么用「重排 + 整份重写」而不是加 `lastGood` 字段：档案形状不变、
  /// 不出现「首选端点」与「上次成功端点」两份真值；只有顺序变化时才需要落盘。
  ///
  /// @param host 命中的端点地址
  /// @param port 命中的端点端口
  PairingProfile promotedTo({required String host, required int port}) {
    if (this.host == host && this.port == port) return this;
    final List<PairingEndpoint> rest =
        <PairingEndpoint>[
          PairingEndpoint(host: this.host, port: this.port),
          ...extraEndpoints,
        ]..removeWhere(
          (PairingEndpoint item) => item.host == host && item.port == port,
        );
    return PairingProfile(
      host: host,
      port: port,
      serverCertDerBase64: serverCertDerBase64,
      phoneFp: phoneFp,
      deviceName: deviceName,
      clientCertPem: clientCertPem,
      clientKeyPem: clientKeyPem,
      pairedAt: pairedAt,
      extraEndpoints: List<PairingEndpoint>.unmodifiable(rest),
      label: label,
    );
  }

  /// 换备注名的副本（身份材料与端点顺序原样；仅 `label` 变化）。
  ///
  /// 为什么单独一个方法而不是可选参数构造：改名是高频小操作，
  /// 调用方不该被迫重抄九个材料字段（抄漏一个就是身份材料缺失）。
  PairingProfile withLabel(String newLabel) {
    if (newLabel == label) return this;
    return PairingProfile(
      host: host,
      port: port,
      serverCertDerBase64: serverCertDerBase64,
      phoneFp: phoneFp,
      deviceName: deviceName,
      clientCertPem: clientCertPem,
      clientKeyPem: clientKeyPem,
      pairedAt: pairedAt,
      extraEndpoints: extraEndpoints,
      label: newLabel,
    );
  }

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
    'label': label,
    'extraEndpoints': extraEndpoints
        .map(
          (PairingEndpoint item) => <String, Object?>{
            'host': item.host,
            'port': item.port,
          },
        )
        .toList(growable: false),
  };
}

/// 全部已保存档案 + 激活标记（一次读盘的完整结果）。
///
/// 为什么集合与激活态捆在一起：两者必须来自同一次读盘，
/// 分两次读会拿到「列表是旧的、激活是新的」这种撕裂状态。
final class PairingProfileSet {
  /// 构造。
  ///
  /// @param profiles 档案列表（导入顺序；调用方保证不可变）
  /// @param activeFp 激活档案的指纹；null = 无激活（空集的常态）
  const PairingProfileSet({
    required this.profiles,
    this.activeFp,
  });

  /// 空集（没有档案的唯一形态）。
  static const PairingProfileSet empty = PairingProfileSet(
    profiles: <PairingProfile>[],
  );

  /// 档案列表（导入顺序；旧单档案迁移后是唯一一条）。
  final List<PairingProfile> profiles;

  /// 激活档案指纹（宿主设备表同判据：客户端证书 SHA-256）。
  final String? activeFp;

  /// 激活档案；指纹对不上任何条目时为 null（条目被删后的悬空态由存储层兜底落回首条）。
  PairingProfile? get active {
    final String? fp = activeFp;
    if (fp == null) return null;
    for (final PairingProfile item in profiles) {
      if (item.phoneFp == fp) return item;
    }
    return null;
  }
}

/// 档案读写接口（UI / 控制器只依赖这个接口；测试注入临时目录实现）。
abstract interface class PairingProfileStore {
  /// 读全部档案与激活标记；没有 / 损坏 = 空集。
  ///
  /// 旧单档案文件（`profile.json`）在此自动迁移为单条列表（迁移写成功才删旧文件，
  /// 写失败保留旧文件下次再试——迁移不是破坏性操作，不能把唯一副本弄丢）。
  Future<PairingProfileSet> loadSet();

  /// 从连接串落盘一份档案并置为激活。
  ///
  /// 同指纹（同一客户端身份再次导入）= 更新该条材料，不新增条目；
  /// 新 `label` 为空时保留旧名（重新配对不该把用户起好的名字冲掉）。
  Future<PairingProfile> saveFromLink(
    PairingLink link, {
    required String deviceName,
    String label = '',
  });

  /// 覆盖写单份档案材料（仅用于「把命中端点提升为首选」这类顺序更新）。
  ///
  /// 材料字段必须由调用方原样转交（`promotedTo` / `withLabel` 保证），不得在这里再造身份。
  /// 按指纹定位；条目已不存在（迟到写）时静默忽略，不凭空复活档案。
  Future<void> save(PairingProfile profile);

  /// 删除指定档案（按指纹，幂等）。
  ///
  /// 删除的是激活项时，激活自动落到首条剩余档案（无剩余则 null）。
  Future<void> remove(String phoneFp);

  /// 把指定档案置为激活（指纹不存在时静默忽略）。
  Future<void> setActive(String phoneFp);

  /// 删除全部档案（幂等；连同旧单档案文件一起清）。
  Future<void> clear();
}

/// 文件系统实现：`profiles.json` 装全部档案与激活标记。
final class FilePairingProfileStore implements PairingProfileStore {
  /// 构造。
  ///
  /// @param directory 档案目录（应用私有目录；由 [resolveDefaultProfileDirectory] 解析）
  FilePairingProfileStore(this.directory);

  /// 档案目录。
  final Directory directory;

  /// 多档案文件名（结构变更须换名，避免旧结构被误读——`profile.json` 即旧单档案结构）。
  static const String profilesFileName = 'profiles.json';

  /// 旧单档案文件名（只用于迁移读取；新写一律走 [profilesFileName]）。
  static const String legacyProfileFileName = 'profile.json';

  /// 多档案文件的绝对路径。
  String get _profilesPath =>
      '${directory.path}${Platform.pathSeparator}$profilesFileName';

  /// 旧单档案文件的绝对路径。
  String get _legacyPath =>
      '${directory.path}${Platform.pathSeparator}$legacyProfileFileName';

  @override
  Future<PairingProfileSet> loadSet() async {
    final File file = File(_profilesPath);
    try {
      if (!await file.exists()) return await _migrateLegacy();
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, Object?>) return PairingProfileSet.empty;
      // 形状不认识（版本不符 / profiles 缺失）= 空集：与「坏档案=没有档案」同纪律，
      // 不猜着解析；用户重新导入会整份覆盖，自愈。
      final Object? version = decoded['version'];
      final Object? rawProfiles = decoded['profiles'];
      if (version != 1 || rawProfiles is! List) {
        // 结构不认识（版本不符 / 字段缺失）：可能是写盘中断留下的半截文件。
        // 有旧单档案就回退恢复，没有才按「没有档案」降级——直接空集会让用户
        // 丢档且毫无感知（症状 = 重开 App 后永远「未导入」）。
        return await _recoverFromLegacy();
      }
      final List<PairingProfile> profiles = <PairingProfile>[];
      for (final Object? item in rawProfiles) {
        if (item is! Map<String, Object?>) continue;
        final PairingProfile? parsed = PairingProfile.fromJson(item);
        // 单条坏 = 跳过该条（一条坏材料不拖垮其余档案）；活材料宁缺勿滥
        if (parsed != null) profiles.add(parsed);
      }
      final Object? rawActive = decoded['activeFp'];
      final String? activeFp = rawActive is String ? rawActive : null;
      // 激活指向不存在的条目（或坏条被跳过）：落到首条，不返回悬空激活
      if (profiles.isNotEmpty) {
        final PairingProfileSet set = PairingProfileSet(
          profiles: List<PairingProfile>.unmodifiable(profiles),
          activeFp: activeFp,
        );
        if (set.active != null) return set;
        return PairingProfileSet(
          profiles: set.profiles,
          activeFp: profiles.first.phoneFp,
        );
      }
      return PairingProfileSet(
        profiles: const <PairingProfile>[],
        activeFp: null,
      );
    } on FormatException {
      // 坏 JSON：先尝试旧单档案恢复（写盘中断 / 升级残留），没有才按「没有档案」降级
      return await _recoverFromLegacy();
    } on FileSystemException {
      // 无权限 / 被锁 / 路径异常：同样按「没有档案」降级（启动不该被一份缓存文件拖死）
      return PairingProfileSet.empty;
    }
  }

  /// 旧单档案文件迁移：包成单条列表写入新文件，**写成功后**才删旧文件。
  ///
  /// 迁移写失败会让 [loadSet] 走 FileSystemException 分支降级为空集，
  /// 旧文件原样保留，下次启动再迁——绝不出现「新文件没写成、旧文件已删」的丢档事故。
  Future<PairingProfileSet> _migrateLegacy() async {
    final File legacy = File(_legacyPath);
    if (!await legacy.exists()) return PairingProfileSet.empty;
    final Object? decoded = jsonDecode(await legacy.readAsString());
    if (decoded is! Map<String, Object?>) return PairingProfileSet.empty;
    final PairingProfile? old = PairingProfile.fromJson(decoded);
    if (old == null) return PairingProfileSet.empty;
    final PairingProfileSet migrated = PairingProfileSet(
      profiles: List<PairingProfile>.unmodifiable(<PairingProfile>[old]),
      activeFp: old.phoneFp,
    );
    await _writeSet(migrated);
    await legacy.delete();
    return migrated;
  }

  @override
  Future<PairingProfile> saveFromLink(
    PairingLink link, {
    required String deviceName,
    String label = '',
  }) async {
    final PairingProfile incoming = PairingProfile(
      host: link.host,
      port: link.port,
      serverCertDerBase64: link.serverCertDerBase64,
      phoneFp: link.clientFingerprint,
      deviceName: deviceName,
      clientCertPem: link.clientCertPem,
      clientKeyPem: link.clientKeyPem,
      pairedAt: DateTime.now().millisecondsSinceEpoch,
      extraEndpoints: List<PairingEndpoint>.unmodifiable(link.extraEndpoints),
      label: label,
    );
    final PairingProfileSet current = await loadSet();
    final List<PairingProfile> updated = <PairingProfile>[];
    bool replaced = false;
    String keptLabel = '';
    for (final PairingProfile item in current.profiles) {
      if (item.phoneFp != incoming.phoneFp) {
        updated.add(item);
        continue;
      }
      // 同身份再导入：材料刷新，但用户起的备注名不被空 label 冲掉
      keptLabel = item.label;
      updated.add(
        label.isEmpty && item.label.isNotEmpty
            ? incoming.withLabel(item.label)
            : incoming,
      );
      replaced = true;
    }
    if (!replaced) updated.add(incoming);
    await _writeSet(
      PairingProfileSet(
        profiles: List<PairingProfile>.unmodifiable(updated),
        activeFp: incoming.phoneFp,
      ),
    );
    return label.isEmpty && keptLabel.isNotEmpty
        ? incoming.withLabel(keptLabel)
        : incoming;
  }

  @override
  Future<void> save(PairingProfile profile) async {
    final PairingProfileSet current = await loadSet();
    bool found = false;
    final List<PairingProfile> updated = <PairingProfile>[];
    for (final PairingProfile item in current.profiles) {
      if (item.phoneFp == profile.phoneFp) {
        updated.add(profile);
        found = true;
      } else {
        updated.add(item);
      }
    }
    if (!found) return; // 迟到写：条目已删，不凭空复活
    await _writeSet(
      PairingProfileSet(
        profiles: List<PairingProfile>.unmodifiable(updated),
        activeFp: current.activeFp ?? profile.phoneFp,
      ),
    );
  }

  @override
  Future<void> remove(String phoneFp) async {
    final PairingProfileSet current = await loadSet();
    final List<PairingProfile> updated = current.profiles
        .where((PairingProfile item) => item.phoneFp != phoneFp)
        .toList(growable: false);
    String? activeFp = current.activeFp;
    if (phoneFp == activeFp) {
      // 删的是激活项：激活落到首条剩余（无剩余 = null）
      activeFp = updated.isEmpty ? null : updated.first.phoneFp;
    }
    await _writeSet(
      PairingProfileSet(
        profiles: List<PairingProfile>.unmodifiable(updated),
        activeFp: activeFp,
      ),
    );
  }

  @override
  Future<void> setActive(String phoneFp) async {
    final PairingProfileSet current = await loadSet();
    for (final PairingProfile item in current.profiles) {
      if (item.phoneFp == phoneFp) {
        await _writeSet(
          PairingProfileSet(profiles: current.profiles, activeFp: phoneFp),
        );
        return;
      }
    }
    // 指纹不存在：静默忽略（不把激活写成悬空）
  }

  @override
  Future<void> clear() async {
    for (final String path in <String>[_profilesPath, _legacyPath]) {
      final File file = File(path);
      if (await file.exists()) await file.delete();
    }
  }

  /// 坏档恢复：`profiles.json` 存在但读不懂（结构不认识 / JSON 截断）时的自愈路径。
  ///
  /// 有旧单档案就迁移恢复（迁移内部会重写 `profiles.json`，等于覆盖坏档）；
  /// 没有 legacy 或 legacy 也坏时降级为空集——启动不能被一份缓存文件拖死。
  Future<PairingProfileSet> _recoverFromLegacy() async {
    try {
      return await _migrateLegacy();
    } on Object {
      return PairingProfileSet.empty;
    }
  }

  /// 整集写盘（先建目录再写；结构变更已换文件名，不存在半新半旧读法）。
  ///
  /// 原子写：先写同目录临时文件，再 `rename` 覆盖目标。直接覆盖原文件时，
  /// 若进程在写盘中途被杀（用户「关闭 App」正是杀进程场景），会留下截断的
  /// JSON，下次启动读到坏档即丢档。`rename` 同分区是原子替换，最坏只留一个
  /// `.tmp` 垃圾文件，不会污染主档案。
  Future<void> _writeSet(PairingProfileSet set) async {
    await directory.create(recursive: true);
    final String payload = jsonEncode(<String, Object?>{
      'version': 1,
      'activeFp': set.activeFp,
      'profiles': set.profiles
          .map((PairingProfile item) => item.toJson())
          .toList(growable: false),
    });
    final File temp = File('$_profilesPath.tmp');
    await temp.writeAsString(payload, flush: true);
    // 目标已存在时 rename 会替换（Dart File.rename 的约定），同目录保证同分区
    await temp.rename(_profilesPath);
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
    if (config != null && config.isNotEmpty)
      return Directory('$config${separator}memora-mobile');
    if (home == null || home.isEmpty) return null;
    return Directory('$home${separator}.config${separator}memora-mobile');
  }
  return null;
}
