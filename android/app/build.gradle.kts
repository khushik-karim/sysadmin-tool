plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "local.sysadmintool"
    compileSdk = 35

    defaultConfig {
        applicationId = "local.sysadmintool"
        minSdk = 26
        targetSdk = 35
        versionCode = 21
        versionName = "1.20"
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Подпись отладочным ключом, чтобы release-APK можно было сразу установить.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true }
    packaging { resources.excludes += listOf("META-INF/versions/**", "META-INF/*.SF", "META-INF/*.DSA", "META-INF/*.RSA", "org/bouncycastle/**/*.properties") }
    // База производителей по MAC общая с macOS-версией (Resources/oui в корне репозитория).
    sourceSets["main"].assets.srcDirs("../../Resources/oui", "../../Resources/security", "../../Resources/knowledge")
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    // SSH для «Копий конфигураций»; Bouncy Castle даёт ему современные алгоритмы на старых Android.
    implementation("com.github.mwiede:jsch:2.28.10")
    implementation("org.bouncycastle:bcprov-jdk18on:1.87")
}
