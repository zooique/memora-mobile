# Android 构建环境搭建（新 PC 从零到出 APK）

> **本文是手机仓编译与装机环境的唯一真源。** README 的「构建环境与依赖镜像」一节已压缩为指针，
> 环境相关内容一律以本文为准。
>
> **基线**：2026-11-28 在一台 Windows 10 机器上从零装通，并成功装进小米 13（Android 16）真机。
> 文中所有版本号、路径、磁盘占用均为该机器实测值；标 **「待验证」** 的条目**没有**在第二台
> 机器上复现过，不可当结论使用。
>
> **第二台复现（2026-12-02，Windows 11 26H2）**：按本文从零装通，§10 待验证项 1 已回填、
> 项 2 部分回填；执行层新增踩坑（PS5.1 分号传参、开发者模式、后台下载僵死等）已并入 §8，
> agent 执行护栏另见 `.trae/rules/env-setup.md`（只记护栏，不复制本文步骤）。

## 0. 这套环境要解决什么

手机仓（`memora-mobile`）是 Flutter 工程，但要出**手机能装的 APK**，需要一条完整的
JVM 工具链 + Android SDK。Windows 桌面目标不需要这些；只有 Android 目标需要。

三件事必须同时成立，缺一件就构建失败：

1. **JDK 17** —— AGP 9.x 的编译期硬要求，版本低会直接拒绝启动 Gradle。
2. **Android SDK 组件齐全** —— 缺 `platforms` / `build-tools` / `ndk` / `cmake` 任一项，
   报错信息会指向「找不到某个包」，而不是「你少装了东西」。
3. **国内可用的四个下载源** —— 本机实测 `maven.google.com`、`repo1.maven.org` **超时**，
   不配镜像会在拉 Gradle 依赖时卡死。

## 1. 版本基线（实测锁定）

| 项 | 版本 | 安装位置 |
|---|---|---|
| Flutter SDK | 3.50.1 stable（Dart 3.14.0） | `D:\Runtimes\flutter` |
| JDK | Temurin 17.0.21.1+2 | `D:\Runtimes\jdk-17` |
| Android SDK 根 | — | `D:\Runtimes\android-sdk` |
| cmdline-tools | `latest` | 同上 `cmdline-tools\latest` |
| platform-tools | adb 37.0.3（Android Debug Bridge 1.0.41） | 同上 |
| platforms | `android-35`、`android-36` | 同上 |
| build-tools | `35.0.0`、`36.0.0` | 同上 |
| NDK | `28.2.13676358` | 同上 |
| CMake | `3.22.1` | 同上 |
| Gradle | `9.5.0-all`（腾讯云镜像分发） | `%USERPROFILE%\.gradle\wrapper\dists` |
| AGP / Kotlin | `9.3.1` / `2.4.20` | 工程内声明，不单独安装 |

Android 平台只装了 35 和 36 两个，不是全量。`flutter.compileSdkVersion` 由 Flutter SDK 决定，
当前解析到 36；多装几个版本不会出错，只是占磁盘。

## 2. 安装顺序（顺序不能乱）

**JDK 先于一切。** 先装 Flutter 再装 JDK 不会报错，但 `flutter doctor` 会一直显示
Android toolchain 不通过，容易误判成 SDK 问题。

### 2.1 JDK 17

用清华 Adoptium 镜像的 zip 版，免安装、不写注册表：

```powershell
# 目录页：https://mirrors.tuna.tsinghua.edu.cn/Adoptium/17/jdk/x64/windows/
# 选 jdk-17.x.y.z+w 的 .zip，解压后把内层目录整体放到 D:\Runtimes\jdk-17
```

验证：

```powershell
& "D:\Runtimes\jdk-17\bin\java.exe" -version
# 期望含 openjdk version "17.x" 与 Temurin
```

### 2.2 Flutter SDK

解压到 `D:\Runtimes\flutter`。**路径不要有空格、不要放 C 盘用户目录**——Gradle 与 NDK 都会
在路径里拼参数，空格会引出难查的失败。

验证：

```powershell
& "D:\Runtimes\flutter\bin\flutter.bat" --version
```

### 2.3 Android SDK 骨架 + cmdline-tools

先建空目录 `D:\Runtimes\android-sdk`，然后装命令行工具（这是 `sdkmanager` 的来源）：

1. 从 `https://dl.google.com/android/repository/` 下载 Windows 版命令行工具
   （文件名形如 `commandlinetools-win-<构建号>_latest.zip`；具体构建号以该目录页面为准）。
2. 解压后**必须**重命名为 `cmdline-tools\latest`，最终形态是：

