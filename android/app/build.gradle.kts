import java.util.Properties
import java.io.FileInputStream

// 릴리스 서명: android/key.properties (gitignore, 커밋 금지)
// 필요한 키: storeFile, storePassword, keyAlias, keyPassword
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.infowash.infowash"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.infowash.app"
        minSdk = flutter.minSdkVersion  // flutter_naver_map 요구사항
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 네이버 지도 Client ID (AndroidManifest ${naverMapClientId} 치환)
        val localPropsFile = rootProject.file("local.properties")
        val localProps = Properties()
        if (localPropsFile.exists()) {
            localProps.load(FileInputStream(localPropsFile))
        }
        manifestPlaceholders["naverMapClientId"] =
            localProps.getProperty("naver.map.client.id", "")
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = keystoreProperties.getProperty("storeFile")?.let { file(it) }
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // debug 서명 폴백 없음: key.properties가 없으면 릴리스 빌드는 실패한다.
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

// 릴리스 태스크가 실행될 때만 key.properties를 검사한다(debug 빌드는 영향 없음).
gradle.taskGraph.whenReady {
    val needsRelease = allTasks.any { it.project == project && it.name.contains("Release") }
    if (needsRelease) {
        if (!keystorePropertiesFile.exists()) {
            throw GradleException(
                "android/key.properties가 없습니다. 릴리스 빌드는 업로드 키로만 서명합니다(README 참고)."
            )
        }
        listOf("storeFile", "storePassword", "keyAlias", "keyPassword").forEach { k ->
            if (keystoreProperties.getProperty(k).isNullOrBlank()) {
                throw GradleException("android/key.properties에 '$k' 값이 없습니다.")
            }
        }
        val store = file(keystoreProperties.getProperty("storeFile"))
        if (!store.exists()) {
            throw GradleException("키스토어 파일을 찾을 수 없습니다: storeFile 경로를 확인하세요.")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // 위치 정확도 상태 확인(MainActivity). geolocator와 네이버 지도가 이미 쓰는 것과 같은 버전이다.
    implementation("com.google.android.gms:play-services-location:21.3.0")
}

flutter {
    source = "../.."
}
