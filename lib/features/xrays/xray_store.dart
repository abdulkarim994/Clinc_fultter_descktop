/// مخزن الأشعة المحلي — نقل جوهر image.service + xrays.service:
/// الإدخال يضغط الصورة بنفس درجات uploadXrayImage (حسب الحجم: 1200/50 —
/// 1600/60 — 1800/70 — 2000/80) ويحفظ النسخة الكاملة محلياً في ملف تحت
/// مجلد القاعدة (نظير IndexedDB — طابور الرفع إلى R2 في م5 يقرأ منه)،
/// ويولّد مصغرة ≈300px تُخزَّن data URL في صف xrays (upload_status=pending
/// حتى يؤكد الرفع في م5). مفاتيح الصور بنفس الصيغة xray/{uid}/{name}/{ts}_{file}.
/// مرايا الإعداد (patientXrays/xrayMeta) دوال نقية فوق config — كما في
/// onXrayUpload/onXrayDelete/saveRenameXray — تُكتب عبر settings.set في الواجهة.
library;

import '../../data/db/blob_vault.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// م217 — `compute` لتشغيل ضغط الصور في عزلة (خارج خيط الواجهة).
import 'package:flutter/foundation.dart' show compute;
import 'package:crypto/crypto.dart' show sha256;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../core/utils/js_compat.dart';
import '../../data/repositories/repositories.dart';
import '../../data/license/clinic_access.dart';
import '../../data/sync/feature_flags.dart'
    show isClinicXrayIsolationEnabled;
import '../patients/clinic_scope.dart' show medicalScopedKey;

typedef JMap = Map<String, Object?>;

const maxXrayFileSizeMb = 25;

/// م-عزل الهوية — مفتاح معرض الأشعة الهوياتي: «اسم|أرقام الهاتف» متى
/// عُرف هاتف، وإلا الاسمُ وحده حرفياً (السلوك القائم).
///
/// **لِمَ الهاتفُ وحده لا العيادة في مفتاح السطل؟** عزلُ العيادة للأشعة
/// قائمٌ سلفاً في طبقة الوسم/الترشيح (`isolationFilteredKeys` على
/// `xrayMeta[key].clinic`)، فإقحامُ العيادة في مفتاح السطل تكرارٌ يفصم
/// المعرضَ القديم (المخزَّن بالاسم وحده) بلا فائدة. المُمَيِّز الذي يفصل
/// السميّين هو الهاتف — وهو هويتهم في الخلفية — فيكفي وحده هنا. (توأم
/// `medicalScopedKey` بعيادةٍ فارغة: نفس صياغة اللاحقة الرقمية.)
String xrayGalleryKey(String patient, {Object? phone}) =>
    medicalScopedKey(patient, '', phone);

/// bytes ← data URL (أو null).
Uint8List? dataUrlBytes(Object? dataUrl) {
  final s = '${dataUrl ?? ''}';
  final i = s.indexOf('base64,');
  if (!s.startsWith('data:') || i < 0) return null;
  try {
    return base64Decode(s.substring(i + 7));
  } catch (_) {
    return null;
  }
}

List<String> _keysAtBucket(JMap cfg, String bucketKey) {
  final px = cfg['patientXrays'];
  final list = px is Map ? px[bucketKey] : null;
  return list is List
      ? [
          for (final k in list)
            if (k is String && k.isNotEmpty) k,
        ]
      : const [];
}

/// مفاتيح معرض مريض من الإعدادات — config.patientXrays[key].
/// م-عزل الهوية — **قراءة متدرجة** (نمط clinic_scope/treatment_plan_store):
/// مفتاح الهوية «اسم|هاتف» أولاً ثم المدخل القديم بالاسم وحده — اتحاداً
/// بلا تكرار. الصور القديمة (المخزَّنة بالاسم) تبقى ظاهرةً دائماً (لا فقد)،
/// والجديدة تحت مفتاح الهوية معزولةٌ عن السميّ. غياب الهاتف يجعل المفتاحين
/// الاسمَ نفسه ⇒ السلوك القائم حرفياً (سطل الاسم وحده).
List<String> xrayKeysFor(JMap cfg, String patient, {Object? phone}) {
  final buckets = <String>{
    xrayGalleryKey(patient, phone: phone),
    patient.trim(),
  };
  final out = <String>[];
  final seen = <String>{};
  for (final b in buckets) {
    for (final k in _keysAtBucket(cfg, b)) {
      if (seen.add(k)) out.add(k);
    }
  }
  return out;
}

