/// م347/م348 — **حالةُ الرخصة الحيّة للواجهة، وقناةُ نبضاتها**
///
/// * [currentLicenseProvider]: آخرُ لقطةٍ حسمتها البوابة (دخولٌ · عودةٌ من
///   الخلفية · نبضةُ realtime · فحصٌ دوري). الواجهاتُ تراقبها فتتبدّل في
///   اللحظة نفسِها — لا عند إعادة التشغيل.
/// * [licensePokeSourceProvider]: قناةُ «تغيّر الاشتراك» (Supabase Realtime في
///   الإقلاع السحابي؛ `null` في الوضع المحليّ والاختبارات).
/// * [xrayAllowedProvider]: هل رفعُ الأشعة متاحٌ للحساب؟ من اللقطة الحيّة،
///   وإلا من التخبئة (إقلاعٌ أوفلاين). الغيابُ = مسموح (توافقٌ رجعي مع خططٍ
///   بلا المفتاح)؛ و`false` الصريحُ وحدَه يوقف.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../../app/providers.dart' show licenseServiceProvider;
import '../../core/license/license_contract.dart' show LicenseSnapshot;
import 'license_pokes.dart';

export 'license_pokes.dart' show LicensePokeSource;

/// آخرُ لقطةِ رخصةٍ حسمتها البوابة — أو `null` قبل أوّل حسم.
final currentLicenseProvider = StateProvider<LicenseSnapshot?>((ref) => null);

/// قناةُ نبضات تغيّر الاشتراك. تُتجاوز في الإقلاع السحابي (cloud_boot).
final licensePokeSourceProvider = Provider<LicensePokeSource?>((ref) => null);

/// الفحصُ الدوريُّ الاحتياطيُّ للرخصة داخل الصدفة (حين تسقط القناة الفورية).
const Duration kLicenseRecheckEvery = Duration(minutes: 15);

/// هل رفعُ صور الأشعة متاحٌ لهذا الحساب الآن؟
final xrayAllowedProvider = Provider<bool>((ref) {
  final snap = ref.watch(currentLicenseProvider);
  if (snap != null) return snap.xrayAllowed;
  return ref.watch(licenseServiceProvider).cachedXrayAllowed();
});

/// م371 — الأيامُ الباقيةُ للاشتراك من اللقطة الحيّة، أو `null` حين لا انتهاءَ
/// معروفٌ (خطةٌ بلا حدٍّ، أو قبل أوّل حسمٍ للبوابة).
///
/// 🔴 **الصيغةُ مقصودةٌ مطابقةٌ حرفياً** لِما يعرضه قسمُ الاشتراك في الإعدادات
/// (`subscription_section.dart`: `expires.difference(DateTime.now()).inDays`)
/// — فلو حسبناها هنا بتقريبٍ مختلفٍ (تقريبٌ لأعلى، أو فرقُ منتصفِ ليلٍ) لظهر
/// **رقمان مختلفان لنفس الاشتراك** في شاشتين، وذلك بلاغُ عطلٍ مضمون.
/// و`inDays` يقصّ الكسر: فما بقي 30 ساعةً = «يوم».
final licenseDaysLeftProvider = Provider<int?>((ref) {
  final expires = ref.watch(currentLicenseProvider)?.expiresAt;
  if (expires == null) return null;
  return expires.difference(DateTime.now()).inDays;
});
