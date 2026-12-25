/// عميل عامل R2 (Cloudflare Worker) — نقل r2.service.js حرفياً:
///   POST   {worker}/upload?key=…   (Bearer + Content-Type + X-Patient-Name
///                                   — م259: تحمل **بصمةً** لا الاسمَ الصريح
///                                   + X-File-Name؛ الجسم = البايتات) — يعيد
///                                   JSON فيه المفتاح الفعلي الذي خزّن العامل
///                                   الكائن تحته (key|Key|path) — قد يختلف عن
///                                   المفتاح المؤقت المرسل.
///   GET    {worker}/image/{key}    (+ ?v=thumb للمصغرة الخادمية الاختيارية)
///   HEAD   {worker}/image/{key}    للتحقق قبل التنظيف (الحجم معلوماتي فقط)
///   DELETE {worker}/image/{key}    — 404/410 تُعامل نجاحاً («زال أصلاً»)
/// مهلة الرفع 120 ثانية ومحاولتا إعادة بتأخير 1s×(n+1) — نفس الثوابت.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:http/http.dart' as http;

const r2UploadTimeout = Duration(milliseconds: 120000);
const r2UploadMaxRetries = 2;

/// م259 (خارطةُ الطريق أ-4) — بصمةُ المريض بدل اسمِه الصريح في نقل الأشعة.
///
/// العلّةُ المقيسة على الإنتاج (2026-08-29):
/// ────────────────────────────────────────
/// كان اسمُ المريض يُرسل **نصاً صريحاً** في ترويسة `X-Patient-Name`،
/// والعاملُ يبني منه **مسارَ الكائن** في المخزن:
///
///     const key = `${userId}/${patientName}/${Date.now()}_${fileName}`
///
/// فالاسمُ ينتهي في ثلاثة مواضع دائمة: ترويسةٌ تُسجَّل في سجلات الوسائط،
/// ومسارُ الملف في Cloudflare، و**معرّفُ صفِّ الأشعة في Supabase** (المعرّفُ
/// **هو** المسار — مُثبَتٌ بالقياس: `<uid>/محمد حسن/1787…jpg`).
///
/// العلاج: تُرسل **بصمةٌ لا تُعكس** مكان الاسم.
///
/// 🔑 ولماذا تبقى الترويسةُ باسمها `X-Patient-Name`: العاملُ منشورٌ على
/// Cloudflare **ولا نملك نشرَه من هنا**. فإرسالُ البصمة في نفس الترويسة
/// يجعل العاملَ يبني `<uid>/<بصمة>/…` بلا تغييرِ سطرٍ فيه — يزول التسريبُ
/// من الترويسة **ومن المسار** معاً، ويبقى تجميعُ صور المريض الواحد سليماً
/// لأن البصمةَ حتميةٌ من الاسم.
///
/// ⚠️ والصورُ القديمةُ **لا تُمَس**: مفتاحُ كلِّ صورةٍ مخزَّنٌ في صفِّها
/// ويُقرأ حرفياً (ولا يُنادى مسارُ `/list/` إطلاقاً — مُتحقَّق)، فتغييرُ ما
/// نُرسله يمسّ **الرفعَ الجديد وحدَه**. وإعادةُ كتابة المفاتيح القديمة
/// تُيتّم الصورَ ⇒ ممنوعة، وتبقى أسماؤها في مساراتها القديمة (مُعلَن في
/// خارطة الطريق).
///
/// التطبيع: تُشذَّب المسافاتُ الطرفية وتُوحَّد الداخلية كي لا يتشعّب مريضٌ
/// واحدٌ إلى مجلدين لفرقِ مسافة.
String patientRef(String patientName) {
  final norm = patientName.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (norm.isEmpty) return 'anon';
  // 16 خانةً سداسيةً (64 بتاً): تكفي للتجميع، ولا تُعكس إلى الاسم.
  return sha256.convert(utf8.encode(norm)).toString().substring(0, 16);
}