/// بيانات صورة من الإعدادات — config.xrayMeta[key] = {name, createdAt, clinic}.
JMap xrayMetaFor(JMap cfg, String key) {
  final m = cfg['xrayMeta'];
  final v = m is Map ? m[key] : null;
  return v is Map ? Map<String, Object?>.from(v) : const {};
}

/// المرحلة H — ترشيح العزل بالعيادة (قراءة فقط، خلف العلم): الصور
/// الموسومة تظهر في عيادتها وحدها، وغير الموسومة (القديمة) تظهر دائماً
/// — لا تختفي صورة قديمة أبداً (xrayList حرفياً).
List<String> isolationFilteredKeys(
    JMap cfg, List<String> keys, String clinic) {
  if (!isClinicXrayIsolationEnabled() || clinic.isEmpty) return keys;
  return [
    for (final k in keys)
      if ('${xrayMetaFor(cfg, k)['clinic'] ?? ''}'.isEmpty ||
          '${xrayMetaFor(cfg, k)['clinic']}' == clinic)
        k,
  ];
}

/// م355 — اسمُ العرض من اسم الملف: بلا اللاحقة (ما كتبه [addXrayKeyToConfig]
/// في `xrayMeta.name` دائماً) — يُكتب الآن في الصف أيضاً (`addXray(name:)`).
String xrayDisplayName(String fileName) =>
    fileName.replaceFirst(RegExp(r'\.[^.]+$'), '');

/// م355/ب — **مفتاحُ مصدر المعرض** `app.config.xrayRowsSource` (صيغةُ م288):
/// غائبٌ ⇒ **مُشغَّل** (القراءةُ من جدول `xrays`) · `false` مخرجُ طوارئ
/// يعيد القراءةَ من الإعدادات فوراً بلا تحديثِ نسخة · أيُّ نوعٍ آخر ⇒ مطفأ
/// (عند الشكِّ السلوكُ القديم). الكتابةُ مزدوجةٌ في الحالَين فلا فقدَ في
/// أيٍّ من الاتجاهَين.
bool xrayRowsSourceEnabled(JMap cfg) {
  final v = cfg['xrayRowsSource'];
  if (v == null) return true;
  if (v is bool) return v;
  return false;
}

/// م355/ب — بياناتُ صورةٍ: **الصفُّ أوّلاً** (الاسمُ، والتاريخُ حين تخلو
/// الإعداداتُ منه) ثم `xrayMeta` تراجعاً — فلا تختفي بياناتُ صورةٍ قديمةٍ
/// لم يصلها الردمُ بعد. مع المفتاح مطفأً تعود [xrayMetaFor] حرفياً.
JMap xrayMetaOf(XraysRepository xrays, JMap cfg, String key) {
  final meta = xrayMetaFor(cfg, key);
  if (!xrayRowsSourceEnabled(cfg)) return meta;
  final row = xrays.getById(key);
  if (row == null) return meta;
  final name = '${row['name'] ?? ''}'.trim();
  final ts = meta['createdAt'];
  final rowTs =
      DateTime.tryParse('${row['created_at'] ?? ''}')?.millisecondsSinceEpoch ?? 0;
  return {
    ...meta,
    if (name.isNotEmpty) 'name': name,
    if (ts is! num && rowTs > 0) 'createdAt': rowTs,
  };
}

/// م355/أ — إعادةُ التسمية تصل الصفَّ. **م355/ج**: الإعداداتُ تقاعدت من
/// المعرض فلا تُكتب بعدُ — تُعاد [cfg] كما هي (التوقيعُ ثابتٌ للمنادين).
JMap applyXrayRename(XraysRepository xrays, JMap cfg, String key, String newName) {
  xrays.setName(key, newName);
  return cfg;
}

/// إضافة مفتاح للمعرض + بياناته — نفس onXrayUpload (بدون إعادة هيكلة البنية).
/// م-عزل الهوية — الكتابة تذهب لمفتاح الهوية «اسم|عيادة|هاتف» وحده
/// (نسخ-عند-الكتابة): صورةُ سميٍّ لا تُلحق ببطاقة سميّه.
JMap addXrayKeyToConfig(
  JMap cfg,
  String patient,
  String key,
  String displayName, {
  String clinic = '',
  Object? phone,
}) {
  final bucket = xrayGalleryKey(patient, phone: phone);
  final px = Map<String, Object?>.from(
      cfg['patientXrays'] is Map ? cfg['patientXrays'] as Map : {});
  // الإضافة على مفتاح الهوية فقط (لا نضخّم سطل الاسم القديم).
  px[bucket] = [..._keysAtBucket(cfg, bucket), key];
  final meta = Map<String, Object?>.from(
      cfg['xrayMeta'] is Map ? cfg['xrayMeta'] as Map : {});
  meta[key] = {
    'name': xrayDisplayName(displayName),
    'createdAt': jsNow(),
    'clinic': clinic,
  };
  return {...cfg, 'patientXrays': px, 'xrayMeta': meta};
}

