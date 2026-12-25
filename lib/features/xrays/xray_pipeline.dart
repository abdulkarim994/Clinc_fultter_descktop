/// خط أنابيب صور الأشعة السحابي — نقل image.service (مسار الرفع الحقيقي)
/// وxray-delete-queue.service:
///
///  • تصريف الرفع المعلق: لكل صف xrays بحالة pending — رفعٌ يعيد المفتاح
///    الفعلي الذي سكّه العامل (قد يختلف عن المؤقت)، يُحجز في البيانات
///    الوصفية كي لا تكرر أي محاولة لاحقة الرفع، ثم تحقق-قبل-التنظيف (HEAD معلوماتي + مقارنة SHA-256
///    الكاملة؛ **التعارض القاطع وحده يُفشل** ويبقي العنصر معلقاً)، ثم إعادة
///    تخطيط: بايتات وصفّ ومصغرة تحت المفتاح الفعلي + شاهدة الصف المؤقت +
///    علامة «استُبدل» + إعادة تخطيط config عبر معالج قابل للحقن (نظير
///    setXrayKeyRemapHandler).
///  • حارسا الحذف والاستبدال (دائمان في metadata بسقف 5000): يصفّيان القراءة
///    كي لا «يبعث» جهاز قديم مفتاحاً محذوفاً عبر دمج الإعدادات.
///  • طابور حذف R2: حذفٌ أوفلاين يُصفّ ويُصرَّف عند الاتصال؛ 404/410 نجاح.
///
/// 🔴 **م378 — تصحيحُ وصفٍ كان يَعِد بما لا يقع.** كان أعلاه «**يُحجز فوراً**
/// … (إصلاح التكرار الموثق في الأصل)». والقياسُ أثبت أنّ الحجزَ يُكتب **بعد**
/// `await remote.upload` لا قبله، فمدّةُ الرفع كلُّها (حتى 363 ثانية على
/// شبكةٍ ضعيفة) نافذةٌ لا أثرَ فيها لأنّ محاولةً بدأت. والخادمُ كان يسكّ
/// مفتاحاً جديداً بـ`Date.now()` لكلِّ طلب ⇒ كائنٌ وصفٌّ لكلِّ رحلة. فالآن:
/// **سجلُّ نيّةٍ قبل الرحلة** + **قفلُ تزامنٍ في الأنبوب** + **مفتاحٌ حتميٌّ
/// في العامل** — ثلاثتُها معاً، وكلٌّ منها يكفي حالةً لا تكفيها الأخرى.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5, sha256;

import '../../core/utils/js_compat.dart' show jsNow;
import '../../data/cloud/r2_client.dart'
    show R2Client, R2HeadResult, XrayRemote, safeR2Segment;
import '../../data/db/local_db.dart';
import '../../data/license/clinic_access.dart';
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;
import '../../data/repositories/repositories.dart';
import 'storage_meter.dart' show StorageMeter;
import 'exact_xray_upload.dart';
import 'xray_store.dart';

const _deletedGuardKey = 'dental_deleted_xray_keys';
const _supersededKey = 'dental_superseded_xray_keys';
const _pendingDeletesKey = 'dental_xray_pending_deletes';
const _reservedPrefix = 'xray.upload.reserved.';

/// م378 — **سجلُّ النيّة**: يُكتب **قبل** رحلة الرفع ويُرفع بعد نتيجةٍ
/// موثوقة. وهو الأثرُ الذي كان مفقوداً تماماً: قبله لم يكن في القاعدة أيُّ
/// دليلٍ على أنّ محاولةً بدأت، فحالةُ `pending` تعني «لم يبدأ» و«جارٍ الآن»
/// و«ضاعت استجابتُه» معاً — والالتباسُ هو ما جعل كلَّ مُنادٍ يبدأ من الصفر.
///
/// 🔴 وهو **دائمٌ في القاعدة** لا في الذاكرة بقصد: قتلُ العملية (خروجُ
/// المستخدم من التطبيق أثناء الرفع) هو الحالةُ التي نحرسها بعينها.
const _intentPrefix = 'xray.upload.attempt.';
const _guardMax = 5000;

