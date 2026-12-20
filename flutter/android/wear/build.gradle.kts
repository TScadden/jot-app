plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

val tabsUploadStoreFile = findProperty("tabsUpload.storeFile") as String?
val tabsUploadKeystore = tabsUploadStoreFile?.let { project(":app").file(it) }
val tabsUploadStorePassword = findProperty("tabsUpload.storePassword") as String?
val tabsUploadKeyAlias = (findProperty("tabsUpload.keyAlias") as String?) ?: "tabs-upload"
val tabsUploadKeyPassword = (findProperty("tabsUpload.keyPassword") as String?) ?: tabsUploadStorePassword

android {
    namespace = "com.notel.notel"
    compileSdk = 36 // Matches the phone's Flutter compileSdkVersion.

    defaultConfig {
        applicationId = "com.notel.notel"
        minSdk = 30
        targetSdk = 36
        versionCode = 1100281
        versionName = "1.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions.unitTests.isIncludeAndroidResources = true

    buildFeatures {
        compose = true
    }

    signingConfigs {
        getByName("debug") {
            storeFile = project(":app").file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
        create("tabsUpload") {
            storeFile = tabsUploadKeystore
            storePassword = tabsUploadStorePassword
            keyAlias = tabsUploadKeyAlias
            keyPassword = tabsUploadKeyPassword
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("tabsUpload")
        }
    }
}

fun verifyWearReleaseSigning() {
    if (tabsUploadStoreFile.isNullOrBlank() || tabsUploadStorePassword.isNullOrBlank() ||
        tabsUploadKeyPassword.isNullOrBlank()
    ) {
        throw GradleException("Wear release needs tabsUpload.storeFile and tabsUpload.storePassword.")
    }
    if (tabsUploadKeystore?.isFile != true) {
        throw GradleException("tabsUpload.storeFile does not exist: $tabsUploadStoreFile")
    }
}

val releaseOutputTasks = setOf("assembleRelease", "bundleRelease", "packageRelease", "packageReleaseBundle")
if (gradle.startParameter.taskNames.any { it.startsWith(":wear:") && it.substringAfterLast(':') in releaseOutputTasks }) {
    verifyWearReleaseSigning()
}

val verifyReleaseSigning by tasks.registering {
    group = "verification"
    description = "Requires Tabs upload signing for Wear release outputs."
    doLast { verifyWearReleaseSigning() }
}

tasks.configureEach {
    if (name in releaseOutputTasks) {
        dependsOn(verifyReleaseSigning)
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.fragment:fragment-ktx:1.8.9")
    // Wear Compose 1.7 requires compileSdk 37.
    implementation("androidx.wear.compose:compose-material:1.6.2")
    implementation("androidx.wear.compose:compose-foundation:1.6.2")
    implementation("androidx.wear:wear:1.4.0")
    implementation("androidx.wear.tiles:tiles:1.5.0")
    implementation("androidx.concurrent:concurrent-futures:1.2.0")
    implementation("androidx.wear.protolayout:protolayout:1.3.0")
    implementation("androidx.health:health-services-client:1.1.0")
    // Complication data source (ScoreComplicationService) + update requester.
    implementation("androidx.wear.watchface:watchface-complications-data-source-ktx:1.2.1")
    implementation("com.google.android.gms:play-services-wearable:18.2.0")
    implementation("androidx.work:work-runtime:2.11.0")
    // Signed-in watch (PKG-4): on-watch QR rendering of the pairing
    // code, and Keystore-backed encrypted storage for the device token.
    implementation("com.google.zxing:core:3.5.3")
    implementation("androidx.security:security-crypto:1.1.0-alpha03")
    debugImplementation("androidx.compose.ui:ui-test-manifest:1.9.2")
    testImplementation("androidx.compose.ui:ui-test-junit4:1.9.2")
    testImplementation("androidx.work:work-testing:2.11.0")
    testImplementation("org.robolectric:robolectric:4.16.1")
    testImplementation("junit:junit:4.13.2")
}

tasks.withType<Test>().configureEach {
    systemProperty("maven.repo.local", gradle.gradleUserHomeDir.resolve("robolectric").absolutePath)
}
