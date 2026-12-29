// لوحة التحكم — إعداد أندرويد.
//
// التوقيع بمفتاح التطوير نفسه (dental_dev.jks) وبنفس عقيدة م77: كلمتا
// المرور من البيئة فقط، والبناء يفشل بصوت عالٍ إن غابتا — لا توقيع صامتاً
// بمفتاح معلوم. المعرّف com.dental.control مستقل تماماً عن تطبيق العيادة
// فيتعايشان على نفس الجهاز.

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.dental.control"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.dental.control"
        // نفس أرضية تطبيق العيادة (م88): 24.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("dentalDev") {
            storeFile = file("dental_dev.jks")
            storePassword = System.getenv("DENTAL_DEV_STORE_PASSWORD")
                ?: throw GradleException(
                    "DENTAL_DEV_STORE_PASSWORD غير مضبوط — صدّر متغيّري " +
                    "مخزن التطوير قبل البناء (نفس عقيدة م77)."
                )
            keyAlias = "dental"
            keyPassword = System.getenv("DENTAL_DEV_KEY_PASSWORD")
                ?: throw GradleException(
                    "DENTAL_DEV_KEY_PASSWORD غير مضبوط — صدّر متغيّري " +
                    "مخزن التطوير قبل البناء (نفس عقيدة م77)."
                )
        }
    }

    buildTypes {
        debug {
            signingConfig = signingConfigs.getByName("dentalDev")
        }
        release {
            // أداة إدارة داخلية للمالك — توقيع مفتاح التطوير مقبول هنا
            // (لا نشر عاماً). عند توزيعٍ أوسع يُنشأ مفتاح نشرٍ مستقل.
            signingConfig = signingConfigs.getByName("dentalDev")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