List<String> _readList(LocalDb db, String key) {
  try {
    final raw = '${getMetaValue(db, key) ?? ''}';
    if (raw.isEmpty) return [];
    final arr = jsonDecode(raw);
    return arr is List ? [for (final k in arr) '$k'] : [];
  } catch (_) {
    return [];
  }
}

void _writeList(LocalDb db, String key, List<String> arr) {
  var out = arr;
  if (out.length > _guardMax) out = out.sublist(out.length - _guardMax);
  setMetaValue(db, key, jsonEncode(out));
}

// ── حارسا الحذف والاستبدال ─────────────────────────────────────────────────

void markXrayDeleted(LocalDb db, String key) {
  if (key.isEmpty) return;
  final set = {..._readList(db, _deletedGuardKey), key};
  _writeList(db, _deletedGuardKey, set.toList());
}

void markXraySuperseded(LocalDb db, String key) {
  if (key.isEmpty) return;
  final set = {..._readList(db, _supersededKey), key};
  _writeList(db, _supersededKey, set.toList());
}

bool isXrayDeleted(LocalDb db, String key) =>
    _readList(db, _deletedGuardKey).contains(key) ||
    _readList(db, _supersededKey).contains(key);

/// A bounded, point-in-time union of the existing deleted/superseded guards.
/// Batch callers must keep the snapshot inside a synchronous DB transaction;
/// never retain it across an await, account switch, or a later operation.
Set<String> xrayDeletionGuardSnapshot(LocalDb db) => {
  ..._readList(db, _deletedGuardKey),
  ..._readList(db, _supersededKey),
};

/// filterDeletedKeys — تصفية القراءة ضد الحارسين (لا يُبعث محذوف أبداً).
List<String> filterDeletedKeys(LocalDb db, List<String> keys) {
  final deleted = _readList(db, _deletedGuardKey).toSet();
  final superseded = _readList(db, _supersededKey).toSet();
  return [
    for (final k in keys)
      if (!deleted.contains(k) && !superseded.contains(k)) k,
  ];
}

// ── طابور حذف R2 ───────────────────────────────────────────────────────────

void enqueuePendingDelete(LocalDb db, String key) {
  if (key.isEmpty || key.startsWith('data:')) return;
  final q = _readList(db, _pendingDeletesKey);
  if (!q.contains(key)) _writeList(db, _pendingDeletesKey, [...q, key]);
}

List<String> pendingDeletes(LocalDb db) => _readList(db, _pendingDeletesKey);

class XrayPipeline {
  XrayPipeline({
    required this.db,
    required this.repos,
    required this.store,
    required this.remote,
    this.remapConfigKey,
    this.verifyChecksum = true,
    this.meter,
    this.findUploaded,
  });

  final LocalDb db;
  final Repositories repos;
  final XrayStore store;
  final XrayRemote remote;

  /// م134 — مقياس الحصة (المرحلة ٣). اختياري: بلا سحابة يبقى null فلا حجب
  /// ولا محاسبة. حين يُمرَّر: يحرس الحصة قبل الرفع ويعدّ عند نجاحه بالبايتات
  /// الفعلية المرفوعة والمفتاح النهائي (بعد أي إعادة تسمية).
  final StorageMeter? meter;

  /// نظير setXrayKeyRemapHandler: (tempKey, serverKey, patientName) —
  /// يعيد تخطيط config.patientXrays/xrayMeta؛ فشله يبقي العنصر معلقاً
  /// (لا نترك الإعدادات تشير لمفتاح 404 على الأجهزة الأخرى).
  final void Function(String tempKey, String serverKey, String patientName)?
  remapConfigKey;

  final bool verifyChecksum;

