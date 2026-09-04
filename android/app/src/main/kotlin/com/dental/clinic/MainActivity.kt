package com.dental.clinic

import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * م98 — السماح بتصوير الشاشة في كل التطبيق (قرار مالك يعكس م78).
 *
 *  كان `FLAG_SECURE` مضبوطاً هنا (م78) فيمنع التقاط الشاشة وتسجيلها
 *  ومشاركتها ويجعل مصغّرة مبدّل التطبيقات سوداء. طلب المالك السماح
 *  بالتصوير في كل التطبيق، فأُزيل العلم كلياً.
 *
 *  ⚠ أثر جانبي موثق: مصغّرة التطبيق في قائمة المهام الحديثة تعود ظاهرة
 *  بمحتواها (أسماء المرضى وما على الشاشة عند التصغير)، ولقطات الشاشة
 *  تُحفظ في مخزن لقطات النظام خارج صندوق التطبيق الرملي.
 */
// م87 — FlutterFragmentActivity شرطٌ لحزمة local_auth (نافذة
// البصمة تحتاج FragmentActivity). لا يغيّر شيئاً آخر.
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // م346 — قناةٌ صغيرةٌ تعيد ANDROID_ID: بصمةُ الجهاز الفيزيائيّ لمقاعد
        // الاشتراك. ثابتةٌ عبر الحذف وإعادة التثبيت لنفس مفتاح التوقيع
        // (Android 8+)، وتُهشَّر في Dart مع معرّف الحساب قبل أيِّ إرسال —
        // فلا تُغادر الجهازَ خاماً. الاسمان يطابقان `hardware_id.dart` حرفياً.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dentshine/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "androidId") {
                    val id = try {
                        Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID)
                    } catch (_: Exception) {
                        null
                    }
                    result.success(id)
                } else {
                    result.notImplemented()
                }
            }
    }
}