/// حذف مفتاح — إزالة بالقيمة (لا بالفهرس الخام) كما في onXrayDelete.
/// م-عزل الهوية — الإزالة عابرة للمفاتيح المتدرجة (هوية/عيادة/اسم قديم):
/// المفتاح يُحذف من أيّ سطلٍ يقع فيه، فتُحذف الصورة أينما خُزِّنت.
JMap removeXrayKeyFromConfig(JMap cfg, String patient, String key,
    {String clinic = '', Object? phone}) {
  final buckets = <String>{
    xrayGalleryKey(patient, phone: phone),
    patient.trim(),
  };
  final px = Map<String, Object?>.from(
      cfg['patientXrays'] is Map ? cfg['patientXrays'] as Map : {});
  for (final b in buckets) {
    if (px[b] is! List) continue;
    px[b] = [
      for (final k in _keysAtBucket(cfg, b))
        if (k != key) k,
    ];
  }
  final meta = Map<String, Object?>.from(
      cfg['xrayMeta'] is Map ? cfg['xrayMeta'] as Map : {});
  meta.remove(key);
  return {...cfg, 'patientXrays': px, 'xrayMeta': meta};
}

/// إعادة تسمية — saveRenameXray.
JMap renameXrayInConfig(JMap cfg, String key, String newName) {
  final meta = Map<String, Object?>.from(
      cfg['xrayMeta'] is Map ? cfg['xrayMeta'] as Map : {});
  meta[key] = {...xrayMetaFor(cfg, key), 'name': newName.trim()};
  return {...cfg, 'xrayMeta': meta};
}

/// إعادة تخطيط مفتاح مؤقت ← مفتاح الخادم (بعد رفعٍ سكّ العامل مفتاحه) —
/// بالقيمة ومع الحفاظ على الترتيب، وتُنقل بيانات الصورة معه.
/// م-عزل الهوية — **عابرٌ للأسطل**: خط أنابيب الرفع يمرّر اسم المريض
/// الخام (بلا هاتف)، والمعرض الآن بمفتاح الهوية؛ فنبدّل المفتاح المؤقت
/// في أيّ سطلٍ يحويه (لا سطل الاسم وحده) — فلا يبقى إعدادٌ يشير لمفتاح
/// مؤقتٍ بعد الاستبدال على أي جهاز. [patient] محتفظ به للتوافق التوقيعي.
JMap remapXrayKeyInConfig(
    JMap cfg, String patient, String tempKey, String serverKey) {
  final px = Map<String, Object?>.from(
      cfg['patientXrays'] is Map ? cfg['patientXrays'] as Map : {});
  for (final entry in px.entries.toList()) {
    final v = entry.value;
    if (v is! List) continue;
    if (!v.any((k) => k == tempKey)) continue;
    px[entry.key] = [
      for (final k in v)
        if (k is String && k.isNotEmpty) (k == tempKey ? serverKey : k),
    ];
  }
  final meta = Map<String, Object?>.from(
      cfg['xrayMeta'] is Map ? cfg['xrayMeta'] as Map : {});
  final m = meta.remove(tempKey);
  if (m != null) meta[serverKey] = m;
  return {...cfg, 'patientXrays': px, 'xrayMeta': meta};
}

/// م217 — ناتجُ ضغطِ صورةِ أشعة: النسخةُ الكاملة والمصغّرة معاً.
class XrayCompressed {
  const XrayCompressed({
    required this.full,
    required this.thumb,
    required this.thumbDataUrl,
    required this.checksum,
  });

  final Uint8List full;
  final Uint8List thumb;
  final String thumbDataUrl;
  final String checksum;
}

const int kXrayThumbMaxDim = 240;

