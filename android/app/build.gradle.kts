plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "dev.occ.android"
    compileSdk = 36
    defaultConfig {
        applicationId = "dev.occ.android"
        minSdk = 31          // Android 12: accessibility screenshots and gestures (Galaxy S21 and newer)
        targetSdk = 36
        versionCode = 1
        versionName = "0.1"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    implementation("com.google.ai.edge.litertlm:litertlm-android:latest.release")   // Google's on-device LLM runtime (Apache-2.0)
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
}