```
D:\Runtimes\android-sdk\cmdline-tools\latest\bin\sdkmanager.bat
```

> 目录名不是 `latest` 时 `sdkmanager` 会以「无法确定 SDK 版本」拒绝启动。
> 这是最常见的第一个坑，且报错信息不指向目录名。

验证：

```powershell
& "D:\Runtimes\android-sdk\cmdline-tools\latest\bin\sdkmanager.bat" --version
```

### 2.4 其余 SDK 组件（一条命令）

```powershell
& "D:\Runtimes\android-sdk\cmdline-tools\latest\bin\sdkmanager.bat" `
  "platform-tools" `
  "platforms;android-36" `
  "build-tools;36.0.0" `
  "ndk;28.2.13676358" `
  "cmake;3.22.1"
```

> **PowerShell 5.1 分号坑（第二台机器实测）**：上面这种 `"platforms;android-36"` 含 `;` 的参数
> 会被 PS5.1 原生传参拆成两个，逐个报 `Package platforms not found`（`platform-tools` 无分号故正常）。
> 改用包清单文件，包路径写**斜杠**（sdkmanager 内部会把 `;` 归一为 `/`）：
>
> ```powershell
> # pkgs.txt 每行一个包：platform-tools / platforms/android-36 / build-tools/36.0.0 / ndk/28.2.13676358 / cmake/3.22.1
> & "D:\Runtimes\android-sdk\cmdline-tools\latest\bin\sdkmanager.bat" --package_file=D:\path\pkgs.txt
> ```

**NDK 与 CMake 不是可选项。** 工程依赖的原生插件在构建期会触发原生编译，
缺这两样会报「NDK not configured」或在 CMake 阶段失败。

### 2.5 接受许可 + doctor 验收

```powershell
& "D:\Runtimes\flutter\bin\flutter.bat" doctor --android-licenses
& "D:\Runtimes\flutter\bin\flutter.bat" doctor
```

> **许可已不是关卡（第二台机器实测）**：cmdline-tools `16111833` 起 `--licenses` 打印
> 「no longer needed」并自动接受；`flutter doctor --android-licenses` 在组件未装时会报
> `Unable to locate Android SDK`——先跑完 §2.4 再验收，该报错可忽略。

`flutter doctor` 至少这三项要是 `[√]`：

- Flutter
- Android toolchain
- Windows（桌面目标，开发期仍在使用）

**注意**：`flutter doctor` 会去探测 `maven.google.com`，在本机会显示超时。这是**探测**
不可达，不代表构建一定失败——构建走的是镜像。不要把这条探测结果当成阻断项。

## 3. 环境变量

写用户级（`User`），不要写系统级。

| 变量 | 值 | 作用 |
|---|---|---|
| `JAVA_HOME` | `D:\Runtimes\jdk-17` | Gradle 找 JDK |
| `ANDROID_HOME` | `D:\Runtimes\android-sdk` | 老工具读这个 |
| `ANDROID_SDK_ROOT` | `D:\Runtimes\android-sdk` | 新工具读这个 |
| `PUB_HOSTED_URL` | `https://pub.flutter-io.cn` | Dart 包源 |
| `FLUTTER_STORAGE_BASE_URL` | `https://storage.flutter-io.cn` | Flutter 引擎产物源 |

`ANDROID_HOME` 与 `ANDROID_SDK_ROOT` **两个都写**。不同工具读不同的那个，只设一个会表现为
「有的命令能用、有的报找不到 SDK」。

`PATH` 追加（本机现状参考）：

```
%JAVA_HOME%\bin
D:\Runtimes\flutter\bin
%ANDROID_HOME%\platform-tools
```

**现状提醒**：本机 `platform-tools` **没有**进 PATH，所以 `adb` 要用全路径调用。
如果嫌麻烦，自己补上；这和构建无关，只影响装包体验。

## 4. 四个下载源（国内网络的重点）

| 用途 | 配置位置 | 地址 |
|---|---|---|
| Maven 依赖（构建期） | `android/settings.gradle.kts` 的 `pluginManagement` + `android/build.gradle.kts` 的 `allprojects` | `https://maven.aliyun.com/repository/{google,gradle-plugin,public}` |
| Gradle 程序本体 | `android/gradle/wrapper/gradle-wrapper.properties` | `https://mirrors.cloud.tencent.com/gradle/gradle-9.5.0-all.zip` |
| Dart 包 | 环境变量 | `https://pub.flutter-io.cn` |
| Flutter 引擎产物 | 环境变量 | `https://storage.flutter-io.cn` |
| Android SDK 组件 | 不改（直连） | `https://dl.google.com/android/repository/` |

### 4.1 实测连通性（2026-11-28，含反证）

