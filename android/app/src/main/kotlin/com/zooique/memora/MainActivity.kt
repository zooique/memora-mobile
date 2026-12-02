// Android 宿主入口：Flutter 标准壳 + 电池优化豁免引导的平台通道。
//
// 包名与 `android/app/build.gradle.kts` 的 namespace / applicationId 必须一致：
// 模板默认的 `com.example.*` 不能上架，也会在多设备调试时与其他示例应用冲突。
//
// 为什么手写 MethodChannel 而不是插件：电池豁免 / 应用设置直达**没有官方 Flutter 插件**，
// 且本能力只在 Android 存在（iOS 无对应概念、本仓只发 Android）——三个无状态方法，
// 独立插件的注册表与双端绑定维护面大于收益。Dart 侧唯一消费面是
// `lib/src/platform/power_optimize.dart`（通道名与方法名以本文件为准）。
package com.zooique.memora

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Flutter 引擎承载 Activity：生命周期无自定义逻辑；配置期挂载 [CHANNEL]。
 */
class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // 查询本应用是否已豁免电池优化；API < 23 无此概念 → null（调用方显示「请手动检查」）
                    METHOD_IS_IGNORING -> {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                            result.success(null)
                        } else {
                            val power = getSystemService(POWER_SERVICE) as PowerManager
                            result.success(power.isIgnoringBatteryOptimizations(packageName))
                        }
                    }
                    // 弹系统对话框请求豁免（需 Manifest 声明 REQUEST_IGNORE_BATTERY_OPTIMIZATIONS）
                    METHOD_REQUEST_IGNORE -> result.success(
                        startActivitySafely(
                            Intent(
                                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                Uri.parse("package:$packageName"),
                            ),
                        ),
                    )
                    // 打开本应用的系统设置页（各 OEM 的自启 / 后台策略入口多在此页）
                    METHOD_OPEN_APP_SETTINGS -> result.success(
                        startActivitySafely(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName"),
                            ),
                        ),
                    )
                    else -> result.notImplemented()
                }
            }
    }

    /// 启动设置类 Intent；Activity 不存在（个别 OEM 裁剪）如实回 false，不抛给调用方。
    private fun startActivitySafely(intent: Intent): Boolean = try {
        startActivity(intent)
        true
    } catch (e: ActivityNotFoundException) {
        false
    }

    companion object {
        /// 通道名（Dart 侧 `PowerOptimize` 同值；改名须两侧同批）。
        const val CHANNEL = "zooique.memora/power"

        const val METHOD_IS_IGNORING = "isIgnoringBatteryOptimizations"
        const val METHOD_REQUEST_IGNORE = "requestIgnoreBatteryOptimizations"
        const val METHOD_OPEN_APP_SETTINGS = "openAppSettings"
    }
}
