pluginManagement {
    // ── 镜像策略开关（给 CI 留后门，别把国内镜像写成唯一通路）────────────────────
    // 未设置 / cn：优先阿里云镜像（国内直连 maven.google.com / repo1.maven.org 不通）；
    // global：官方仓库排在最前（GitHub runner 不在国内网，访问阿里云反而更慢或不可达）。
    // 由 workflow 通过环境变量 GRADLE_MIRROR=global 切换；本地默认 cn，无需额外配置。
    // 注意：必须写在 pluginManagement 内部——该块会被单独编译，看不到脚本顶层的声明。
    val useChinaMirror: Boolean =
        (System.getenv("GRADLE_MIRROR") ?: "cn").lowercase() != "global"

    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        // 国内镜像优先（2026-11-28 实测：maven.google.com / repo1.maven.org 在本机不通）
        // 反证已验：不存在的构件在镜像上返回 404（不是中间商「什么都 200」的假应答）。
        // 保留官方仓库在后：镜像缺件时仍有机会回落到官方（本机大概率超时，但不会更差）。
        if (useChinaMirror) {
            maven { url = uri("https://maven.aliyun.com/repository/google") }
            maven { url = uri("https://maven.aliyun.com/repository/gradle-plugin") }
            maven { url = uri("https://maven.aliyun.com/repository/public") }
        }
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")