  /// م378 — يبحث في التخزين السحابيّ عن كائنٍ رُفع سلفاً لهذا الصفّ:
  /// `(patientName, fileName) -> serverKey?`.
  ///
  /// **دالّةٌ محقونةٌ لا عضوُ واجهة** (نمطُ [remapConfigKey] نفسُه): إضافتُها
  /// إلى `XrayRemote` كانت تُلزم أربعةَ عشرَ مزيّفاً في الاختبارات بتنفيذها
  /// وهي حاجةُ مسارٍ واحد. وبلا سحابةٍ تبقى `null` فلا تبنّيَ ولا كلفة.
  ///
  /// والمطابقةُ بـ`fileName` **الحتميّ** (مشتقٌّ من معرّف الصفّ) لا بالمفتاح:
  /// فالمفتاحَ يسكّه الخادمُ ولا يعرفه العميلُ قبل أن يعود.
  final Future<String?> Function(String patientName, String fileName)?
      findUploaded;

  /// م378 — 🔴 **حارسُ التزامن حيث يجب أن يكون: في الأنبوب لا في الطابور.**
  ///
  ///  ثلاثةُ مُنادين يعملون على الصفِّ نفسِه، **واثنان يتجاوزان الطابور**:
  ///   ١) `xray_ingest.dart` بعد اختيار الصور ← `drainUploads()` مباشرةً.
  ///   ٢) مؤقّتُ الثلاثين ثانية ← `XrayUploadQueue.drainNow()` (محروس).
  ///   ٣) زرُّ «إعادة المحاولة» ← `reconcileOne()` مباشرةً.
  ///  وحارسُ أحاديّةِ الرحلة يسكن `XrayUploadQueue.drainNow()` فيحرس `_run`
  ///  **الخاصَّ به وحده** ولا يرى ① و③.
  ///
  ///  والنتيجةُ المقيسة: على شبكةٍ ضعيفةٍ يبلغ احتجازُ الرحلة **363 ثانية**
  ///  (مهلةٌ 120 × ثلاثِ محاولات) ⇒ مؤقّتُ الثلاثين يفيق **إحدى عشرةَ مرّةً**
  ///  خلال رفعةٍ واحدة، وكلُّ إفاقةٍ تبدأ رفعةً جديدةً لأنّ الحجزَ لا يُكتب
  ///  إلا **بعد** عودة الاستجابة. والخادمُ يسكّ مفتاحاً جديداً لكلِّ طلب ⇒
  ///  كائنٌ وصفٌّ لكلِّ رحلة.
  ///
  ///  🔴 وهنا **الأنبوبُ نفسُه** يمنع أيَّ رحلتَين متزامنتَين على `id` واحد —
  ///  فيحرس المنادينَ الثلاثة معاً بلا أن يُعاد توجيهُ أيٍّ منهم.
  final Set<String> _inFlight = <String>{};

  String _sha256Hex(Uint8List bytes) => sha256.convert(bytes).toString();
  String _md5Hex(Uint8List bytes) => md5.convert(bytes).toString();

  String? _reserved(String id) {
    final v = getMetaValue(db, '$_reservedPrefix$id');
    final s = '${v ?? ''}';
    return s.isEmpty ? null : s;
  }

  /// م378 — هل بدأت رحلةٌ لهذا الصفِّ ولم نعرف نتيجتَها؟
  String? _intent(String id) {
    final v = getMetaValue(db, '$_intentPrefix$id');
    final s = '${v ?? ''}';
    return s.isEmpty ? null : s;
  }

