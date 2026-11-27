/// mTLS 冒烟用例清单（唯一真源）
///
/// 执行器 `tool/mtls_smoke.dart` 与编排器 `tool/check_mtls.dart` 都从这里取用例：
/// 若各写一份，新增用例时改了执行器判据却漏改编排器 ⇒ 一键校验静默不跑新用例
/// （「闸门有实现 ≠ 会跑」）。用例名与判据同处登记，改一处即两消费者同步。
library;

/// 负向用例期望的 TLS 错误码前缀（只断言前缀：BoringSSL 的 `file:line` 随 SDK 漂移）。
const Map<String, String> expectedErrorCodes = {
  'wrong-pin': 'CERTIFICATE_VERIFY_FAILED',
  'no-client-cert': 'TLSV1_ALERT_CERTIFICATE_REQUIRED',
};

/// 全部用例名，按执行顺序（先跑 ok 基线，再跑负向）。
/// 用 getter 而非 const：Dart 的 const 表达式不能访问 `Map.keys`；
/// 真源仍是 `expectedErrorCodes`，新增负向用例只改那一处，这里自动跟随。
List<String> get cases => ['ok', ...expectedErrorCodes.keys];
