pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-gradle-plugin") version "1.0.0"
    // NOTE: gradle-wrapper.properties pins Gradle 9.1.0, but AGP 8.7.3
    // requires Gradle 8.x -- this pairing cannot build. Left as-is because
    // the fix (AGP 9.x) could not be verified: this machine's proxy blocks
    // dl.google.com and repo1.maven.org, and NO version of the
    // com.android.application plugin marker is in the Gradle cache.
    // Fix once Maven repos are reachable: bump AGP to a 9.x release.
    id("com.android.application") version "8.7.3" apply false
    id("org.jetbrains.kotlin.android") version "2.1.0" apply false
}

include(":app")
