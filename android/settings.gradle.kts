// Open Cruise Control for Android. Build: tools\android\build-apk.ps1 (Java, Gradle and the SDK from setup-android-build.ps1).
pluginManagement {
    repositories { google(); mavenCentral(); gradlePluginPortal() }
    plugins {
        id("com.android.application") version "8.13.0"
        id("org.jetbrains.kotlin.android") version "2.4.0"      // LiteRT-LM is built with Kotlin 2.4
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories { google(); mavenCentral() }
}
rootProject.name = "OCC"
include(":app")
