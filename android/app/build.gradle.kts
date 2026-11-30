import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ── Release 签名配置（fail-closed：拿不到签名就让 release 构建失败，绝不静默回落 debug）──
//
// 取值来源两选一，key.properties 优先：
//   ① 本地：android/key.properties（已在 .gitignore，不入仓；keystore 本体放仓库外）；
//   ② CI：环境变量（workflow 把 Secret 还原成 keystore 文件后注入路径与口令）。
// 为什么要 fail-closed：debug 签名的包每台机器不同、无法长期升级；若「找不到正式配置就
// 悄悄用 debug」，发布链会产出用户装不上下一个版本的包，且 CI 全绿——错得无声。

/// android/key.properties 的路径（注意是 android/ 根，不是 app/ 下）
val keystorePropertiesFile = rootProject.file("key.properties")

/// 已读取的本地签名属性；文件不存在时保持空表，交给下面的环境变量回落
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        FileInputStream(keystorePropertiesFile).use { load(it) }
    }
}

/// 先读 key.properties 再读环境变量；空白值一律视为「未配置」
fun signingValue(propertyKey: String, envKey: String): String? =
    keystoreProperties.getProperty(propertyKey)?.takeIf { it.isNotBlank() }
        ?: System.getenv(envKey)?.takeIf { it.isNotBlank() }

/// keystore 文件路径（本地为绝对路径，或相对 android/ 的路径；CI 为 $RUNNER_TEMP 下的绝对路径）
val releaseStoreFilePath: String? = signingValue("storeFile", "ANDROID_KEYSTORE_PATH")
/// keystore 口令
val releaseStorePassword: String? = signingValue("storePassword", "ANDROID_STORE_PASSWORD")
/// key 别名
val releaseKeyAlias: String? = signingValue("keyAlias", "ANDROID_KEY_ALIAS")
/// key 口令
val releaseKeyPassword: String? = signingValue("keyPassword", "ANDROID_KEY_PASSWORD")

/// 四项齐全才算「配置了正式签名」；缺任一项即未配置
val hasReleaseSigning = listOf(
    releaseStoreFilePath,
    releaseStorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
).all { it != null }

android {
    namespace = "com.zooique.memora"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.zooique.memora"
        // 版本号一律来自 pubspec.yaml 的 `version:`（name+build），禁止在此手改：
        // 手工改号必然出现「新包 versionCode 比旧包小 → 覆盖安装失败」。
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        // 正式签名配置；未配置时字段留空，由下面的 taskGraph 闸挡住 release 构建
        create("release") {
            if (hasReleaseSigning) {
                // rootProject.file 同时支持绝对路径与相对 android/ 的路径
                storeFile = rootProject.file(releaseStoreFilePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // 不再回落到 debug 签名：签名缺失时由下方校验显式失败
            signingConfig = signingConfigs.getByName("release")
        }
    }

    lint {
        // AGP 9.3.1 的 CommentDetector 在 JDK 17 下会抛 NoSuchMethodError（java.util.List.removeLast，
        // 该 API 到 JDK 21 才进 java.util.List）⇒ release 的 lintVitalAnalyze 崩在依赖的 Java 文件上。
        // 只关这项检查不够（detector 仍会遍历文件），故 release 构建不跑 lintVital；
        // 这是规避 lint 工具自身 bug，不是掩盖本项目代码问题；日常 lint 仍可在 IDE / 手动任务里跑。
        checkReleaseBuilds = false
    }
}

// 只在真正要构建 release 产物时校验（`flutter run` / debug 构建不因缺 keystore 被误伤）。
gradle.taskGraph.whenReady {
    val buildingRelease = allTasks.any { it.name.contains("Release") }
    if (buildingRelease && !hasReleaseSigning) {
        throw GradleException(
            "Release 签名未配置：请在 android/key.properties 填写 " +
                "storeFile/storePassword/keyAlias/keyPassword，" +
                "或设置环境变量 ANDROID_KEYSTORE_PATH / ANDROID_STORE_PASSWORD / " +
                "ANDROID_KEY_ALIAS / ANDROID_KEY_PASSWORD。本构建不会回落到 debug 签名。",
        )
    }
    if (buildingRelease && !rootProject.file(releaseStoreFilePath!!).exists()) {
        throw GradleException("Release keystore 文件不存在：$releaseStoreFilePath")
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