/// دالةٌ خالصة لتوليد مصغّرة JPEG بأبعاد ≤ 240px من أيِّ صورة (تعمل عبر `compute`).
Uint8List encodeXrayThumbSync(Uint8List bytes) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } catch (_) {
    decoded = null;
  }
  if (decoded == null) {
    throw Exception('تعذّر قراءة الصورة');
  }
  final img.Image thumb;
  if (decoded.width <= kXrayThumbMaxDim && decoded.height <= kXrayThumbMaxDim) {
    thumb = decoded;
  } else if (decoded.width >= decoded.height) {
    thumb = img.copyResize(decoded, width: kXrayThumbMaxDim);
  } else {
    thumb = img.copyResize(decoded, height: kXrayThumbMaxDim);
  }
  return Uint8List.fromList(img.encodeJpg(thumb, quality: 70));
}

/// توليدُ مصغّرة JPEG ≤ 240px في عزلة (`compute` بالإنتاج، ومباشرةً في الاختبارات).
Future<Uint8List> generateXrayThumbAsync(Uint8List bytes) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return Future.value(encodeXrayThumbSync(bytes));
  }
  return compute(encodeXrayThumbSync, bytes);
}

/// م217 — **دالةٌ خالصة** (بلا قاعدةٍ ولا خزنةٍ ولا مزوّدات) تضغط صورةَ
/// الأشعة: نفسُ درجاتِ العرض والجودة، ونفسُ ارتدادِ الأصل إن لم يُفِد
/// الضغط، ومصغّرة ≤240px q70 ورابطِها base64.
///
/// وُجدت لتُنفَّذ في **عزلةٍ** عبر `compute` ([XrayStore.ingestAsync]):
/// فكُّ الترميز وتغييرُ الحجم وإعادةُ الترميز عملٌ حسابيٌّ ثقيل كان يجري
/// على خيط الواجهة فيُجمّد التطبيقَ ثوانيَ عند كل صورةٍ كبيرة (تدقيقُ
/// م214: صفرُ عزلاتٍ في المشروع كلِّه). وكونُها عليا المستوى وخالصةً هو
/// شرطُ `compute` نفسُه.
XrayCompressed compressXray(Uint8List bytes) {
  final sizeMb = bytes.length / (1024 * 1024);
  // م217 — فكُّ الترميز محاطٌ بحماية: مُرمِّزاتُ الحزمة ترمي `RangeError`
  // خاماً على بايتاتٍ مقطوعةٍ أو ليست صورةً (قِيس)، فيصل المستخدمَ خطأٌ
  // تقنيٌّ غيرُ مفهوم بدل الرسالة العربية. النتيجةُ الوظيفية كما كانت:
  // ملفٌ لا يُقرأ يُرفض — لكن برسالةٍ صحيحة.
  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } catch (_) {
    decoded = null;
  }
  if (decoded == null) {
    throw Exception('تعذّر قراءة الصورة');
  }
  // درجات الضغط نفسها (عرض أقصى + جودة) بحسب الحجم.
  final (maxWidth, quality) = sizeMb > 10
      ? (1200, 50)
      : sizeMb > 5
          ? (1600, 60)
          : sizeMb > 2
              ? (1800, 70)
              : (2000, 80);
  final full = decoded.width > maxWidth
      ? img.copyResize(decoded, width: maxWidth)
      : decoded;
  var fullBytes = Uint8List.fromList(img.encodeJpg(full, quality: quality));
  if (fullBytes.length >= bytes.length) fullBytes = bytes; // كما في الأصل

  // مصغرة ≤240px q0.7 (للذاكرة المنخفضة).
  final img.Image thumb;
  if (decoded.width <= kXrayThumbMaxDim && decoded.height <= kXrayThumbMaxDim) {
    thumb = decoded;
  } else if (decoded.width >= decoded.height) {
    thumb = img.copyResize(decoded, width: kXrayThumbMaxDim);
  } else {
    thumb = img.copyResize(decoded, height: kXrayThumbMaxDim);
  }
  final thumbBytes = Uint8List.fromList(img.encodeJpg(thumb, quality: 70));
  return XrayCompressed(
    full: fullBytes,
    thumb: thumbBytes,
    thumbDataUrl: 'data:image/jpeg;base64,${base64Encode(thumbBytes)}',
    checksum: sha256.convert(fullBytes).toString(),
  );
}

