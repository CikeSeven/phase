import groovy.json.JsonSlurper

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

fun findRustlsPlatformVerifierMavenDir(): File {
    val dependencyText = providers.exec {
        workingDir = rootProject.projectDir.parentFile
        commandLine(
            "cargo",
            "metadata",
            "--format-version",
            "1",
            "--filter-platform",
            "aarch64-linux-android",
            "--manifest-path",
            "native/phase_core/Cargo.toml",
        )
    }.standardOutput.asText.get()

    @Suppress("UNCHECKED_CAST")
    val metadata = JsonSlurper().parseText(dependencyText) as Map<String, Any?>
    @Suppress("UNCHECKED_CAST")
    val packages = metadata["packages"] as List<Map<String, Any?>>
    val pkg = packages.firstOrNull { it["name"] == "rustls-platform-verifier-android" }
        ?: error("rustls-platform-verifier-android not found in native/phase_core Cargo metadata")
    val manifestPath = File(pkg["manifest_path"] as String)
    return File(manifestPath.parentFile, "maven")
}

repositories {
    maven {
        url = uri(findRustlsPlatformVerifierMavenDir())
        metadataSources.artifact()
        content { includeGroup("rustls") }
    }
}

android {
    buildFeatures { aidl = true }
    namespace = "app.xiangyue.phase"
    compileSdk = 37 // flutter_secure_storage 11.x 要求 compileSdk ≥ 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.xiangyue.phase"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        testInstrumentationRunner = "app.xiangyue.phase.ExecutionSmokeRunner"
    }

    sourceSets.getByName("main").jniLibs.srcDir("../../build/linux-native/jniLibs")
    sourceSets.getByName("main").jniLibs.srcDir("../../build/rust-core/jniLibs")
    packaging.jniLibs.useLegacyPackaging = true

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
    testBuildType = providers.gradleProperty("phaseTestBuildType").orElse("debug").get()
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
    implementation("com.github.topjohnwu.libsu:service:6.0.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("rustls:rustls-platform-verifier:latest.release")
    testImplementation("junit:junit:4.13.2")
}

val buildLinuxNative by tasks.registering(Exec::class) {
    workingDir(rootProject.projectDir.parentFile)
    commandLine("bash", "tool/build_linux_native.sh", "${android.sdkDirectory}/ndk/${android.ndkVersion}")
}
val buildRustCore by tasks.registering(Exec::class) {
    workingDir(rootProject.projectDir.parentFile)
    commandLine("bash", "tool/build_rust_core.sh", "--android-only", "${android.sdkDirectory}/ndk/${android.ndkVersion}")
}
tasks.named("preBuild").configure {
    dependsOn(buildLinuxNative)
    dependsOn(buildRustCore)
}
