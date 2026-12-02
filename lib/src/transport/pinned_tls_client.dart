/// mTLS 客户端：出示客户端证书 + 按服务端证书 DER 等值固定。
///
/// 安全模型（memora 主仓方案 §19.9 定案）：握手用 TLS 1.3 + 双向自签证书；
/// 信任不来自系统 CA，而来自对端证书 DER 的等值比对（比指纹更严格）。
/// 本类只有一种行为：**不匹配即拒绝**（fail-closed），不做「记录后放行」。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一次 mTLS GET 的响应。
final class PinnedTlsResponse {
  const PinnedTlsResponse({required this.statusCode, required this.body});

  /// HTTP 状态码。
  final int statusCode;

  /// 响应正文（UTF-8 解码后）。
  final String body;
}

/// 证书 DER 固定的 mTLS 客户端。
final class PinnedTlsClient {
  PinnedTlsClient({
    required String expectedServerCertificateDerBase64,
    String? clientCertificateChainPath,
    String? clientPrivateKeyPath,
    String? clientCertificatePem,
    String? clientKeyPem,
  }) : _expectedDerBase64 = expectedServerCertificateDerBase64.trim(),
       _clientCertificateChainPath = clientCertificateChainPath,
       _clientPrivateKeyPath = clientPrivateKeyPath,
       _clientCertificatePem = clientCertificatePem,
       _clientKeyPem = clientKeyPem {
    // 两种材料形态互斥：同时给文件路径与 PEM 说明调用方没想清楚存哪份，
    // 贸然二选一会让「到底用了哪份」变成隐式规则（两份材料还能悄悄不一致）。
    final bool hasPaths =
        clientCertificateChainPath != null || clientPrivateKeyPath != null;
    final bool hasPem = clientCertificatePem != null || clientKeyPem != null;
    if (hasPaths && hasPem) {
      throw ArgumentError('客户端证书材料只能给文件路径或 PEM 其中一种');
    }
    if (hasPem && (clientCertificatePem == null || clientKeyPem == null)) {
      throw ArgumentError('客户端证书 PEM 与私钥 PEM 必须成对提供');
    }
  }

  /// 期望的服务端证书 DER（base64，由配对阶段取得）。
  final String _expectedDerBase64;

  /// 客户端证书链 PEM 路径；为空表示不出示客户端证书（负向用例）。
  final String? _clientCertificateChainPath;

  /// 客户端私钥 PEM 路径；与证书链成对出现。
  final String? _clientPrivateKeyPath;

  /// 客户端证书 PEM 正文（配对档案形态：不落独立文件，直接进 SecurityContext）。
  final String? _clientCertificatePem;

  /// 客户端私钥 PEM 正文（同上）。
  final String? _clientKeyPem;

  /// 建立并配置 [HttpClient]。
  HttpClient createHttpClient() {
    // withTrustedRoots: false —— 不借系统信任库，信任只来自下面的 DER 固定
    final context = SecurityContext(withTrustedRoots: false);
    final certPath = _clientCertificateChainPath;
    final keyPath = _clientPrivateKeyPath;
    final certPem = _clientCertificatePem;
    final keyPem = _clientKeyPem;
    if (certPath != null && keyPath != null) {
      context.useCertificateChain(certPath);
      context.usePrivateKey(keyPath);
    } else if (certPem != null && keyPem != null) {
      // 内存形态：档案里直接存 PEM，免去「私钥落两个文件还要管路径」的复杂度
      context.useCertificateChainBytes(utf8.encode(certPem));
      context.usePrivateKeyBytes(utf8.encode(keyPem));
    }
    final client = HttpClient(context: context)
      ..connectionTimeout = const Duration(seconds: 10);
    // 只认 DER 等值：既覆盖「自签证书不在系统信任库」，也使固定失败的握手被拒
    client.badCertificateCallback = (cert, host, port) {
      return base64Encode(cert.der) == _expectedDerBase64;
    };
    return client;
  }

  /// 发起一次 GET；握手失败（含固定不匹配、服务端要求证书）直接抛异常。
  Future<PinnedTlsResponse> get(Uri uri) async {
    final client = createHttpClient();
    try {
      final request = await client.getUrl(uri);
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      return PinnedTlsResponse(statusCode: response.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }
}