/// م217 — مُشغّلُ الضغط: عزلةٌ في الإنتاج، ونداءٌ مباشرٌ في الاختبارات.
///
///  `compute` تُنشئ عزلةً حقيقية، و`pumpAndSettle` في `flutter_test` **لا
///  ينتظرها** (قِيس: عشرةُ اختباراتِ واجهةٍ قائمة في م15 سقطت لأن الشريطَ
///  لم يظهر بعد). ولأن الاختباراتَ تقيس سلوكَ الواجهة لا آليةَ الخيوط،
///  نُجري الضغطَ فيها مباشرةً — بنفسِ الدالة الخالصة ونفسِ النتيجة تماماً.
///  والإنتاجُ يبقى معزولاً، وهو موضعُ العطل الحقيقي (تجميدُ الواجهة).
Future<XrayCompressed> _runCompress(Uint8List bytes) {
  // `FLUTTER_TEST` يضبطه مُشغّلُ الاختبارات وحدَه — غيرُ موجودٍ في أي
  // بناءِ إصدارٍ على أي منصّة.
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return Future.value(compressXray(bytes));
  }
  return compute(compressXray, bytes);
}

class XrayIngestResult {
  const XrayIngestResult({
    required this.key,
    required this.thumbDataUrl,
    required this.storedBytes,
  });

  final String key;
  final String thumbDataUrl;

  /// م191/أ — حجم النسخة الكاملة **بعد الضغط** كما كُتبت في الخزنة.
  /// كان المنادي يحجز الحصة بحجم الملف الخام قبل التصغير — وهو أكبر من
  /// الحقيقة بأضعاف — فتُرفض صورٌ والمساحة متوفرة. إعادتُه هنا تُغني عن
  /// إعادة قراءة الملف وفكِّ تشفيره لمجرد معرفة حجمه.
  final int storedBytes;
}

class XrayStore {
  /// م83 — [encryptionKey] يحوّل تخزين الصور إلى خزنة SQLCipher.
  ///
  /// تمريرُ `null` يُبقي السلوك السابق حرفياً (ملفات `.jpg` في المجلد
  /// نفسه بالأسماء نفسها)، فالاختبارات القائمة ووضعُ `DB_PLAINTEXT` لا
  /// يتغيّران. والإنتاج يمرّر المفتاح، فتخرج الأشعة من العراء.
  XrayStore({
    required this.repos,
    required this.baseDir,
    required this.uid,
    String? encryptionKey,
    BlobVault? vault,
  }) : _vault = vault ??
            (encryptionKey == null || encryptionKey.isEmpty
                ? PlainFileVault(p.join(baseDir, 'xray_images'))
                : EncryptedBlobVault(
                    dir: p.join(baseDir, 'xray_images'),
                    hexKey: encryptionKey,
                  ));

  final Repositories repos;
  final String baseDir;
  final String uid;

  /// خلفية التخزين — العقد بالبايتات، فالمسارات لا تُسرَّب خارج هنا.
  final BlobVault _vault;

  Directory get _imagesDir => Directory(p.join(baseDir, 'xray_images'));

  /// يُغلق مقبض الخزنة. يستدعيه مزوّد Riverpod عند التخلّص.
  void close() => _vault.close();

  /// ينقل صور ما قبل التشفير إلى الخزنة مرّة واحدة (عمليةٌ عديمة الأثر).
  VaultMigrationResult migratePlainImages() => migratePlainImagesIntoVault(
        imagesDir: _imagesDir.path,
        vault: _vault,
      );

  String _safeName(String key) =>
      key.replaceAll(RegExp(r'[^A-Za-z0-9؀-ۿ._-]'), '_');

  /// أسماءُ المدخلات هي أسماء الملفات القديمة نفسها — فالترحيل مطابقةٌ
  /// مباشرة، ولا يحتاج جدول ربط.
  String _nameOf(String key) => '${_safeName(key)}.jpg';

  String _thumbNameOf(String key) => '${_safeName(key)}.thumb.jpg';

  /// م217 — مخبأُ المصغّرات في الذاكرة (مفتاحُ الصورة ← بايتاتُ المصغّرة).
  ///
  ///  الجذرُ المقيس (تدقيق م214): كلُّ بلاطةِ مصغّرةٍ في المعرض تقرأ خزنةً
  ///  **مشفَّرة** قراءةً متزامنة عند كل بناءٍ للشجرة، والمعرضُ `Wrap` بلا
  ///  تدوير — فأربعون صورةً تعني أربعين فكَّ تشفيرٍ في كل إطار.
  ///
  ///  ويُخبَّأ **ما جاء من الخزنة المحلية فقط**: هذا ملفٌ لا يتغير إلا عبر
  ///  [writeThumbBytes] أو [deleteXray] (كلاهما يُبطل المخبأ هنا). أما
  ///  المسارُ الاحتياطي (مصغّرةٌ داخل صفِّ قاعدةٍ وصلت بالمزامنة) فلا
  ///  يُخبَّأ إطلاقاً — فقد يتحدث الصفُّ بدمجٍ خلفيٍّ فتُعرض قيمةٌ بائتة.
  static const _thumbCacheCap = 48; // ≤240px q70 بسقف 48 صورة للأجهزة منخفضة الذاكرة
  final Map<String, Uint8List> _thumbCache = {};

