/// م346 — **هويةُ الجهاز الفيزيائيّ لمقاعد الاشتراك**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «لو ثبتت التطبيق على جهازين ورجعت حذفته وثبته أو سجلت خروج من واحد ورجعت
/// دخلت من جديد عم يحسب حساب جهاز تالت … تعتبر نفس الأجهزة ولا قبل غيرها
/// حتى يتم إعادة التعيين من لوحة التحكم».
///
/// ## الجذرُ المقيس
///
/// هويةُ المقعد عند الخادم كانت `device_id` — معرّفُ **تنصيب** يُولَّد عشوائياً
/// ويُحفظ في مجلد بيانات التطبيق (`local_db.dart` + الملفُّ الجانبيُّ م192/أ).
/// يموت مع حذف التطبيق، فإعادةُ التثبيت = جهازٌ جديدٌ في عدِّ الخادم.
///
/// ## التصميم
///
/// * **معرّفُ التنصيب يبقى كما هو** — فهو فاصلُ التعادل في HLC وجزءٌ من
///   `op_id` (تدقيقُ م214)، ويجب أن يختلف بين تنصيبَين ولو على جهازٍ واحد.
/// * **هويةُ المقعد** تُشتقّ من بصمةٍ ثابتةٍ للجهاز الفيزيائيّ:
///   - أندرويد: `Settings.Secure.ANDROID_ID` — ثابتٌ عبر الحذف وإعادة التثبيت
///     لنفس مفتاح التوقيع (منذ Android 8)، ويتغيّر بالمسح المصنعيّ فقط.
///   - ويندوز: `MachineGuid` من السجل (`HKLM\SOFTWARE\Microsoft\Cryptography`)
///     — ثابتٌ ما لم يُعَد تثبيتُ النظام.
///   - غيرُهما (لينكس في الاختبارات/CI): `/etc/machine-id` إن وُجد، وإلا لا شيء.
/// * البصمةُ **لا تُرسل خاماً**: تُهشَّر مع معرّف الحساب (`sha256`) — فنفسُ
///   الجهاز مع نفس الحساب ⇒ نفسُ المقعد دائماً؛ وحسابٌ آخر على الجهاز نفسِه
///   ⇒ مقعدٌ مستقلّ؛ والخادمُ لا يرى ANDROID_ID ولا MachineGuid أبداً.
/// * غيابُها (تعذّرُ القراءة) ليس عطلاً: يُحذف المفتاحُ من الحمولة ويعود
///   الخادم إلى هوية التنصيب كما كان — فشلٌ آمنٌ لا حجبٌ.
///
/// ## أثرُه على الخادم (هجرة 0090)
///
/// `verify_license` يطابق المقعد بـ`hw_id` أوّلاً: تنصيبٌ جديدٌ على جهازٍ له
/// مقعدٌ فعّال ⇒ يُعاد استعمالُه بلا مقعدٍ جديد. والخروجُ لا يحرّر المقعد،
/// ولا استصلاحَ آلياً للخامل — التحريرُ من اللوحة فقط (قرارُ المالك).
library;

import 'dart:convert' show utf8;
import 'dart:io' show File, Platform, Process;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

/// اسمُ القناة — يطابق حرفياً ما في `MainActivity.kt`.
const String kDeviceChannel = 'dentshine/device';

/// اسمُ الطريقة على القناة.
const String kAndroidIdMethod = 'androidId';

abstract final class HardwareId {
  static String? _raw;
  static bool _resolved = false;

  /// البصمةُ الخام كما قُرئت (للتشخيص المحليّ فقط — لا تُرسل).
  static String? get raw => _raw;

  /// هل جرت محاولةُ القراءة (ولو فشلت)؟
  static bool get resolved => _resolved;

  /// للاختبارات: تثبيتُ بصمةٍ خامٍ (أو `null` لمحاكاة تعذّر القراءة).
  static void debugOverride(String? raw) {
    _raw = (raw == null || raw.trim().isEmpty) ? null : raw.trim();
    _resolved = true;
  }

  /// قراءةُ البصمة مرةً واحدةً عند الإقلاع — أفضلُ جهدٍ بسقفٍ زمنيّ.
  static Future<void> resolve({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (_resolved) return;
    try {
      _raw = await _read().timeout(timeout);
    } catch (_) {
      _raw = null; // تعذّرُ القراءة ⇒ بلا بصمة (فشلٌ آمن)
    }
    _resolved = true;
  }

  static Future<String?> _read() async {
    if (Platform.isAndroid) {
      try {
        final v = await const MethodChannel(
          kDeviceChannel,
        ).invokeMethod<String>(kAndroidIdMethod);
        return _clean(v);
      } on PlatformException {
        return null;
      } on MissingPluginException {
        return null;
      }
    }
    if (Platform.isWindows) {
      final r = await Process.run('reg', [
        'query',
        r'HKLM\SOFTWARE\Microsoft\Cryptography',
        '/v',
        'MachineGuid',
      ]);
      final out = '${r.stdout}';
      final m = RegExp(
        r'MachineGuid\s+REG_SZ\s+([0-9a-fA-F-]{8,})',
      ).firstMatch(out);
      return _clean(m?.group(1));
    }
    if (Platform.isLinux) {
      final f = File('/etc/machine-id');
      if (f.existsSync()) return _clean(f.readAsStringSync());
    }
    return null;
  }

  static String? _clean(String? v) {
    final s = (v ?? '').trim();
    // قيمٌ معروفةٌ بأنها ليست بصمةً (محاكياتٌ قديمة) ⇒ لا بصمة.
    if (s.isEmpty || s == '9774d56d682e549c' || s == 'unknown') return null;
    return s;
  }

  /// هويةُ المقعد المُرسَلة للخادم: `h` + أوّلُ 24 محرفاً من
  /// `sha256("<البصمة>|<معرّف الحساب>")`. `null` حين لا بصمة.
  ///
  /// حتميّة: نفسُ (البصمة، الحساب) ⇒ نفسُ الناتج دائماً — وهذا جوهرُ المقعد
  /// الثابت. وحسابُ الفراغ يُعامَل كـ`anon` كي لا تتبدّل الهويةُ بين `null`
  /// و`''`.
  static String? seatId(String? uid, {String? raw}) {
    final r = (raw ?? _raw ?? '').trim();
    if (r.isEmpty) return null;
    final u = (uid ?? '').trim().isEmpty ? 'anon' : uid!.trim();
    final h = sha256.convert(utf8.encode('$r|$u')).toString();
    return 'h${h.substring(0, 24)}';
  }
}