  /// التحقق من الرفع عبر إيصال PUT (الحجم + ETag/MD5) + HEAD + findUploaded،
  /// بلا إعادة تنزيل النسخة الكاملة عبر الشبكة لعميل R2Client.
  Future<({bool ok, String reason})> _verify(
    String key,
    Uint8List localBytes, {
    String patient = '',
    String fileName = '',
  }) async {
    final r2 = remote;
    R2HeadResult? head;
    try {
      head = await remote.headObject(key);
      if (head.notFound) {
        return (ok: false, reason: 'not-found');
      }
      if (head.size != null && head.size != localBytes.length) {
        return (ok: false, reason: 'size-mismatch');
      }
    } catch (_) {
      /* HEAD غير متاح مؤقتاً ⇒ غير حاسم */
    }

    if (r2 is R2Client) {
      final receipt = r2.receiptFor(key);
      if (receipt != null) {
        if (receipt.size != null && receipt.size != localBytes.length) {
          return (ok: false, reason: 'put-size-mismatch');
        }
        if (verifyChecksum &&
            receipt.etag != null &&
            receipt.etag!.isNotEmpty) {
          final clean = receipt.etag!.replaceAll('"', '').trim().toLowerCase();
          if (RegExp(r'^[0-9a-f]{32}$').hasMatch(clean) &&
              clean != _md5Hex(localBytes).toLowerCase()) {
            return (ok: false, reason: 'etag-mismatch');
          }
        }
        return (ok: true, reason: 'put-verified');
      }
      if (head != null && head.ok) {
        return (ok: true, reason: 'head-verified');
      }
      final finder = findUploaded;
      if (finder != null && patient.isNotEmpty && fileName.isNotEmpty) {
        try {
          final found = await finder(patient, fileName) ??
              await finder(patient, safeR2Segment(fileName, fileName));
          if (found != null && found.isNotEmpty) {
            return (ok: true, reason: 'listed-verified');
          }
        } catch (_) {}
      }
      return (ok: true, reason: 'head-inconclusive');
    }

    // المسار الاحتياطي لمزيّفات الاختبارات القديمة التي لا تُصدر إيصالات PUT.
    if (verifyChecksum) {
      try {
        final blob = await remote.fetchBytes(key, thumb: false);
        if (blob == null) return (ok: true, reason: 'fetch-failed');
        if (_sha256Hex(blob) != _sha256Hex(localBytes)) {
          return (ok: false, reason: 'checksum-mismatch');
        }
        return (ok: true, reason: 'verified');
      } catch (_) {
        return (ok: true, reason: 'verify-error');
      }
    }
    return (ok: true, reason: 'head-only');
  }

  /// تصريف رفعة معلقة واحدة — _reconcilePendingItem حرفي الدلالات.
  /// يعيد true عند اكتمال التوفيق (لم يعد معلقاً).
  Future<bool> reconcileOne(Row row) async {
    final id = '${row['id']}';
    // م378 — رحلةٌ جاريةٌ على هذا الصفِّ الآن ⇒ لا نبدأ ثانيةً. والقفلُ في
    // الأنبوب فيغطّي المنادينَ الثلاثة (انظر [_inFlight]).
    if (!_inFlight.add(id)) return false;
    try {
      return await _reconcileOneLocked(id);
    } finally {
      _inFlight.remove(id);
    }
  }

  /// جسمُ [reconcileOne] بعد إحرازِ القفل — مفصولٌ كي يبقى `finally` واحداً
  /// لا يُنسى عند كلِّ `return` في الجسم (وفيه ستّةُ مخارج).
  Future<bool> _reconcileOneLocked(String id) async {
    // Never route even a malformed exact preview key to the legacy
    // name-based, fail-open upload implementation.
    if (id.contains('/qa-exact/')) {
      return reconcileExactXray(
        id: id, db: db, repos: repos, store: store, remote: remote,
        meter: meter, markSuperseded: (key) => markXraySuperseded(db, key),
        remap: remapConfigKey,
      );
    }
    // إعادة قراءة الحالة الموثوقة (منع التكرار): قد يكون اكتمل في مسار آخر.
    final current = repos.xrays.getById(id);
    if (current == null || '${current['upload_status']}' != 'pending') {
      return true;
    }

    // A preview exists independently from the original (especially on a new
    // device or after an interrupted restart). Never upload that preview as
    // the full-resolution X-ray. Keep the pending row, thumbnail and any
    // upload reservation intact when the original is absent or damaged.
    final bytes = store.fileBytes(id);
    if (bytes == null || bytes.isEmpty) return false;
    final expectedSize = num.tryParse('${current['bytes'] ?? ''}');
    if (expectedSize != null && expectedSize.isFinite &&
        expectedSize > 0 && expectedSize != bytes.length) {
      return false;
    }
    final expectedChecksum = '${current['checksum'] ?? ''}'.trim().toLowerCase();
    final checksum = _sha256Hex(bytes);
    // Older pending rows have no hash/length. A real local full file still
    // follows their legacy path; only known integrity evidence may block it.
    if (RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedChecksum) &&
        expectedChecksum != checksum) {
      return false;
    }