  void _cacheThumb(String key, Uint8List bytes) {
    _thumbCache.remove(key);
    while (_thumbCache.length >= _thumbCacheCap) {
      // إخلاءُ الأقدم استخداماً (ترتيبُ الإدخال مضمونٌ في Dart).
      _thumbCache.remove(_thumbCache.keys.first);
    }
    _thumbCache[key] = bytes;
  }

  /// حفظ مصغرة مسترجَعة من السحابة في الذاكرة المحلية.
  void writeThumbBytes(String key, Uint8List bytes) {
    _vault.write(_thumbNameOf(key), bytes);
    _cacheThumb(key, bytes); // الكتابةُ تُحدّث المخبأ وتحترم السقف 48
  }

  /// إدخال صورة أشعة: ضغط بنفس درجات uploadXrayImage + مصغرة + صف xrays.
  /// يعيد المفتاح؛ استدعِ addXrayKeyToConfig بعده لتحديث المعرض.
  XrayIngestResult ingest(
    String patientName,
    String fileName,
    Uint8List bytes, {
    String clinic = '',
    // م-عزل الهوية — هاتف المريض المفتوح: يُختم على صف xrays (patient_id
    // هوياتي) فتعزله استعلامات المستودع، وتُنسب صورةُ السميّ لهويته.
    Object? phone,
  }) {
    // م193 — عيادة قراءة-فقط: الصدّ **قبل أي أثر جانبي** (لا ملف خزنة ولا
    // صف) — لا اعتماداً على إخفاء الأزرار. يغطي كل مداخل الالتقاط والرفع
    // هاتفاً وسطح مكتب.
    final access = clinicAccessOf(repos.xrays.db);
    if (clinic.trim().isNotEmpty && access.isReadonly(clinic)) {
      throw ClinicReadonlyException(clinic.trim());
    }
    final sizeMb = bytes.length / (1024 * 1024);
    if (sizeMb > maxXrayFileSizeMb) {
      throw Exception(
          'حجم الملف (${sizeMb.toStringAsFixed(1)} MB) يتجاوز الحد المسموح ($maxXrayFileSizeMb MB)');
    }
    final key = 'xray/$uid/$patientName/${jsNow()}_$fileName';

    // م217 — الضغطُ نُقل إلى دالةٍ خالصةٍ مستقلة ([compressXray]) لتعمل
    // في **عزلةٍ** عبر [ingestAsync]: كان فكُّ الترميز وتغييرُ الحجم
    // وإعادةُ الترميز تجري على خيط الواجهة (صفرُ عزلاتٍ في المشروع كلِّه
    // — تدقيقُ م214)، فصورةُ أشعةٍ بـ12 ميغابايت تُجمّد التطبيقَ ثوانيَ.
    // والمنطقُ هو نفسُه حرفياً — انظر الدالة أدناه.
    final out = compressXray(bytes);
    final fullBytes = out.full;
    final thumbBytes = out.thumb;
    final thumbUrl = out.thumbDataUrl;

    // الحفظ المحلي أولاً (offline-first) — نظير IndexedDB.
    _vault.write(_nameOf(key), fullBytes);

    // م65 — المصغّرة تُحفظ ملفاً محلياً أيضاً، لا في الصف وحده. الجهاز
    // المُنشئ يقرأها من هنا فلا يعتمد على بقائها في الصف المتزامن، وهذا
    // ما يجعل إخراجها من حمولة المزامنة آمناً بلا أي فقد للمعاينة.
    writeThumbBytes(key, Uint8List.fromList(thumbBytes));

    repos.xrays.addXray(
      patientName,
      key,
      thumbnailData: thumbUrl,
      clinic: clinic,
      phone: phone,
      // م197 — حجمُ ما كُتب فعلاً بعد الضغط (لا حجم الأصل) — هو ما يُرفع.
      bytes: fullBytes.length,
      checksum: out.checksum,
      name: xrayDisplayName(fileName), // م355/أ
    );
    return XrayIngestResult(
      key: key,
      thumbDataUrl: thumbUrl,
      storedBytes: fullBytes.length,
    );
  }

