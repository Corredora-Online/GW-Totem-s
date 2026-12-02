import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseKeysFile = rootProject.file("key.properties")
val releaseKeys = Properties().apply {
    if (releaseKeysFile.exists()) releaseKeysFile.inputStream().use { load(it) }
}

android {
    namespace = "cl.gournet.kiosk"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    buildFeatures { buildConfig = true }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "cl.gournet.kiosk"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        buildConfigField("boolean", "BCI_CERTIFICATION_ENABLED", providers.gradleProperty("bciCertificationEnabled").map { it == "true" }.getOrElse(false).toString())
        val certificationSerial = providers.gradleProperty("bciCertificationSerial").orNull.orEmpty()
        require(certificationSerial.matches(Regex("[0-9]{0,20}"))) { "Invalid certification POS serial" }
        buildConfigField("String", "BCI_CERTIFICATION_SERIAL", "\"$certificationSerial\"")
        // Fail closed for local hardware validation. Financial testing requires
        // a deliberately separate build after the operator authorizes sales.
        buildConfigField("boolean", "BCI_SALES_ENABLED", providers.gradleProperty("bciSalesEnabled").map { it == "true" }.getOrElse(false).toString())
    }

    signingConfigs {
        if (releaseKeysFile.exists()) create("release") {
            storeFile = file(releaseKeys.getProperty("storeFile"))
            storePassword = releaseKeys.getProperty("storePassword")
            keyAlias = releaseKeys.getProperty("keyAlias")
            keyPassword = releaseKeys.getProperty("keyPassword")
        }
    }
    buildTypes {
        release {
            // CI requires the existing installation's key; local test builds
            // retain their current signature until support provisions signing.
            signingConfig = signingConfigs.getByName(if (releaseKeysFile.exists()) "release" else "debug")
        }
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

dependencies {
    implementation("com.sunmi:printerlibrary:1.0.24")
    implementation("com.github.mik3y:usb-serial-for-android:3.12.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