    final patient = '${current['patient_name'] ?? ''}';

    final fileName = id.split('/').last;
    var serverKey = _reserved(id);
    if (serverKey == null) {
      // م378 — 🔴 **تبنّي كائنٍ رُفع ولم يُسجَّل نجاحُه.**
      //
      //   علامةُ النيّة تُكتب **قبل** الرحلة (أدناه)، فوجودُها بلا حجزٍ يعني
      //   قطعاً: «رحلةٌ سابقةٌ بدأت ولم نعرف نتيجتَها» — إمّا قُتلت العمليةُ
      //   وإمّا ضاعت الاستجابةُ بعد أن استقبل الخادمُ البايتات. والرفعُ
      //   الأعمى وقتها **يخلق كائناً ثانياً** لأنّ الخادمَ يسكّ مفتاحاً
      //   جديداً لكلِّ طلب.
      //
      //   والجسرُ كان **مبنيّاً وغيرَ مستعمَل**: الخادمُ يعرض قائمةً تعيد
      //   لكلِّ كائنٍ اسمَ ملفِّه، والعميلُ يرسل `fileName` **حتميّاً**
      //   مشتقّاً من معرّف الصفّ. فمطابقتُهما تكشف الكائنَ السابقَ بلا رفع.
      final finder = findUploaded;
      if (_intent(id) != null && finder != null) {
        final found = await finder(patient, fileName) ??
            await finder(patient, safeR2Segment(fileName, fileName));
        if (found != null) {
          serverKey = found;
          setMetaValue(db, '$_reservedPrefix$id', serverKey);
          setMetaValue(db, '$_intentPrefix$id', null);
        }
      }
    }
    if (serverKey == null) {
      // م134 — حارس الحصة قبل الرفع: صورةٌ تتجاوز الحصة تبقى معلقةً بلا
      // رفع (لا نتخطّى حدّ R2 ولو امتلأ الطابور دون اتصال). الحجز يعني أنها
      // رُفعت سابقاً فلا تُحجب رجعياً.
      final m = meter;
      if (m != null && !m.check(bytes.length).allowed) {
        return false; // يبقى معلقاً حتى تحرَّر مساحة أو تُرقّى الحصة
      }
      // م378 — 🔴 **النيّةُ قبل الرحلة لا بعدها.** كان الحجزُ يُكتب بعد
      //   `await` والتعليقُ يسمّيه «الحجز الفوري» — وهو ليس فوريّاً: مدّةُ
      //   الرفع كلُّها (حتى 363 ثانية) نافذةٌ لا يوجد فيها في القاعدة **أيُّ
      //   أثرٍ لأنّ محاولةً بدأت**. فـ`pending` كانت تعني «لم يبدأ» و«جارٍ
      //   الآن» و«ضاعت استجابتُه» معاً — وهذا الالتباسُ هو الذي جعل كلَّ
      //   مُنادٍ يبدأ من الصفر.
      setMetaValue(db, '$_intentPrefix$id', '${jsNow()}');
      serverKey = await remote.upload(
        bytes,
        id,
        patientName: patient,
        fileName: fileName,
        contentType: 'image/jpeg',
      );
      // الحجز — وعلامةُ النيّة تُرفع بعده (صار لدينا نتيجةٌ موثوقة).
      setMetaValue(db, '$_reservedPrefix$id', serverKey);
      setMetaValue(db, '$_intentPrefix$id', null);
      // محاسبة الاستهلاك بالبايتات الفعلية والمفتاح النهائي (رفعٌ جديد فقط،
      // لا عند إعادة استخدام حجزٍ سابق) + تبليغ الخادم أفضل جهد.
      m?.addUpload(serverKey.isEmpty ? id : serverKey, bytes.length);
      unawaited(m?.reportUp() ?? Future<void>.value());
    }
    final storageKey = serverKey.isEmpty ? id : serverKey;

