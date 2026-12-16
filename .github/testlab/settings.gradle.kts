// A UiAutomator driver for Firebase Test Lab: it installs next to the release
// APK and drives that app on real phones (see .github/workflows/android-testlab.yaml).
pluginManagement {
    repositories {
        google()
        if (System.getenv("EMULATOR_REPLAY") == "1") {
            maven("https://maven-central.storage-download.googleapis.com/maven2/")
        }
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositories {
        google()
        if (System.getenv("EMULATOR_REPLAY") == "1") {
            maven("https://maven-central.storage-download.googleapis.com/maven2/")
        }
        mavenCentral()
    }
}
plugins {
    id("com.android.application") version "9.4.1" apply false
}
rootProject.name = "vps2vpn-testlab"
include(":driver")