/// تنقيةُ مقطع مسار R2 مطابقةً حرفياً لدالة `safeSegment` في العامل (`dental-xray-worker.js`).
String safeR2Segment(String? s, String fallback) {
  var cleaned = (s ?? '')
      .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
      .replaceAll(RegExp(r'\.{2,}'), '_');
  if (cleaned.startsWith('.')) {
    cleaned = '_${cleaned.substring(1)}';
  }
  if (cleaned.length > 120) cleaned = cleaned.substring(0, 120);
  return cleaned.isNotEmpty ? cleaned : fallback;
}

/// يطابق اسمَ الملف المعروض في `/list/` مع الاسم المحلي بعد التطهير (safeSegment).
bool matchesR2FileName(String listedName, String localFileName) {
  if (listedName.isEmpty || localFileName.isEmpty) return false;
  if (listedName == localFileName) return true;
  final clean = safeR2Segment(localFileName, '');
  if (clean.isNotEmpty && listedName == clean) return true;
  final encodedClean = safeR2Segment(Uri.encodeComponent(localFileName), '');
  return encodedClean.isNotEmpty && listedName == encodedClean;
}

/// نتيجةُ رفعٍ مؤكَّدةٌ من استجابة العامل (للتحقق من الحجم و ETag بلا إعادة تنزيل).
class R2UploadReceipt {
  const R2UploadReceipt({
    required this.key,
    this.size,
    this.etag,
    this.variant,
  });

  final String key;
  final int? size;
  final String? etag;
  final String? variant;
}

/// م-عزل — الرسالةُ التي يعرضها التطبيق لحساب عيادة (عضو) حين يرفض عاملُ
/// R2 رمزَه (403). العاملُ خارج المستودع ويلزم تحديثُه ليقبل رموزَ الأعضاء
/// ويفحص عضويتَهم على بادئة المالك — إلى أن يُحدَّث تبقى الأشعة غير متاحة
/// للعضو، **ولا يتعطّل شيءٌ آخر**.
const String kXrayMemberForbiddenAr =
    'صور الأشعة غير متاحة لحساب العيادة بعد — يلزم تحديث خادم الصور';

/// م-عزل — بادئةُ مفاتيح الأشعة في R2: معرّفُ **المستأجر** (المالك) لا معرّفُ
/// المستخدم الحاليّ. المالكُ: uid نفسُه (السلوك القائم حرفياً). العضوُ:
/// `tenant_id` — فتبقى صورُ العيادة كلُّها تحت بادئةٍ واحدة ولا تُنشأ بادئةٌ
/// باسم العضو. (العاملُ هو من يبني المفتاح الفعلي؛ يتلقّى هذه البادئة في
/// ترويسة `X-Tenant-Id` ويجب أن يتحقق منها بالعضوية — خارج المستودع.)
String r2KeyPrefix({required String authUid, String? memberTenantId}) {
  final t = (memberTenantId ?? '').trim();
  return t.isEmpty ? authUid : t;
}

/// م-عزل — رفضُ العامل لرمز العضو (403). يحمل الرسالةَ العربية الجاهزة.
class R2ForbiddenException implements Exception {
  const R2ForbiddenException([this.operation = '']);

  final String operation;

  String get message => kXrayMemberForbiddenAr;

  @override
  String toString() => 'R2ForbiddenException($operation): $message';
}

class R2HeadResult {
  const R2HeadResult({required this.ok, this.size, this.notFound = false, this.sha256});

  /// الكائن موجودٌ ومقروء (‏2xx).
  final bool ok;
  final int? size;
  /// Present only on an exact conditional-create object verified by the worker.
  final String? sha256;

  /// الخادم أكّد **الغياب** صراحةً (‏404/410) — لا مجرّد إخفاق قراءة.
  ///
  /// ⚠ التمييز حرجٌ لأمن البيانات: كان `ok:false` يعني «غير موجود **أو**
  /// أخفق النداء» معاً، فجهازٌ جديد يقرأ فهرس الأرشيف أثناء عطلٍ لحظيّ
  /// (‏5xx، مهلة، رمزٌ منتهٍ) كان يستنتج «الفهرس غائب ⇒ أول تشغيل» فيدهس
  /// فهرساً سليماً على الخادم ويُيتّم كل الحزم السابقة. الغياب لا يُعلَن
  /// إلا حين يقوله الخادم صراحةً بـ404. (رُصد بالتشغيل.)
  final bool notFound;
}