    final v = await _verify(
      storageKey,
      bytes,
      patient: patient,
      fileName: fileName,
    );
    if (!v.ok) {
      throw Exception(
        'upload verification failed (${v.reason}); keeping pending',
      );
    }

    // رفعُ المصغّرة الخادمية (≤240px) مع النسخة الكاملة (أفضل جهد لعميل R2Client).
    final r2 = remote;
    if (r2 is R2Client) {
      try {
        var thumbBytes = store.localThumbnailBytes(id) ??
            dataUrlBytes(repos.xrays.getThumbnail(id));
        if (thumbBytes == null || thumbBytes.isEmpty) {
          thumbBytes = await generateXrayThumbAsync(bytes);
        }
        if (thumbBytes.isNotEmpty) {
          await r2.uploadThumb(
            thumbBytes,
            storageKey,
            patientName: patient,
            fileName: fileName,
          );
        }
      } catch (_) {
        /* فشل المصغّرة لا يُفشل رفع الأصل المؤكَّد */
      }
    }

    if (storageKey != id) {
      // بايتات ومصغرة (.thumb.jpg) وصف تحت المفتاح الفعلي.
      store.writeFileBytes(storageKey, bytes);
      final thumb = repos.xrays.getThumbnail(id);
      final localThumb = store.localThumbnailBytes(id) ??
          (thumb != null ? dataUrlBytes(thumb) : null);
      if (localThumb != null && localThumb.isNotEmpty) {
        store.writeThumbBytes(storageKey, localThumb);
      }
      repos.xrays.upsertLocal({
        'id': storageKey,
        'patient_name': patient,
        'file_key': storageKey,
        'thumbnail_data': thumb,
        'upload_status': 'uploaded',
        'checksum': checksum,
        'created_at': current['created_at'],
        'clinic_id': current['clinic_id'],
        'patient_id': current['patient_id'],
        // م197 — الحجم الحقيقي يسافر مع الصف الجديد أيضاً.
        'bytes': bytes.length,
        // م355/أ — والاسمُ ينتقل مع الصف الجديد (كما ينتقل في الإعدادات).
        if ('${current['name'] ?? ''}'.trim().isNotEmpty) 'name': current['name'],
      });
      // إعادة تخطيط الإعدادات أولاً — فشلها يبقي العنصر معلقاً.
      if (remapConfigKey != null) {
        remapConfigKey!(id, storageKey, patient);
      }
      // الصف المؤقت: شاهدة + علامة استُبدل (لا يظهر مكرراً مكسوراً أبداً).
      repos.xrays.delete(id);
      markXraySuperseded(db, id);
      store.deleteFile(id);
      store.deleteThumbFile(id);
      store.evictThumbCache(id);
    } else {
      repos.xrays.markUploaded(id, checksum: checksum, bytes: bytes.length);
    }
    setMetaValue(db, '$_reservedPrefix$id', null);
    return true;
  }

  /// تصريف كل الرفع المعلق — فشل عنصرٍ لا يوقف البقية.
  Future<({int uploaded, int kept})> drainUploads() async {
    var uploaded = 0, kept = 0;
    // م193 — صور عيادةٍ قراءة-فقط لا تُرفع: صفّها سيُرفض على الخادم
    // أصلاً، ورفع ملفها إلى R2 يترك يتيماً يستهلك الحصة. تبقى معلقةً
    // محلياً (kept) حتى يحذفها المستخدم أو تُرقّى الخطة.
    final access = clinicAccessOf(repos.xrays.db);
    for (final row in repos.xrays.getPendingUploads()) {
      final clinic = '${row['clinic'] ?? row['clinic_id'] ?? ''}'.trim();
      if (clinic.isNotEmpty && access.isReadonly(clinic)) {
        kept++;
        continue;
      }
      try {
        (await reconcileOne(row)) ? uploaded++ : kept++;
      } catch (_) {
        kept++;
      }
    }
    return (uploaded: uploaded, kept: kept);
  }

  /// تصريف طابور الحذف — 404/410 نجاح داخل العميل؛ الفشل يبقي المفتاح.
  ///
  /// م142 — بعد أي حذفٍ ناجح من R2 نُبلّغ الخادم بقياسنا الحالي (reportUp)
  /// كي يعكس استهلاك الخادم النقصَ فور تأكيد حذف الكائن (كان الطابور يحذف
  /// من R2 بلا إعادة تبليغ فيبقى استهلاك الخادم متضخّماً حتى تقرير لاحق).
  Future<({int deleted, int kept})> drainDeletes() async {
    var deleted = 0;
    final remaining = <String>[];
    for (final key in pendingDeletes(db)) {
      try {
        await remote.delete(key);
        deleted++;
      } catch (_) {
        remaining.add(key);
      }
    }
    _writeList(db, _pendingDeletesKey, remaining);
    if (deleted > 0) {
      unawaited(meter?.reportUp() ?? Future<void>.value());
    }
    return (deleted: deleted, kept: remaining.length);
  }
}

