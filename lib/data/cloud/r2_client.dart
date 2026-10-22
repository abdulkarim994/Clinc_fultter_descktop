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
  const R2HeadResult({required this.ok, this.size, this.notFound = false});

  /// الكائن موجودٌ ومقروء (‏2xx).
  final bool ok;
  final int? size;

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
    Object? lastError;
    for (var attempt = 0; attempt <= r2UploadMaxRetries; attempt++) {
      try {
        final res = await _http
            .post(
              Uri.parse('$workerUrl/upload?key=${Uri.encodeQueryComponent(key)}'),
              headers: {
                ...await _auth(),
                'Content-Type': contentType,
                // م259 — بصمةٌ لا الاسم (انظر [patientRef]).
                'X-Patient-Name': patientRef(patientName),
                'X-File-Name': Uri.encodeComponent(fileName),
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
        try {
          final j = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
          if (j is Map) {
            return '${j['key'] ?? j['Key'] ?? j['path'] ?? key}';
          }
        } catch (_) {}
        return key;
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
  Future<R2HeadResult> headObject(String key) async {
    try {
      final res =
          await _http.head(Uri.parse(imageUrl(key)), headers: await _auth());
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
      return R2HeadResult(ok: true, size: len == null ? null : int.tryParse(len));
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
