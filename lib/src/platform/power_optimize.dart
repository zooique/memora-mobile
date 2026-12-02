/// 电池优化豁免 / 应用设置直达的平台通道（Android only）。
///
/// 通道名与方法名的唯一真源 = `MainActivity.kt` 的 `companion object`
/// （两侧同批改，漂移会在真机上以 `MissingPluginException` / `notImplemented` 暴露）。
/// 卡片文案与交互真源 = `settings_page.dart` 的「后台保活」卡，本层不放 UI 文案。
///
/// 为什么单独一层：豁免查询是异步系统调用、可能失败（OEM 裁剪 / 非 Android），
/// 调用方需要统一的降级语义（null = 未知），不该每个调用点各写一遍 try/catch。
library;

import 'package:flutter/services.dart';

/// 电池豁免状态查询结果。
enum BatteryExemptionStatus {
  /// 已豁免（系统不会因电池策略杀后台连接）。
  exempt,

  /// 未豁免（后台连接可能被系统限制）。
  notExempt,

  /// 无法查询（非 Android / API < 23 / OEM 裁剪）：调用方引导用户手动检查。
  unknown,
}

/// 与 `MainActivity.kt` 对话的静态门面（无状态，不需要实例）。
final class PowerOptimize {
  PowerOptimize._();

  /// 通道名（与 Kotlin 侧同值）。
  static const MethodChannel _channel = MethodChannel('zooique.memora/power');

  /// 查询本应用当前的电池豁免状态（失败一律降级 [BatteryExemptionStatus.unknown]）。
  static Future<BatteryExemptionStatus> status() async {
    try {
      final bool? ignoring = await _channel.invokeMethod<bool>(
        'isIgnoringBatteryOptimizations',
      );
      if (ignoring == null) return BatteryExemptionStatus.unknown;
      return ignoring
          ? BatteryExemptionStatus.exempt
          : BatteryExemptionStatus.notExempt;
    } on PlatformException {
      return BatteryExemptionStatus.unknown;
    } on MissingPluginException {
      // 非 Android（桌面测试环境）：没有这个通道，按「未知」降级
      return BatteryExemptionStatus.unknown;
    }
  }

  /// 弹系统对话框请求豁免；`false` = 拉不起系统对话框（调用方改引导「打开应用设置」）。
  static Future<bool> requestIgnore() =>
      _invoke('requestIgnoreBatteryOptimizations');

  /// 打开本应用的系统设置页（OEM 自启 / 后台策略多在此页）。
  static Future<bool> openAppSettings() => _invoke('openAppSettings');

  /// 统一的 bool 调用：任何通道失败都按「没办成」回 false，不让异常上抛到 UI。
  static Future<bool> _invoke(String method) async {
    try {
      return await _channel.invokeMethod<bool>(method) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
