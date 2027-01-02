import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

// Keep the default APK and its signing path independent of the 9RT build.
// Flutter supplies target as a relative or absolute path.
val nineRt = rootProject.file("../lib/main_9rt.dart").canonicalFile ==
    rootProject.file("..").resolve(providers.gradleProperty("target").orElse("lib/main.dart").get()).canonicalFile

val localProperties = Properties().apply {
    val localPropertiesFile = rootProject.file("local.properties")
    if (localPropertiesFile.exists()) {
        localPropertiesFile.inputStream().use { load(it) }
    }
}

val mStoreFile: File = file("keystore.jks")
val mStorePassword: String? = localProperties.getProperty("storePassword")
val mKeyAlias: String? = localProperties.getProperty("keyAlias")
val mKeyPassword: String? = localProperties.getProperty("keyPassword")
val isRelease =
    !nineRt && mStoreFile.exists() && mStorePassword != null && mKeyAlias != null && mKeyPassword != null

android {
    namespace = "com.follow.clash"
    compileSdk = libs.versions.compileSdk.get().toInt()
    ndkVersion = libs.versions.ndkVersion.get()

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = if (nineRt) "dev.othercat.flclash.ninert" else "com.follow.clash"
        manifestPlaceholders["clientLabel"] = if (nineRt) "FlClash 9RT" else "FlClash"
        manifestPlaceholders["exportQuickActions"] = !nineRt
        manifestPlaceholders["filesProviderEnabled"] = !nineRt
        if (nineRt) ndk {
            abiFilters.clear()
            abiFilters.add("arm64-v8a")
        }
        minSdk = flutter.minSdkVersion
        targetSdk = libs.versions.targetSdk.get().toInt()
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    if (nineRt) {
        sourceSets.getByName("release").manifest.srcFile("src/ninert/AndroidManifest.xml")
    }

    signingConfigs {
        if (isRelease) {
            create("release") {
                storeFile = mStoreFile
                storePassword = mStorePassword
                keyAlias = mKeyAlias
                keyPassword = mKeyPassword
            }
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    buildTypes {
        debug {
            isMinifyEnabled = false
            applicationIdSuffix = ".dev"
        }

        release {
            isMinifyEnabled = true
            isShrinkResources = true
            // The dedicated release is signed off-tree with apksigner.
            if (!nineRt) {
                if (isRelease) {
                    signingConfig = signingConfigs.getByName("release")
                } else {
                    signingConfig = signingConfigs.getByName("debug")
                    applicationIdSuffix = ".dev"
                }
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro"
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

flutter {
    source = "../.."
}


dependencies {
    implementation(project(":service"))
    implementation(project(":common"))
    implementation(libs.core.splashscreen)
    implementation(libs.gson)
    implementation(libs.smali.dexlib2) {
        exclude(group = "com.google.guava", module = "guava")
    }
}