/// م378 — عنصرُ قائمةِ التخزين. [name] هو `fileName` الذي أرسله العميلُ عند
/// الرفع — وهو **حتميٌّ** مشتقٌّ من معرّف الصفّ، بخلاف [key] الذي يسكّه
/// الخادمُ ولا يعرفه العميلُ قبل عودة الاستجابة. فـ[name] هو **الجسرُ** بين
/// الاثنين، وبه نكشف كائناً رُفع ولم يُسجَّل نجاحُه.
class R2ListItem {
  const R2ListItem({required this.key, required this.name});
  final String key;
  final String name;
}

/// واجهة الطرف البعيد للصور — R2Client ينفذها والاختبارات تزيّفها،
/// فيبقى خط أنابيب الأشعة قابلاً للاختبار بلا شبكة (نفس فلسفة SyncTransport).
///
/// 🔴 م378 — **`list` مقصودةٌ خارجَ هذه الواجهة**: إضافتُها كانت تُلزم أربعةَ
/// عشرَ مزيّفاً في الاختبارات بتنفيذها، وهي حاجةُ مسارٍ واحد. فتُحقن دالّةً
/// في `XrayPipeline` بنمط `remapConfigKey` نفسِه — أقلُّ ما يكفي.
abstract interface class XrayRemote {
  Future<String> upload(Uint8List bytes, String key,
      {String patientName, String fileName, String contentType});
  Future<R2HeadResult> headObject(String key);
  Future<Uint8List?> fetchBytes(String key, {bool thumb});
  Future<void> delete(String key);
}

class R2Client implements XrayRemote {
  R2Client({
    required this.workerUrl,
    required this.accessToken,
    http.Client? httpClient,
    Future<void> Function(Duration)? delay,
    this.fetchTimeout = const Duration(seconds: 20),
    this.memberTenantId,
    this.onForbidden,
  })  : _http = httpClient ?? http.Client(),
        _delay = delay ?? Future<void>.delayed;

  final String workerUrl;
  final Future<String?> Function() accessToken;

  /// م-عزل — معرّف المستأجر لجهازِ **عضو** (يُقرأ عند كل طلب لأن العضوية قد
  /// تصل بعد بناء العميل). null/فارغ = مالك ⇒ لا ترويسة، والسلوك كما كان.
  final String? Function()? memberTenantId;

  /// م-عزل — يُنادى عند 403 (بعد تسجيله) فتُظهر الواجهة [kXrayMemberForbiddenAr].
  final void Function(String operation)? onForbidden;
  final http.Client _http;
  final Future<void> Function(Duration) _delay;

  /// م22 — سقف زمني لجلب الصورة/المصغرة: راديو ميت أو شبكة بالغة البطء
  /// كانا يعلّقان الجلب بلا نهاية فتبقى بلاطة المصغرة على السبينر أبداً
  /// (ويظل المفتاح «جارياً» فلا يعاد طلبه). المهلة تحوّل التعليق إلى فشل
  /// نظيف تعرضه الواجهة بلاطةً حمراء ويعاد المحاولة بعد تهدئة.
  final Duration fetchTimeout;

  static const int _maxTracked = 64;
  final Map<String, R2UploadReceipt> _receipts = <String, R2UploadReceipt>{};
  final Set<String> _thumbFallbacks = <String>{};

  R2UploadReceipt? receiptFor(String key) => _receipts[key];

  bool wasThumbFallback(String key) => _thumbFallbacks.contains(key);

  void _rememberReceipt(R2UploadReceipt receipt) {
    if (_receipts.length >= _maxTracked) {
      _receipts.remove(_receipts.keys.first);
    }
    _receipts[receipt.key] = receipt;
  }

  Future<Map<String, String>> _auth() async {
    final tenant = (memberTenantId?.call() ?? '').trim();
    return {
      'Authorization': 'Bearer ${await accessToken() ?? ''}',
      // م-عزل — للعضو فقط: بادئةُ المستأجر (انظر [r2KeyPrefix]).
      if (tenant.isNotEmpty) 'X-Tenant-Id': tenant,
    };
  }