  /// م217 — **إدخالٌ بلا تجميدِ واجهة:** الضغطُ (فكُّ ترميزٍ + تصغيرٌ +
  /// إعادةُ ترميز) يُنفَّذ في عزلةٍ عبر `compute`، ثم تُكتب الخزنةُ والصفُّ
  /// على الخيط الرئيسي (القاعدةُ ليست آمنةً للخيوط، والعزلةُ لا تملكها).
  ///
  /// نفسُ الحُرّاس ونفسُ النتيجة تماماً كـ[ingest] — والفرقُ أن خيطَ
  /// الواجهة يبقى حرّاً فلا يتجمّد التطبيقُ ثوانيَ عند صورةٍ كبيرة.
  /// و[ingest] المتزامنةُ باقيةٌ كما هي للاختبارات ولأي مسارٍ لا يحتمل
  /// الانتظار.
  Future<XrayIngestResult> ingestAsync(
    String patientName,
    String fileName,
    Uint8List bytes, {
    String clinic = '',
    Object? phone,
  }) async {
    // الحُرّاس **قبل** أي عمل (نفسُ ترتيب [ingest]): لا عزلةَ تُشغَّل ولا
    // بايتَ يُكتب لعيادةٍ محميّة أو ملفٍ فوق الحد.
    final access = clinicAccessOf(repos.xrays.db);
    if (clinic.trim().isNotEmpty && access.isReadonly(clinic)) {
      throw ClinicReadonlyException(clinic.trim());
    }
    final sizeMb = bytes.length / (1024 * 1024);
    if (sizeMb > maxXrayFileSizeMb) {
      throw Exception(
          'حجم الملف (${sizeMb.toStringAsFixed(1)} MB) يتجاوز الحد المسموح ($maxXrayFileSizeMb MB)');
    }
    final key = 'xray/$uid/$patientName/${jsNow()}_$fileName';

    final out = await _runCompress(bytes);

    _vault.write(_nameOf(key), out.full);
    writeThumbBytes(key, out.thumb);
    repos.xrays.addXray(
      patientName,
      key,
      thumbnailData: out.thumbDataUrl,
      clinic: clinic,
      phone: phone,
      bytes: out.full.length,
      checksum: out.checksum,
      name: xrayDisplayName(fileName), // م355/أ
    );
    return XrayIngestResult(
      key: key,
      thumbDataUrl: out.thumbDataUrl,
      storedBytes: out.full.length,
    );
  }

