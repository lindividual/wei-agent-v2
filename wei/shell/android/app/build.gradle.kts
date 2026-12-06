plugins {
    id("com.android.application")
    kotlin("android")
    kotlin("plugin.compose")
}

val releaseKeystore = System.getenv("WEI_ANDROID_KEYSTORE")
val hasReleaseSigning = !releaseKeystore.isNullOrEmpty()

android {
    namespace = "dev.wei.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.wei.android"
        minSdk = 28
        targetSdk = 36
        versionCode = 1
        versionName = "0.1"
    }

    buildFeatures {
        compose = true
    }

    if (hasReleaseSigning) {
        signingConfigs {
            create("release") {
                storeFile = file(requireNotNull(releaseKeystore))
                storePassword = requireNotNull(System.getenv("WEI_ANDROID_KEYSTORE_PASSWORD")) {
                    "WEI_ANDROID_KEYSTORE_PASSWORD is required when WEI_ANDROID_KEYSTORE is set"
                }
                keyAlias = requireNotNull(System.getenv("WEI_ANDROID_KEY_ALIAS")) {
                    "WEI_ANDROID_KEY_ALIAS is required when WEI_ANDROID_KEYSTORE is set"
                }
                keyPassword = requireNotNull(System.getenv("WEI_ANDROID_KEY_PASSWORD")) {
                    "WEI_ANDROID_KEY_PASSWORD is required when WEI_ANDROID_KEYSTORE is set"
                }
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlin {
        compilerOptions {
            jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
        }
    }

    sourceSets {
        getByName("main") {
            jniLibs.srcDir("../../../../_build/android-wei/" + (System.getenv("ABI") ?: "x86_64") + "/lib")
        }
    }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.12.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.12.4")
}
