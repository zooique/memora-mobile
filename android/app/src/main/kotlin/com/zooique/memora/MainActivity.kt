// Android 宿主入口（Flutter 标准壳，无自定义逻辑）。
//
// 包名与 `android/app/build.gradle.kts` 的 namespace / applicationId 必须一致：
// 模板默认的 `com.example.*` 不能上架，也会在多设备调试时与其他示例应用冲突。
package com.zooique.memora

import io.flutter.embedding.android.FlutterActivity

/**
 * Flutter 引擎承载 Activity（无自定义生命周期逻辑）。
 */
class MainActivity : FlutterActivity()
