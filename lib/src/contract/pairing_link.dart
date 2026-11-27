/// 配对连接串（v2）解析 —— 消费 PC 交付的 `memora-pair://v2?...`
///
/// 契约真源：主仓 `hosts/memora-vscode/src/extension/host/remote/remotePairingLink.ts`
/// （本文件只消费、不发明字段）；样本由主仓 `npm run fixtures:gen` 镜像到
/// `test/fixtures/remote/pairing.link.json`，禁止手改。
///
/// 为何单独一层：连接串一次交付「地址 + 服务端证书 DER + 一次性口令 + 一次性客户端身份」。
/// 若让 UI 各自 `Uri.parse` 拼字段，任何一处漏掉 base64url → 标准 base64 的还原，都会让
/// `PinnedTlsClient` 的等值固定失败（握手报错，但看不出原因）。
///
/// v2 相比 v1 多三样东西（缺一即拒绝，v1 一律不支持）：
///   - `ck`：客户端私钥 PEM（base64url）——手机写入应用私有目录后交给 `SecurityContext`；
///   - `cc`：客户端证书 PEM（base64url）；
///   - `cfp`：客户端证书 DER 的 SHA-256（全大写 hex）——原样作为 `hello.phoneFp`。
/// 这三样让手机在首次人工批准后**永久复用同一身份**，不必每次重输口令。
library;

import 'dart:convert';

/// 一条已解析的配对连接串。
final class PairingLink {
  /// 构造（仅供 [parse] 与测试使用）。
  const PairingLink({
    required this.host,
    required this.port,
    required this.serverCertDerBase64,
    required this.passcode,
    required this.shortFp,
    required this.clientKeyPem,
    required this.clientCertPem,
    required this.clientFingerprint,
    this.expiresAt,
  });

  /// 连接串 scheme（版本写在 host 段，完整前缀即 `memora-pair://v2`）。
  static const String scheme = 'memora-pair';

  /// 当前支持的版本段（v1 已废弃：没有客户端身份，无法做到「一次授权永久重连」）。
  static const String version = 'v2';

  /// PC 地址（IPv4 / 主机名；IPv6 由 [Uri] 解出裸地址）。
  final String host;

  /// PC 监听端口。
  final int port;

  /// 服务端证书 DER 的**标准 base64**（可直接喂给 `PinnedTlsClient`）。
  final String serverCertDerBase64;

  /// 一次性配对口令（只用于首次连接；批准后宿主不再校验）。
  final String passcode;

  /// 指纹短码（人工核对用；连接串未带时为空串）。
  final String shortFp;

  /// 客户端私钥 PEM（pkcs8）——敏感材料，只允许写入应用私有目录，禁止打日志。
  final String clientKeyPem;

  /// 客户端证书 PEM（自签；身份判据是它的 DER 指纹）。
  final String clientCertPem;

  /// 客户端证书 DER 的 SHA-256（全大写 hex）——`hello.phoneFp` 的来源。
  final String clientFingerprint;

  /// 过期时刻（UTC；连接串未带有效期时为 null）。
  final DateTime? expiresAt;

  /// 是否已过期（无有效期信息按未过期处理，最终由宿主口令校验兜底）。
  bool get isExpired {
    final DateTime? expiry = expiresAt;
    return expiry != null && DateTime.now().toUtc().isAfter(expiry);
  }

  /// 解析连接串；任何字段不合法都抛 [FormatException]（fail-closed，不猜默认值）。
  factory PairingLink.parse(String raw) {
    final Uri uri;
    try {
      uri = Uri.parse(raw.trim());
    } on FormatException {
      throw const FormatException('配对连接串不是合法 URI');
    }
    if (uri.scheme != scheme || uri.host != version) {
      throw FormatException('配对连接串版本不支持：期望 $scheme://$version（旧版连接串请让 PC 重新生成）');
    }

    /// 取必填查询参数（空串视同缺失）。
    String require(String key) {
      final String? value = uri.queryParameters[key];
      if (value == null || value.isEmpty) {
        throw FormatException('配对连接串缺少字段 $key');
      }
      return value;
    }

    final int? port = int.tryParse(require('p'));
    if (port == null || port <= 0 || port > 65535) {
      throw FormatException('配对连接串端口非法：${uri.queryParameters['p']}');
    }

    final String? rawExpiry = uri.queryParameters['e'];
    final int? expiryMs = rawExpiry == null ? null : int.tryParse(rawExpiry);
    if (rawExpiry != null && expiryMs == null) {
      throw FormatException('配对连接串过期时刻非法：$rawExpiry');
    }

    final String clientKeyPem = _base64UrlToText(require('ck'), 'ck');
    final String clientCertPem = _base64UrlToText(require('cc'), 'cc');
    // PEM 必须带标签：解错编码（例如把 base64url 当明文）时尽早暴露，而不是留给 TLS 握手
    if (!clientKeyPem.contains('-----BEGIN ') || !clientCertPem.contains('-----BEGIN ')) {
      throw const FormatException('配对连接串的客户端证书材料不是 PEM');
    }
    final String clientFingerprint = require('cfp').toUpperCase();
    if (!RegExp(r'^[0-9A-F]{64}$').hasMatch(clientFingerprint)) {
      throw FormatException('配对连接串的客户端证书指纹非法：$clientFingerprint');
    }

    return PairingLink(
      host: require('h'),
      port: port,
      serverCertDerBase64: _base64UrlToBase64(require('pin')),
      passcode: require('c'),
      shortFp: uri.queryParameters['fp'] ?? '',
      clientKeyPem: clientKeyPem,
      clientCertPem: clientCertPem,
      clientFingerprint: clientFingerprint,
      expiresAt: expiryMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(expiryMs, isUtc: true),
    );
  }
}

/// base64url（无 padding）→ 标准 base64（补齐 padding）。
///
/// 长度为 `4n+1` 是不可能的 base64 长度，说明数据被截断，直接拒绝。
String _base64UrlToBase64(String value) {
  final String normalized = value.replaceAll('-', '+').replaceAll('_', '/');
  final int remainder = normalized.length % 4;
  if (remainder == 0) return normalized;
  if (remainder == 1) {
    throw const FormatException('配对连接串证书字段长度非法');
  }
  return normalized + '=' * (4 - remainder);
}

/// base64url（无 padding）→ UTF-8 原文（PEM 用）。
///
/// [field] 只用于把「哪个字段坏了」写进异常信息，便于用户/日志定位。
String _base64UrlToText(String value, String field) {
  try {
    return utf8.decode(base64Decode(_base64UrlToBase64(value)));
  } on FormatException catch (error) {
    throw FormatException('配对连接串字段 $field 解码失败：${error.message}');
  }
}
