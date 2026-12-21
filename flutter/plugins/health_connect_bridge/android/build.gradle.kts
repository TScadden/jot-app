group = "com.notel.notel.playground.flutter.health_connect_bridge"
version = "1.0-SNAPSHOT"

buildscript {
    val kotlinVersion = "2.4.0"
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:9.1.0")
        classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:$kotlinVersion")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

plugins {
    id("com.android.library")
}

android {
    namespace = "com.notel.notel.playground.flutter.health_connect_bridge"

    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        getByName("main") {
            java.srcDirs("src/main/kotlin")
        }
        // DST segmentation fix (Dec 9, 2026): JVM unit tests for the
        // pure java.time helpers (HistoryDaySegments).
        getByName("test") {
            java.srcDirs("src/test/kotlin")
        }
    }

    defaultConfig {
        // Health Connect client requires minSdk 26 (team lesson);
        // the app module is also 26.
        minSdk = 26
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // Health Connect client upgraded from 1.1.0-alpha09 to stable 1.1.0
    // (resolves Google Play critical notes / CVE-2024-7254 in transitive
    // connect-client-proto and connect-client-external-protobuf; read-only
    // usage does not construct Record/Metadata/Device objects). `api` because
    // MainActivity still compiles against PermissionController to register the
    // Activity-owned permission launcher in onCreate.
    api("androidx.health.connect:connect-client:1.1.0")
    // The plugin's engine-scoped coroutine scope (Dispatchers.Main).
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    // ActivityResultLauncher / ActivityResultRegistry types for the
    // Activity-owned permission-launcher bridge.
    implementation("androidx.activity:activity:1.9.3")
    // ContextCompat.startForegroundService for the refresh
    // keep-alive service start.
    implementation("androidx.core:core:1.13.1")
    // HEART RIDER 3 (Dec 5, 2026, F5): WorkManager classes for
    // the Daily Score scheduled-state read-back
    // (getWorkInfosForUniqueWork). Version 2.11.2 is the
    // work-runtime the APP resolves through workmanager_android
    // 0.10.9 (the workmanager 0.10.10 plugin's own dependency),
    // so the plugin module compiles and links against the same
    // WorkManager the app ships.
    implementation("androidx.work:work-runtime:2.11.2")
    // JVM unit tests (testDebugUnitTest) for HistoryDaySegments.
    testImplementation("junit:junit:4.13.2")
}