  R2ForbiddenException _forbidden(String op) {
    try {
      onForbidden?.call(op);
    } catch (_) {/* إشعارُ الواجهة أفضلُ جهد */}
    return R2ForbiddenException(op);
  }

  String imageUrl(String key) =>
      '$workerUrl/image/${Uri.encodeComponent(key)}';

  R2UploadReceipt _parseUploadReceipt(http.Response res, String fallbackKey) {
    int? size;
    String? etag;
    String? variant;
    var outKey = fallbackKey;
    final hdrLen = res.headers['x-bytes-length'] ?? res.headers['content-length'];
    if (hdrLen != null) size = int.tryParse(hdrLen.trim());
    final hdrEtag = res.headers['etag']?.replaceAll('"', '').trim();
    if (hdrEtag != null && hdrEtag.isNotEmpty) etag = hdrEtag;

    try {
      final j = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      if (j is Map) {
        final k = j['key'] ?? j['Key'] ?? j['path'];
        if (k != null && '$k'.isNotEmpty) outKey = '$k';
        final rawSize = j['size'] ?? j['X-Bytes-Length'];
        if (rawSize is num) size = rawSize.toInt();
        final rawEtag = j['etag'] ?? j['ETag'];
        if (rawEtag != null && '$rawEtag'.trim().isNotEmpty) {
          etag = '$rawEtag'.replaceAll('"', '').trim();
        }
        final rawVar = j['variant'];
        if (rawVar != null && '$rawVar'.trim().isNotEmpty) {
          variant = '$rawVar'.trim();
        }
      }
    } catch (_) {}

    return R2UploadReceipt(
      key: outKey,
      size: size,
      etag: etag,
      variant: variant,
    );
  }

  /// رفعُ النسخة الكاملة عبر PUT إلى `/upload` مع حفظ إيصال الحجم و ETag.
  Future<R2UploadReceipt> uploadFull(
    Uint8List bytes,
    String key, {
    String patientName = '',
    String fileName = '',
    String contentType = 'image/jpeg',
  }) async {
    final cleanFileName =
        fileName.isEmpty ? '' : safeR2Segment(fileName, 'img.jpg');
    Object? lastError;
    for (var attempt = 0; attempt <= r2UploadMaxRetries; attempt++) {
      try {
        final res = await _http
            .put(
              Uri.parse('$workerUrl/upload?key=${Uri.encodeQueryComponent(key)}'),
              headers: {
                ...await _auth(),
                'Content-Type': contentType,
                // م259 — بصمةٌ لا الاسم (انظر [patientRef]).
                'X-Patient-Name': patientRef(patientName),
                'X-File-Name': cleanFileName,
              },
              body: bytes,
            )
            .timeout(r2UploadTimeout);
        // م-عزل — 403 ليست عطلاً عابراً: لا إعادةَ محاولة (ثلاثُ محاولاتٍ
        // بلا جدوى) — تُرمى فوراً وتُعلَم الواجهة.
        if (res.statusCode == 403) throw _forbidden('upload');
        if (res.statusCode >= 400) {
          throw Exception('Upload failed: ${res.statusCode}');
        }
        final receipt = _parseUploadReceipt(res, key);
        _rememberReceipt(receipt);
        return receipt;
      } on R2ForbiddenException {
        rethrow;
      } catch (e) {
        lastError = e;
        if (attempt < r2UploadMaxRetries) {
          await _delay(Duration(seconds: attempt + 1));
        }
      }
    }
    throw Exception('$lastError');
  }

