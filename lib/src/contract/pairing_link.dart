/// 配对连接串（v1）解析 —— 消费 PC 交付的 `memora-pair://v1?...`
///
/// 契约真源：主仓 `hosts/memora-vscode/src/extension/host/remote/remotePairingLink.ts`
/// （本文件只消费、不发明字段）；样本由主仓 `npm run fixtures:gen` 镜像到
/// `test/fixtures/remote/pairing.link.json`，禁止手改。
///
/// 为何单独一层：连接串一次交付「地址 + 服务端证书 DER + 一次性口令」。若让 UI 各自
/// `Uri.parse` 拼字段，任何一处漏掉 base64url → 标准 base64 的还原，都会让
/// `PinnedTlsClient` 的等值固定失败（握手报错，但看不出原因）。
library;

/// 一条已解析的配对连接串。
final class PairingLink {
  /// 构造（仅供 [parse] 与测试使用）。
  const PairingLink({
    required this.host,
    required this.port,
    required this.serverCertDerBase64,
    required this.passcode,
    required this.shortFp,
    this.expiresAt,
  });

  /// 连接串 scheme（版本写在 host 段，完整前缀即 `memora-pair://v1`）。
  static const String scheme = 'memora-pair';

  /// 当前支持的版本段。
  static const String version = 'v1';

  /// PC 地址（IPv4 / 主机名；IPv6 由 [Uri] 解出裸地址）。
  final String host;

  /// PC 监听端口。
  final int port;

  /// 服务端证书 DER 的**标准 base64**（可直接喂给 `PinnedTlsClient`）。
  final String serverCertDerBase64;

  /// 一次性配对口令。
  final String passcode;

  /// 指纹短码（人工核对用；连接串未带时为空串）。
  final String shortFp;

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
      throw FormatException('配对连接串版本不支持：期望 $scheme://$version');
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

    return PairingLink(
      host: require('h'),
      port: port,
      serverCertDerBase64: _base64UrlToBase64(require('pin')),
      passcode: require('c'),
      shortFp: uri.queryParameters['fp'] ?? '',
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
