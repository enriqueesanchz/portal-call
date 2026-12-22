plugins { id("com.android.application") version "9.5.3" }

android {
    namespace = "io.github.enriqueesanchz.portalcall"
    compileSdk = 36
    buildToolsVersion = "36.0.0"
    ndkVersion = "28.2.13676358"
    defaultConfig {
        applicationId = "io.github.enriqueesanchz.portalcall"
        minSdk = 29
        targetSdk = 36
        versionCode = 1
        versionName = "0.1"
        // What `make core` builds; x86_64 is for the emulator.
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }
    }
    buildFeatures { viewBinding = true; buildConfig = true }
}

dependencies {
    implementation(files("libs/core.aar")) // ../call, built by `make core`
    implementation("io.github.webrtc-sdk:android:150.7871.10")
    implementation("androidx.activity:activity-ktx:1.12.4")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
}