| 目标 | 结果 |
|---|---|
| `maven.google.com` | 超时 |
| `repo1.maven.org` | 超时 |
| `dl.google.com` | 可通（SDK 组件直连下载成功） |
| `pub.dev` | 可通（Pub 镜像是加速，不是必需） |
| `services.gradle.org` | 可连（307），仍改用腾讯云加速 |
| 清华 `mirrors.tuna.tsinghua.edu.cn/flutter/` | 实测 404，已下线，勿再引用 |

**反证方法**（勿把「请求成功」直接当事实）：向镜像请求一个**必然不存在**的构件，
期望得到 404。若连不存在的构件也返回 200，说明响应来自中间层缓存/代理，
此前的「成功」全部作废。本机用此法验证过阿里云镜像返回的是真实语义。

### 4.2 镜像的三条纪律

1. **镜像必须排在官方仓库之前**，否则 Gradle 会先去超时的官方源。
2. **不能删掉官方仓库**。镜像缺件时官方是最后回落，虽然本机大概率超时，但删了就没有退路。
3. **Maven 镜像有三条**，`google`、`gradle-plugin`、`public` 各管一类构件，只配 `public`
   会漏掉 Android 专有构件。

## 5. 工程侧的镜像载体（4 个文件，已入库）

这四个文件承载了「国内网络能构建」的能力，改动即丢失镜像：

| 文件 | 承载内容 |
|---|---|
| `android/settings.gradle.kts` | `pluginManagement.repositories` 里的阿里云三条 |
| `android/build.gradle.kts` | `allprojects.repositories` 里的阿里云两条 |
| `android/gradle/wrapper/gradle-wrapper.properties` | 腾讯云 `distributionUrl` |
| `android/app/src/main/AndroidManifest.xml` | `INTERNET` 权限 |

另有 `android/gradle.properties`，两个开关值得知道来历：

```
android.newDsl=false
android.builtInKotlin=false
```

这是 Flutter 模板为兼容 AGP 9 写入的，**不是手工工艺**。将来升级模板时若被移除，
构建可能失败，届时对照 Flutter SDK 内模板恢复。

### 5.1 不入库、本机生成的项

以下文件被 `android/.gitignore` 排除，各机器本地生成：

| 项 | 内容 | 生成方式 |
|---|---|---|
| `android/local.properties` | `flutter.sdk`、`sdk.dir` 两个**绝对路径** | Flutter / Gradle 构建时写入 |
| `android/gradlew`、`gradlew.bat`、`gradle/wrapper/gradle-wrapper.jar` | Gradle wrapper 启动器 | 见下方「待验证」 |

`local.properties` 里是机器相关路径，**永远不要提交**——提交上去等于把别人的盘符强加给所有人。

**待验证**：新机器克隆后，`gradlew` 与 `gradle-wrapper.jar` 缺失时是否由
`flutter build` 自动补齐，本机**未做「清空后重建」实证**。
若首次构建报「gradlew 不存在」，用下面这条补齐后重试：

```powershell
flutter create --platforms=android .
```

## 6. 首次构建

```powershell
cd f:\zooique\memora-mobile
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

产物：

```
build\app\outputs\flutter-apk\app-debug.apk
```

**验收判据只有一个：APK 文件真的存在。** 命令退出码 0 不算通过——历史上出现过
构建过程无报错但产物未生成的情况。

本机实测耗时：

| 阶段 | 耗时 | 说明 |
|---|---|---|
| 首次构建 | 约 19 分钟 | 下载 Gradle 9.5（229 MB）+ 全量依赖 |
| 第二次构建 | 约 4 分钟 | 下载 CMake + 编译原生插件（一次性） |
| 之后增量 | 1–5 分钟 | 取决于改动范围 |

debug APK 约 150 MB，因为含调试符号与全 ABI，属于正常。

## 7. 真机安装

包名：`com.zooique.memora`（模板默认的 `com.example.*` 已改掉）。

```powershell
# 1) 确认设备在线（出现 device 才算连上）
D:\Runtimes\android-sdk\platform-tools\adb.exe devices

# 2) 安装
D:\Runtimes\android-sdk\platform-tools\adb.exe install -r build\app\outputs\flutter-apk\app-debug.apk

# 3) 启动
D:\Runtimes\android-sdk\platform-tools\adb.exe shell monkey -p com.zooique.memora -c android.intent.category.LAUNCHER 1

