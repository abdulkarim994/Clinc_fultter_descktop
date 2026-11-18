# R8 / ProGuard rules for DENTSHINE (Android 7.0+ / minSdk 24)

# Keep app entrypoints & platform channels
-keep class com.dental.clinic.** { *; }

# Keep Flutter engine, embedding, and plugin wrappers
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.plugins.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-dontwarn io.flutter.embedding.**

# SQLCipher & sqlite3 JNI hooks
-keep class net.sqlcipher.** { *; }
-keep class net.sqlcipher.database.** { *; }
-keep class org.sqlite.** { *; }
-dontwarn net.sqlcipher.**

# Camera / CameraX
-keep class io.flutter.plugins.camera.** { *; }
-keep class androidx.camera.** { *; }
-dontwarn androidx.camera.**

# flutter_blue_plus (BLE)
-keep class com.lib.flutter_blue_plus.** { *; }
-keepclassmembers class com.lib.flutter_blue_plus.** { *; }

# mobile_scanner / MLKit barcode hooks
-keep class dev.steenbakker.mobile_scanner.** { *; }
-keep class com.google.mlkit.** { *; }
-dontwarn com.google.mlkit.**

# local_auth & AndroidX Biometric
-keep class io.flutter.plugins.localauth.** { *; }
-keep class androidx.biometric.** { *; }
-dontwarn androidx.biometric.**

# flutter_secure_storage & Google Tink crypto
-keep class com.it_nomads.fluttersecurestorage.** { *; }
-keep class com.google.crypto.tink.** { *; }
-keepclassmembers class * extends com.google.crypto.tink.shaded.protobuf.GeneratedMessageLite { *; }
-dontwarn com.google.crypto.tink.**
-dontwarn org.joda.time.**
-dontwarn javax.annotation.**

# Preserve native JNI methods and generic/annotation metadata
-keepclasseswithmembernames class * {
    native <methods>;
}
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