  /// The new worker route is conditional and never falls back to legacy PUT.
  /// A 412 establishes existence only; the caller must verify the exact
  /// remote key and digest by HEAD before considering either outcome durable.
  Future<bool> supportsExactAppend(String owner) async {
    try {
      final response = await _http.get(
        Uri.parse('$workerUrl/qa-exact-append/v1'),
        headers: {...await _auth(), 'X-Tenant-Id': owner},
      ).timeout(fetchTimeout);
      if (response.statusCode != 200) return false;
      final value = jsonDecode(response.body);
      return value is Map && value['protocol'] == 1 &&
          value['conditional_create'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> putExactAppend({
    required Uint8List bytes,
    required String owner,
    required String exactPatientToken,
    required String fileName,
    required String expectedKey,
    required String expectedSha256,
    bool thumb = false,
  }) async {
    final response = await _http.put(
      Uri.parse('$workerUrl/qa-exact-append/v1${thumb ? '?v=thumb' : ''}'),
      headers: {
        ...await _auth(),
        'X-Tenant-Id': owner,
        'Content-Type': 'image/jpeg',
        'X-Patient-Name': patientRef(exactPatientToken),
        'X-File-Name': fileName,
        if (thumb) 'X-Xray-Variant': 'thumb',
      },
      body: bytes,
    ).timeout(r2UploadTimeout);
    if (response.statusCode == 412) return false;
    if (response.statusCode == 403) throw _forbidden('exact_append');
    if (response.statusCode != 200) {
      throw StateError('Exact X-ray conditional append unavailable');
    }
    final receipt = jsonDecode(response.body);
    if (receipt is! Map || receipt['protocol'] != 1 ||
        receipt['key'] != expectedKey || receipt['sha256'] != expectedSha256 ||
        receipt['size'] != bytes.length ||
        receipt['variant'] != (thumb ? 'thumb' : 'full')) {
      throw StateError('Conflicting exact X-ray upload receipt');
    }
    return true;
  }

  /// رفعُ المصغّرة الخادمية عبر `PUT ...?v=thumb` (أفضل جهد؛ يُعيد null عند التعذّر).
  Future<R2UploadReceipt?> uploadThumb(
    Uint8List thumbBytes,
    String key, {
    String patientName = '',
    String fileName = '',
    String contentType = 'image/jpeg',
  }) async {
    final cleanFileName =
        fileName.isEmpty ? '' : safeR2Segment(fileName, 'img.jpg');
    try {
      final res = await _http
          .put(
            Uri.parse(
              '$workerUrl/upload?key=${Uri.encodeQueryComponent(key)}&v=thumb',
            ),
            headers: {
              ...await _auth(),
              'Content-Type': contentType,
              'X-Patient-Name': patientRef(patientName),
              'X-File-Name': cleanFileName,
              'X-Xray-Variant': 'thumb',
            },
            body: thumbBytes,
          )
          .timeout(r2UploadTimeout);
      if (res.statusCode == 403) throw _forbidden('upload_thumb');
      if (res.statusCode >= 400) return null;
      return _parseUploadReceipt(res, key);
    } on R2ForbiddenException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// uploadImage — يعيد المفتاح الفعلي من استجابة العامل (key|Key|path)،
  /// وإلا المفتاح المرسل.
  @override
  Future<String> upload(
    Uint8List bytes,
    String key, {
    String patientName = '',
    String fileName = '',
    String contentType = 'image/jpeg',
  }) async {
    final receipt = await uploadFull(
      bytes,
      key,
      patientName: patientName,
      fileName: fileName,
      contentType: contentType,
    );
    return receipt.key;
  }

  /// تنزيلُ النسخة الكاملة صراحةً للعارض عند غيابها من الخزنة المحلية.
  Future<Uint8List?> downloadFull(String key) => fetchBytes(key, thumb: false);

  /// جلب البايتات (النسخة الكاملة أو المصغرة الخادمية) — null عند الفشل
  /// أو تجاوز المهلة (م22: المهلة تشمل جلب الرمز والنداء معاً).
  @override
  Future<Uint8List?> fetchBytes(String key, {bool thumb = false}) async {
    try {
      return await Future<Uint8List?>(() async {
        final res = await _http.get(
          Uri.parse('${imageUrl(key)}${thumb ? '?v=thumb' : ''}'),
          headers: await _auth(),
        );
        if (res.statusCode == 403) {
          _forbidden('fetch'); // م-عزل — تُسجَّل وتُعلَم الواجهة؛ null كباقي الفشل
          return null;
        }
        if (res.statusCode >= 400) return null;
        if (thumb) {
          final src = (res.headers['x-thumb-source'] ?? '').toLowerCase();
          if (src == 'fallback') {
            if (_thumbFallbacks.length >= _maxTracked * 2) {
              _thumbFallbacks.clear();
            }
            _thumbFallbacks.add(key);
          } else {
            _thumbFallbacks.remove(key);
          }
        }
        return res.bodyBytes;
      }).timeout(fetchTimeout);
    } catch (_) {
      return null;
    }
  }

  /// م378 — قائمةُ كائنات المريض. **تفشل مفتوحةً** (قائمةٌ فارغةٌ عند أيِّ
  /// تعذّر) فلا يُمنع رفعٌ بسبب عطلِ قائمة — ونتيجتُها تُستعمل للتبنّي لا
  /// للحجب.
  Future<List<R2ListItem>> list(String patientName) async {
    try {
      return await Future<List<R2ListItem>>(() async {
        // 🔴 **البصمةُ لا الاسم** — كما يفعل [upload] حرفياً في ترويسة
        //   `X-Patient-Name`. والعاملُ يبني بادئةَ التخزين من تلك القيمة،
        //   فإرسالُ الاسم الخامِّ هنا كان يعطي بادئةً **لا تطابق شيئاً**
        //   فلا يُكتشف أيُّ كائنٍ سابق. والاتّساقُ محفوظٌ بأن يقع تهشيرُ
        //   الاسم في هذا الملفِّ وحدَه (مصدرُ حقيقةٍ واحد).
        final res = await _http.get(
          Uri.parse(
              '$workerUrl/list/${Uri.encodeComponent(patientRef(patientName))}'),
          headers: await _auth(),
        );
        if (res.statusCode >= 400) return const <R2ListItem>[];
        final body = jsonDecode(res.body);
        final items = body is Map ? body['items'] : null;
        if (items is! List) return const <R2ListItem>[];
        return [
          for (final e in items)
            if (e is Map)
              R2ListItem(
                key: '${e['key'] ?? ''}',
                name: '${e['name'] ?? ''}',
              ),
        ];
      }).timeout(fetchTimeout);
    } catch (_) {
      return const <R2ListItem>[];
    }
  }

  /// HEAD للتحقق قبل التنظيف — الحجم معلوماتي فقط.
  @override
  Future<R2HeadResult> headObject(String key, {bool thumb = false}) async {
    try {
      final res = await _http.head(
        Uri.parse('${imageUrl(key)}${thumb ? '?v=thumb' : ''}'),
        headers: await _auth(),
      ).timeout(fetchTimeout);
      // 404/410 ⇒ غيابٌ مؤكَّد. أي إخفاق آخر ⇒ وجودٌ مجهول لا غياب.
      if (res.statusCode == 404 || res.statusCode == 410) {
        return const R2HeadResult(ok: false, notFound: true);
      }
      if (res.statusCode == 403) {
        _forbidden('head'); // ليس غياباً مؤكَّداً — ok:false بلا notFound
        return const R2HeadResult(ok: false);
      }
      if (res.statusCode >= 400) return const R2HeadResult(ok: false);
      final len = res.headers['content-length'];
      return R2HeadResult(ok: true,
          size: len == null ? null : int.tryParse(len),
          sha256: res.headers['x-content-sha256']);
    } catch (_) {
      // استثناء (مهلة/شبكة) ⇒ لا نعرف أموجودٌ هو أم لا — ليس غياباً.
      return const R2HeadResult(ok: false);
    }
  }

  /// deleteImage مع دلالة _r2DeleteSafe: «زال أصلاً» (404/410) نجاح.
  @override
  Future<void> delete(String key) async {
    final res = await _http.delete(Uri.parse(imageUrl(key)),
        headers: await _auth());
    if (res.statusCode == 403) throw _forbidden('delete');
    if (res.statusCode >= 400 &&
        res.statusCode != 404 &&
        res.statusCode != 410) {
      throw Exception('Delete failed: ${res.statusCode}');
    }
  }
}