  /// QA exact-ID append: reuse the normal off-UI-isolate compression but
  /// do not write anything until the caller has verified the current owner.
  Future<XrayCompressed> prepareExactXray(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxXrayFileSizeMb * 1024 * 1024) {
      throw ArgumentError('Invalid X-ray image size');
    }
    return _runCompress(bytes);
  }

  /// Store a new image under a non-PHI, unique temporary upload key. The
  /// synchronous callback must commit its exact pending DB row atomically.
  /// A failed transaction removes ONLY the two newly created vault objects;
  /// no row or previously existing image can be overwritten or deleted.
  /// A process kill between vault write and SQL commit may leave an encrypted
  /// orphan, never a committed row with missing original bytes.
  T withNewExactImage<T>(
    String key, XrayCompressed image, T Function() commit,
  ) {
    if (!key.startsWith('xray/$uid/qa-exact/') ||
        !RegExp(r'^[a-z0-9][a-z0-9-]{15,95}\.jpg$')
            .hasMatch(key.split('/').last) ||
        key.split('/').length != 4 ||
        repos.db.getOwnerUid() != uid || repos.db.isInTransaction ||
        _vault.exists(_nameOf(key)) || _vault.exists(_thumbNameOf(key)) ||
        repos.db.queryFirst('SELECT 1 FROM xrays WHERE id=?', [key]) != null) {
      throw StateError('Exact image key already exists or owner changed');
    }
    try {
      _vault.write(_nameOf(key), image.full);
      writeThumbBytes(key, image.thumb);
      return commit();
    } catch (_) {
      // Never call deleteXray, which would create a synchronized tombstone.
      try { _vault.delete(_nameOf(key)); } catch (_) {}
      try { _vault.delete(_thumbNameOf(key)); } catch (_) {}
      _thumbCache.remove(key);
      rethrow;
    }
  }

  /// النسخة الكاملة (الملف المحلي)، أو المصغرة عند غيابه — نظير سلوك العارض
  /// حين لا تتوفر النسخة الكاملة أوفلاين.
  Uint8List? fullImageBytes(String key) =>
      _vault.read(_nameOf(key)) ?? thumbnailBytes(key);

  /// بايتات الملف المحلي فقط (بلا تراجع للمصغرة) — لخط أنابيب الرفع.
  Uint8List? fileBytes(String key) => _vault.read(_nameOf(key));

  /// كتابة بايتات تحت مفتاح (إعادة تخطيط المفتاح المؤقت ← مفتاح الخادم).
  void writeFileBytes(String key, Uint8List bytes) =>
      _vault.write(_nameOf(key), bytes);

  /// حذف الملف المحلي لمفتاح.
  void deleteFile(String key) => _vault.delete(_nameOf(key));

  /// مصغرة: الملف المحلي أولاً ثم صف xrays.
  ///
  /// م65 — قُلب الترتيب عمداً. الملف المحلي يُكتب عند الإدخال وعند
  /// الاسترجاع من R2، فهو المصدر المتاح دائماً وقراءته لا تتطلب فك
  /// ترميز base64 في كل بناء. والصف يبقى تراجعاً للصفوف القديمة التي
  /// أُنشئت قبل هذا التغيير ولوضع «بلا R2» حيث تسافر المصغّرة.
  /// م217 — ويُخبَّأ الناتجُ من الخزنة (انظر [_thumbCache]): البلاطاتُ في
  /// المعرض تقرأ هذه الدالةَ في كل بناء، وكانت كلُّ قراءةٍ فكَّ تشفيرٍ
  /// كاملاً. المسارُ الاحتياطي (صفُّ القاعدة) لا يُخبَّأ — قد يتحدث بدمج.
  Uint8List? thumbnailBytes(String key) {
    final hit = _thumbCache[key];
    if (hit != null) {
      _cacheThumb(key, hit); // LRU touch
      return hit;
    }
    final fromVault = _vault.read(_thumbNameOf(key));
    if (fromVault != null) {
      _cacheThumb(key, fromVault);
      return fromVault;
    }
    return dataUrlBytes(repos.xrays.getThumbnail(key));
  }

  /// م354 — المصغّرةُ من **المخبأ المحلي وحدَه** (الذاكرةُ ثم ملفُ الخزنة) —
  /// بلا تراجعٍ إلى صفِّ القاعدة (`WHERE file_key = ?` بلا فهرسٍ = مسحٌ كامل
  /// لكل أيقونةِ مجلدٍ ظاهرة) وبلا أي طلبٍ من السحابة. لمعايناتِ مجلدات
  /// المستكشف: تظهر إن كانت هنا، وإلا أيقونةُ مجلدٍ عادية.
  Uint8List? localThumbnailBytes(String key) {
    if (key.isEmpty) return null;
    final hit = _thumbCache[key];
    if (hit != null) {
      _cacheThumb(key, hit);
      return hit;
    }
    final fromVault = _vault.read(_thumbNameOf(key));
    if (fromVault != null) _cacheThumb(key, fromVault);
    return fromVault;
  }

  /// حذف صورة: شاهدة على صف xrays (يتزامن) + حذف الملفين المحليين.
  /// (طابور حذف R2 السحابي في م5.)
  void deleteXray(String key) {
    repos.xrays.delete(key);
    _vault.delete(_nameOf(key));
    _vault.delete(_thumbNameOf(key));
    _thumbCache.remove(key); // م217 — لا مصغّرةَ شبحيةً بعد الحذف
  }

  /// م217 — إبطالُ المخبأ يدوياً (تبديلُ حسابٍ أو مسحٌ مصنعي أو أي مسارٍ
  /// يُبدّل الخزنةَ من تحتنا). أفضلُ جهدٍ ورخيصٌ: الإعادةُ من الخزنة.
  void clearThumbCache() => _thumbCache.clear();

  /// م133 — إزالة مصغّرة واحدة من المخبأ عند استبدال المفتاح المؤقت بمفتاح الخادم.
  void evictThumbCache(String key) => _thumbCache.remove(key);

  /// م217 — حذفُ **ملفِ** المصغّرة من الخزنة وحده (لا الصفّ ولا النسخة
  /// الكاملة). يُستعمل في تحرير المساحة وفي إثبات أن المخبأ يعمل.
  void deleteThumbFile(String key) => _vault.delete(_thumbNameOf(key));
}