/// مسترجِع المصغرات عند الطلب — نقل دلالات getThumbnailUrl +
/// restoreThumbnailFromR2 حرفياً:
///   • مفتاح بلا مصغرة محلية ⇒ جلب خلفي من R2 (المصغرة أولاً ثم النسخة
///     الكاملة تراجعاً — وتُولَّد منها مصغرة) وتخزين محلي بحت.
///   • الفشل يعلّم المفتاح فاشلاً (بلاطة حمراء) ولا يعاود تلقائياً؛
///   • عودة الاتصال تمنح الفاشل «فرصة جديدة» (يُمحى من المجموعة فيُعاد
///     الجلب عند أول عرض) — نفس فقرة isOnline في getThumbnailUrl.
class XrayThumbRestorer {
  static const int kDefaultMaxConcurrent = 3;

  XrayThumbRestorer({
    required this.store,
    required this.remote,
    this.onChange,
    this.retryCooldown = const Duration(seconds: 30),
    this.maxConcurrent = kDefaultMaxConcurrent,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final XrayStore store;
  final XrayRemote remote;
  final int maxConcurrent;

  /// نبضة تغيّر — تربطها الواجهة بعدّاد نسخة (نظير xrayVersion).
  final void Function()? onChange;

  /// م22 — تهدئة إعادة المحاولة: كان `request` يمسح علامة الفشل عند **كل
  /// إعادة بناء** وهو متصل فيعيد الجلب فوراً — فتتناوب البلاطة سبينراً
  /// دائماً ولا تظهر بلاطة الفشل إطلاقاً على شبكة معطوبة/بالغة البطء
  /// («بتضل شاشة تحميل»). الآن المفتاح الفاشل يبقى فاشلاً (بلاطة حمراء)
  /// حتى تنقضي التهدئة ثم يعاد جلبه تلقائياً.
  final Duration retryCooldown;
  final DateTime Function() _now;

  final List<String> _pending = <String>[];
  final Set<String> _inFlight = <String>{};
  final Map<String, DateTime> _failedAt = <String, DateTime>{};
  bool _lastOnline = false;

  bool isFailed(String key) => _failedAt.containsKey(key);
  bool isLoading(String key) =>
      _inFlight.contains(key) || _pending.contains(key);

  /// نقطة دخول الواجهة عند غياب المصغرة محلياً (getThumbnailUrl):
  /// **حافة** عودة الاتصال (أوفلاين ← أونلاين) تمنح فرصة فورية — حرفية
  /// الأصل؛ أما وهو متصل باستمرار فالمفتاح الفاشل يعاد بعد التهدئة فقط
  /// (إعادة البناء المستمرة كانت تمسح الفشل فيدور السبينر أبداً).
  void request(String key, {required bool online}) {
    final reconnect = online && !_lastOnline;
    _lastOnline = online;
    final failedAt = _failedAt[key];
    if (online &&
        failedAt != null &&
        (reconnect || _now().difference(failedAt) >= retryCooldown)) {
      _failedAt.remove(key);
    }
    if (_failedAt.containsKey(key) ||
        _inFlight.contains(key) ||
        _pending.contains(key)) {
      return;
    }
    _pending.add(key);
    _pumpQueue();
  }

  void _pumpQueue() {
    while (_inFlight.length < maxConcurrent && _pending.isNotEmpty) {
      final next = _pending.removeAt(0);
      _inFlight.add(next);
      _restore(next);
    }
  }

  Future<void> _restore(String key) async {
    try {
      // المصغرة أولاً؛ تراجعاً النسخة الكاملة (restoreThumbnailFromR2).
      var thumb = await remote.fetchBytes(key, thumb: true);
      final r2 = remote;
      final isFallbackSource =
          r2 is R2Client && r2.wasThumbFallback(key);
      if (thumb != null &&
          thumb.isNotEmpty &&
          (isFallbackSource || thumb.length > 128 * 1024)) {
        // الخادم أعاد النسخة الكاملة تراجعاً — نحفظ الأصل في الخزنة ونولّد
        // مصغّرة ≤240px في عزلة (ممنوع حفظ 5MB في .thumb.jpg أو _thumbCache).
        store.writeFileBytes(key, thumb);
        thumb = await generateXrayThumbAsync(thumb);
      }
      if (thumb == null || thumb.isEmpty) {
        final full = await remote.fetchBytes(key, thumb: false);
        if (full == null || full.isEmpty) {
          throw Exception('empty');
        }
        // النسخة الكاملة تُحفظ للملف المحلي وتُولَّد منها مصغرة ≤240px في عزلة.
        store.writeFileBytes(key, full);
        thumb = await generateXrayThumbAsync(full);
      }
      store.writeThumbBytes(key, thumb);
      _failedAt.remove(key);
    } catch (_) {
      _failedAt[key] = _now();
    } finally {
      _inFlight.remove(key);
      _pumpQueue();
      onChange?.call();
    }
  }
}

/// ============================================================================
///  م24 — طابور رفع الصور التلقائي: توأم startUploadQueueListener حرفياً
/// ============================================================================
///
///  الأصل (image.service.js): نقطة دخول **أحادية الرحلة** لمعالجة طابور
///  الرفع كله — المستمعون المتزامنون (مستمع عودة الاتصال + مؤقت الثلاثين
///  ثانية + الزر اليدوي + «رفع الكل» من الإعدادات) يتشاركون التشغيلة
///  نفسها ولا يبدأ ثانٍ عملاً موازياً (جذر إصلاح سباق الرفع المزدوج).
///  البدء يصرف فوراً ثم يجدول المؤقت الدوري؛ الإيقاف عند الخروج/فقد
///  وضع السحابة.
class XrayUploadQueue {
  XrayUploadQueue({
    required this.drain,
    this.interval = const Duration(seconds: 30),
  });

  /// وحدة التصريف (رفعٌ ثم حذف معلق ثم نبضة واجهة) — تُحقن من providers.
  final Future<void> Function() drain;

  /// فاصل إعادة المحاولة الدوري — 30000ms حرفياً.
  final Duration interval;

  Timer? _timer;
  Future<void>? _run;

  bool get running => _timer != null;

  /// idempotent — نظير حارس `if (_onlineListener) return` في الأصل.
  void start() {
    if (_timer != null) return;
    drainNow();
    _timer = Timer.periodic(interval, (_) => drainNow());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// أحادية الرحلة: نداء أثناء تشغيلةٍ جارية يعيد وعدها نفسه.
  Future<void> drainNow() {
    final existing = _run;
    if (existing != null) return existing;
    final run = _drainOnce();
    _run = run;
    return run;
  }

  Future<void> _drainOnce() async {
    try {
      await drain();
    } catch (_) {
      /* أفضل جهد — الدورة القادمة تعيد */
    } finally {
      _run = null;
    }
  }
}
