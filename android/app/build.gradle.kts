import java.util.Properties

plugins {
    id("com.android.application")
    kotlin("android")
    kotlin("kapt")
    id("org.jetbrains.kotlin.plugin.compose")
}
// Keep these SDK artifacts aligned with Robolectric and the @Config SDKs in host tests.
// Separate configurations retain every SDK version instead of selecting only the newest.
val robolectricSdkJars = listOf(
    "9-robolectric-4913185-2-i7", // API 28
    "14-robolectric-10818077-i7", // API 34
    "15-robolectric-13954326-i7", // API 35
).map { version ->
    configurations.detachedConfiguration(dependencies.create("org.robolectric:android-all-instrumented:$version")).apply {
        isTransitive = false
    }
}
val robolectricSdkDirectory = layout.buildDirectory.dir("robolectric-sdks")
val prepareRobolectricSdks = tasks.register<Sync>("prepareRobolectricSdks") {
    from(robolectricSdkJars)
    into(robolectricSdkDirectory)
}
val signingProperties = Properties().apply {
    rootProject.file("signing.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
}
fun signingValue(key: String, env: String) = System.getenv(env) ?: signingProperties.getProperty(key)
val releaseStore = signingValue("storeFile", "POCKET_KEYSTORE")
val huaweiAppId = providers.gradleProperty("pocketHuaweiAppId").orElse(providers.environmentVariable("POCKET_HUAWEI_APP_ID")).orElse("").get()
require(huaweiAppId.isEmpty() || huaweiAppId.matches(Regex("[0-9]{4,32}"))) { "Invalid Huawei App ID" }
val huaweiManifest = layout.buildDirectory.file("generated/pocketHuawei/AndroidManifest.xml")
val generateHuaweiManifest = tasks.register("generatePocketHuaweiManifest") {
    inputs.file("src/main/AndroidManifest.xml"); inputs.file("src/huawei/AndroidManifest.xml")
    outputs.file(huaweiManifest)
    doLast {
        val source = file("src/main/AndroidManifest.xml").readText()
        val overlay = file("src/huawei/AndroidManifest.xml").readText().substringAfter("<application>").substringBefore("</application>")
        huaweiManifest.get().asFile.apply { parentFile.mkdirs(); writeText(source.replace("</application>", "$overlay</application>")) }
    }
}
val pocketDemo = providers.gradleProperty("pocketDemo").orNull == "true"
androidComponents.beforeVariants { if (pocketDemo && it.buildType != "debug") it.enable = false }
android {
    namespace = "dev.codexpocket.app"
    testBuildType = providers.gradleProperty("pocketTestBuildType").orElse("debug").get().also {
        require(it in setOf("debug", "release"))
    }
    compileSdk = 36
    defaultConfig {
        // An isolated instrumented build must not replace the user's paired app.
        applicationId = providers.gradleProperty("pocketApplicationId").orElse("dev.codexpocket.app").get().also {
            require(it in setOf("dev.codexpocket.app", "dev.codexpocket.app.qa", "dev.codexpocket.app.qa20261117"))
        }
        minSdk = 28
        targetSdk = 36
        versionCode = 101
        versionName = "1.0.11"
        buildConfigField("String", "POCKET_BUILD_ID", "\"${providers.environmentVariable("POCKET_BUILD_ID").orElse("development").get().also { require(it.matches(Regex("[A-Za-z0-9._-]{1,96}"))) }}\"")
        buildConfigField("String", "HUAWEI_APP_ID", "\"$huaweiAppId\"")
        manifestPlaceholders["pocketHuaweiAppId"] = huaweiAppId
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    signingConfigs {
        if (!releaseStore.isNullOrBlank()) create("production") {
            storeFile = rootProject.file(releaseStore)
            storePassword = signingValue("storePassword", "POCKET_STORE_PASSWORD")
            keyAlias = signingValue("keyAlias", "POCKET_KEY_ALIAS")
            keyPassword = signingValue("keyPassword", "POCKET_KEY_PASSWORD")
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            if (!releaseStore.isNullOrBlank()) signingConfig = signingConfigs.getByName("production")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        // The release as it ships, signed with the debug key: it installs over the isolated QA package and keeps its pairing.
        create("qa") {
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += "release"
        }
    }
    buildFeatures { compose = true; buildConfig = true }
    if (pocketDemo) {
        require(huaweiAppId.isEmpty() && defaultConfig.applicationId == "dev.codexpocket.app")
        buildTypes.getByName("debug").applicationIdSuffix = ".demo"
        sourceSets.getByName("main").manifest.srcFile("src/demo/AndroidManifest.xml")
        sourceSets.getByName("debug").java.srcDir("src/demo/java")
    }
    // Built from locked sources by scripts/build-p2p-product.ps1. Never load from downloads.
    sourceSets.getByName("main").jniLibs.srcDir(rootProject.file("../.local/p2p/product-libs"))
    // A local SSH runtime build must not silently enter ordinary APKs. Phone Linux uses the on-demand bootstrap below.
    // Keep explicitly supplied asset directories usable; pocketLinuxRuntime=false also disables that opt-in.
    val executionRuntimeAssets = providers.gradleProperty("pocketExecutionRuntimeAssets").orNull
    val bundleLinuxRuntime = providers.gradleProperty("pocketLinuxRuntime").orNull?.toBooleanStrict() ?: (executionRuntimeAssets != null)
    if (bundleLinuxRuntime) sourceSets.getByName("main").assets.srcDir(
        executionRuntimeAssets?.let(::file) ?: rootProject.file("../.local/execution-runtime/assets"))
    // The on-device variant: a directory staged by scripts/android-native (fetch_official.py, package_agent.py).
    // Android starts the native PRoot/bootstrap from extracted libraries; PRoot loads downloaded Linux ELF.
    providers.gradleProperty("pocketOnDeviceRuntime").orNull?.let { staged ->
        val libraries = file(staged).resolve("jniLibs")
        require(libraries.isDirectory) { "pocketOnDeviceRuntime has no jniLibs directory" }
        sourceSets.getByName("main").jniLibs.srcDir(libraries)
        val assets = file(staged).resolve("assets")
        require(assets.resolve("phone-linux").isDirectory) { "pocketOnDeviceRuntime has no phone Linux environment assets" }
        val selectedAbis = providers.gradleProperty("pocketOnDeviceAbis").orNull?.split(',')
            ?: libraries.listFiles().orEmpty().filter { it.isDirectory }.map { it.name }
        val downloadable = selectedAbis.any { assets.resolve("phone-linux/$it/download.json").isFile }
        if (downloadable) {
            selectedAbis.forEach { abi ->
                val metadata = assets.resolve("phone-linux/$abi")
                require(metadata.resolve("manifest.json").isFile && metadata.resolve("download.json").isFile) {
                    "On-demand phone runtime requires signed manifest.json and download.json for $abi"
                }
                require(!metadata.resolve("rootfs.zip").exists()) { "On-demand phone runtime must not package rootfs.zip" }
                listOf("libcodex.so", "libcodex-code-mode-host.so", "libpocket-agent.so", "libpocket-runtime-host.so", "libpocket-runtime-manifest.so").forEach { name ->
                    require(!libraries.resolve("$abi/$name").exists()) { "Downloaded phone ELF must not be packaged in the APK: $abi/$name" }
                }
                listOf("libproot.so", "libproot-loader.so", "libtalloc.so", "libandroid-shmem.so").forEach { name ->
                    require(libraries.resolve("$abi/$name").isFile) { "Missing phone bootstrap: $abi/$name" }
                }
            }
        }
        sourceSets.getByName("main").assets.srcDir(assets)
        packaging.jniLibs.useLegacyPackaging = true
        packaging.jniLibs.keepDebugSymbols += "**/lib*.so"
        providers.gradleProperty("pocketOnDeviceAbis").orNull?.let { defaultConfig.ndk.abiFilters += it.split(',') }
    }
    if (huaweiAppId.isNotBlank()) sourceSets.getByName("main") {
        java.srcDir("src/huawei/java")
        manifest.srcFile(huaweiManifest)
    }
    testOptions {
        unitTests.isIncludeAndroidResources = true
        unitTests.all {
            // Gradle resolves and caches SDKs before testing; Robolectric never downloads mid-test.
            it.dependsOn(prepareRobolectricSdks)
            it.systemProperty("robolectric.dependency.dir", robolectricSdkDirectory.get().asFile.absolutePath)
            // One JVM runs every class; what Robolectric keeps between them outgrew the default 512 MB at about 2,500 tests.
            it.maxHeapSize = "2g"
        }
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
    packaging { resources.excludes += setOf("/META-INF/{AL2.0,LGPL2.1}", "/META-INF/{LICENSE,NOTICE}.md", "/META-INF/versions/9/OSGI-INF/MANIFEST.MF") }
}
if (huaweiAppId.isNotBlank()) tasks.named("preBuild") { dependsOn(generateHuaweiManifest) }
kapt { arguments { arg("room.schemaLocation", "$projectDir/schemas") } }
dependencies {
    if (huaweiAppId.isNotBlank()) implementation("com.huawei.hms:push:6.13.0.301")
    implementation(project(":wire"))
    implementation(platform("androidx.compose:compose-bom:2025.10.01"))
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.9.4")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.4")
    implementation("androidx.lifecycle:lifecycle-process:2.9.4")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.animation:animation")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("io.github.kyant0:backdrop:1.0.0")
    debugImplementation("androidx.compose.ui:ui-tooling")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
    implementation("androidx.room:room-runtime:2.7.2")
    implementation("androidx.room:room-ktx:2.7.2")
    kapt("androidx.room:room-compiler:2.7.2")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    implementation("io.noties.markwon:core:4.6.2")
    implementation("io.noties.markwon:ext-tables:4.6.2")
    implementation("io.noties.markwon:inline-parser:4.6.2")
    implementation("ru.noties:jlatexmath-android:0.2.0")
    implementation("io.noties.markwon:syntax-highlight:4.6.2") { exclude(group = "org.jetbrains", module = "annotations-java5") }
    implementation("io.noties:prism4j:2.0.0") { exclude(group = "org.jetbrains", module = "annotations-java5") }
    kapt("io.noties:prism4j-bundler:2.0.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.17")
    testImplementation("androidx.compose.ui:ui-test-junit4")
    // Fixtures only: the app itself draws nothing with Material.
    testImplementation("androidx.compose.material3:material3")
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation(platform("androidx.compose:compose-bom:2025.10.01"))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.compose.material3:material3")
}
