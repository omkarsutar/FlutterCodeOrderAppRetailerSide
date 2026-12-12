import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("com.google.gms.google-services")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val uploadKeyProperties = Properties()
val uploadKeyPropertiesFile = rootProject.file("key.properties")
if (uploadKeyPropertiesFile.exists()) {
    uploadKeyPropertiesFile.inputStream().use {
        uploadKeyProperties.load(it)
    }
}

val uploadKeyStorePath = uploadKeyProperties.getProperty("storeFile") ?: ""
val hasReleaseSigningProperties = listOf(
    "storePassword",
    "keyPassword",
    "keyAlias",
).all { !uploadKeyProperties.getProperty(it).isNullOrBlank() } &&
    !uploadKeyStorePath.isNullOrBlank()

val validateReleaseSigning = tasks.register("validateReleaseSigning") {
    doLast {
        val keyStoreExists = !uploadKeyStorePath.isNullOrBlank() &&
            rootProject.file(uploadKeyStorePath).isFile
        if (!hasReleaseSigningProperties || !keyStoreExists) {
            throw GradleException(
                "Release signing is not configured. Create android/key.properties " +
                    "and provide a valid upload keystore before building a release.",
            )
        }
    }
}

tasks.configureEach {
    if (name == "bundleRelease" || name == "assembleRelease") {
        dependsOn(validateReleaseSigning)
    }
}

android {
    namespace = "com.yourorder.retailer"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        multiDexEnabled = true
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.yourorder.retailer"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (hasReleaseSigningProperties) {
                storeFile = rootProject.file(uploadKeyStorePath)
                storePassword = uploadKeyProperties.getProperty("storePassword")
                keyAlias = uploadKeyProperties.getProperty("keyAlias")
                keyPassword = uploadKeyProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}
