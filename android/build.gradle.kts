// ── 镜像策略开关（与 settings.gradle.kts 同口径）──────────────────────────────────
// 未设置 / cn：优先阿里云镜像（国内网络必需）；global：官方仓库在前（CI runner 用）。
val useChinaMirror: Boolean =
    (System.getenv("GRADLE_MIRROR") ?: "cn").lowercase() != "global"

allprojects {
    repositories {
        // 国内镜像优先（同 settings.gradle.kts：google / mavenCentral 直连不通）
        if (useChinaMirror) {
            maven { url = uri("https://maven.aliyun.com/repository/google") }
            maven { url = uri("https://maven.aliyun.com/repository/public") }
        }
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