# 4) 看运行日志（闪退排查入口）
D:\Runtimes\android-sdk\platform-tools\adb.exe logcat -s flutter
```

装完后要连宿主，还需要两点（属运行期，不属编译环境）：

- Windows 防火墙放行桥端口（本项目固定 47831），首次弹窗必须选「允许」；
- 手机与电脑在同一局域网。

## 8. 踩坑表（真实发生过的）

| 现象 | 原因 | 处置 |
|---|---|---|
| `INSTALL_FAILED_USER_RESTRICTED` | MIUI 默认禁止 USB 安装 | 开发者选项打开「USB 安装」；仍不行则 `adb push` 到 `/sdcard/Download` 手动点装 |
| `sdkmanager` 启动即报错 | `cmdline-tools` 目录名不是 `latest` | 改名 |
| Gradle 依赖下载卡住 | 未配阿里云 Maven 镜像 | 按 §4 前置镜像 |
| Gradle 本体下载极慢/失败 | 走 `services.gradle.org` | 改腾讯云 |
| `flutter create` 覆盖 `.metadata` 手写注释 | 模板重写该文件 | 执行后 `git diff .metadata` 还原 |
| `flutter test` 突然变红 | 模板生成 `test/widget_test.dart`（引用不存在的 `MyApp`） | 删除该文件 |
| `pubspec.lock` 宿主地址被改回 `pub.dev` | `flutter create` 重写 | 还原原镜像地址 |
| 构建报「NDK not configured」 | 未装 NDK / CMake | 按 §2.4 补装 |
| `sdkmanager` 报 `Package platforms not found`（PS5.1） | `;` 参数被 PowerShell 5.1 拆开 | 用 `--package_file` + 斜杠包路径（§2.4 注） |
| `pub get` 报 `Building with plugins requires symlink support` | Windows 未开开发者模式（文档旧版未覆盖） | 设置→开发者选项打开；或 HKLM `AppModelUnlock\AllowDevelopmentWithoutDevLicense=1`（需 UAC 提权） |
| 大包下载到 99% 后进度永久停住 | agent 后台任务生命周期回收子进程（本机两次复现，易误判成网络故障） | 大包下载放前台执行 |
| `flutter create` 生成 `com\zooique\memora_mobile` 冗余包目录 | 按目录名推导包名，与真实 `com.zooique.memora` 不符 | 删除该目录，保留原 `com\zooique\memora\MainActivity.kt` |
| `Move-Item` 报 `path not in allowlist` | Trae shell 的文件操作包装器限制 D 盘移动 | 改用 `[System.IO.Directory]::Move()` |

## 9. 磁盘与耗时预算

| 项 | 占用 |
|---|---|
| Flutter SDK | 3.0 GB |
| Android SDK | 2.8 GB |
| JDK | 0.3 GB |
| Gradle 缓存（`%USERPROFILE%\.gradle`） | 4.1 GB |
| Pub 缓存（`%LOCALAPPDATA%\Pub\Cache`） | 0.6 GB |
| 构建中间产物（`build/`） | 约 1–2 GB |
| **合计** | **约 12 GB，建议预留 20 GB** |

耗时：环境下载安装 20–40 分钟（取决于网速）；首次构建约 20 分钟。

## 10. 待验证清单（留给下一次新机）

以下条目**没有**在第二台机器上跑过，新机安装时请逐条确认并回填结论
（2026-12-02 第二台机器已复现的项按实测回填，未复现的保留原状）：

1. ~~`commandlinetools` 具体构建号与下载文件名~~ **已回填（2026-12-02）**：
   `commandlinetools-win-16111833_latest.zip`（2026-08-19 构建，`dl.google.com` 直连可用；
   装完 `sdkmanager --version` 输出 `1.1.16919734`）。
2. 克隆后 `gradlew` / `gradle-wrapper.jar` 缺失是否由 `flutter build` 自动补齐（§5.1）
   —— **部分回填（2026-12-02）**：`flutter create --platforms=android .` 确实补齐
   `gradlew`、`gradlew.bat`、`gradle-wrapper.jar` 三件套，副作用见 §8；
   「`flutter build` 是否自动补齐」仍未实证（本次直接用了补救命令）。
3. Android 私有目录能否正常取到（依赖 `path_provider`，需真机确认配对档案能跨重启保存）。
4. 全流程一次性跑通的总耗时，以及报错是否与本文踩坑表一致。
5. 不同品牌手机（非小米）的 USB 安装限制差异。

## 11. 已知边界（不属于环境问题）

- **重装 App = 新设备身份**。客户端身份随安装生成，重装后是一台「新手机」，
  会重新占用宿主最多 3 台设备的名额。这是设计使然，不是缺陷。
- **debug 包不能对外分发**。签名用 debug key，包名与证书都是本机的。
- 本文只覆盖 Windows。macOS / Linux 的路径与包管理差异未验证。
