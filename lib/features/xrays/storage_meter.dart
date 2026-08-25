/// م134 — مقياس حصة التخزين (المرحلة ٣ من مشروع التراخيص).
///
///  لماذا خريطة أحجام لا مسحُ ملفات: التطبيق **يحذف النسخة الكاملة محلياً
///  بعد رفعها** (يبقي المصغّرة فقط) توفيراً لمساحة الجهاز — فمسح الملفات
///  المحلية يُنقص الاستهلاك كذباً. الحقيقة أن ما رُفع إلى R2 باقٍ، فنمسك
///  خريطة {مفتاح → بايتات} في `metadata` (device-local، توأم عدّادات
///  النسخ)، والاستهلاك = مجموع قيمها. فالحذف نقصٌ دقيق لا تقريبي، والعدّاد
///  دائم الاتساق مع الخريطة (لا انجراف). ويعمل بلا اتصال؛ والحصة تُقرأ من
///  الخادم وتُخبَّأ بفترة سماح.
///
///  المحاسبة عند **نجاح الرفع** بالمفتاح النهائي (بعد أي إعادة تسمية
///  temp→server) والبايتات الفعلية المرفوعة — فلا خطأ إعادة تسمية ولا شحن
///  صورةٍ معلّقة لم تصل R2 بعد.
library;

import 'dart:convert';

import '../../data/db/local_db.dart';
import '../../data/sync/transport.dart' show StorageTransport;

const _kSizes = 'xray.storage.sizes'; // JSON {key: bytes} — مساهمة هذا الجهاز
const _kQuota = 'xray.storage.quota_bytes';
// م192/ج — تفصيل الحصة: أساس الخطة والمساحة الإضافية (بالميغابايت) —
// «الأساسية + الإضافية = الإجمالي» في بطاقات التخزين والاشتراك.
const _kBaseMb = 'xray.storage.base_mb';
const _kExtraMb = 'xray.storage.extra_mb';
const _kQuotaAt = 'xray.storage.quota_fetched_at';
// إصلاح تبديل الحساب: الأساس المرجعي لاستهلاك الحساب **كاملاً** كما يراه
// الخادم (عبر كل الأجهزة). خريطة الأحجام أعلاه محليّة لهذا الجهاز فقط —
// وحساب جديد على الجهاز نفسه يبدأ بخريطةٍ فارغة (استهلاك محلي = صفر) ولو
// كان ممتلئاً على الخادم. فنبذر هذا الأساس عند الدخول ونحسب الاستهلاك
// الفعّال = الأكبر بين (الأساس الخادمي، المجموع المحلي) — فلا يُفتح الرفع
// لحسابٍ ممتلئ لمجرد أن جهازه الحالي لم يرفع شيئاً بعد.
const _kServerUsed = 'xray.storage.server_used';

/// م198 — **مساهمة الأجهزة الأخرى كما يصرّح بها الخادم**، لا كما نطرحها.
///
///  العلّة (لقطات المالك 2026-08-25): قبل الحذف 21.0م.ب و14 صورة ⇒ بعد حذف
///  الأربع عشرة كلها 20.7م.ب وصفر صورة. حذفُ 14 صورة حرّر 0.3م.ب فقط.
///
///  الجذر: كان نصيبُ الغير يُخمَّن `serverUsed − lastReported`، و`serverUsed`
///  كان يُكتب بالقيمة **المحسوبة محلياً** `max(الأجهزة، حقيقة الصفوف)` بينما
///  `lastReported` مساهمةُ جهازنا وحدها — فالفرقُ بينهما تقديرُ صفوفنا نحن،
///  يُقيَّد باسم غيرنا، ولا ينقص عند الحذف أبداً. القياس أثبته: الخادم يقول
///  2,023,746 بايت لذلك الحساب والتطبيق يقول 20.7م.ب.
///
///  العلاج: الخادم يصدّر المكوّنات منفصلةً (`device_bytes` و`my_device_bytes`)
///  فنخزّن الفرقَ **المعلوم** هنا. ولأنه يُعاد حسابه من حمولةٍ حيّة في كل
///  جلب، فإنه ينزل مع الحذف كما يصعد مع الرفع — لا سقّاطة.
const _kOthersUsed = 'xray.storage.others_used';

/// م198 — علمٌ أن الخادم صرّح بالمكوّنات فعلاً. بدونه لا نستطيع تمييز
/// «صرّح بصفر» من «خادمٌ قديم لم يصرّح»، فيعود التخمين ومعه السقّاطة.
const _kOthersKnown = 'xray.storage.others_known';

/// م191/أ — **آخر رقمٍ بلّغناه الخادم**، وهو مفتاح كسر «السقّاطة».
///
/// العلة: كان `usedBytes = max(الخادمي، المحلي)`، فأيُّ `reportUp` ضائعٍ
/// بعد حذفٍ يترك رقم الخادم مرتفعاً، ثم `refreshQuota` يكتبه **فوق**
/// الأساس المُنقَص، و`max` تمنع المحليَّ الصحيح (الأصغر) من الفوز أبداً.
/// فالعدّاد يصعد ولا ينزل، وينجرف شهراً بعد شهر حتى يمتلئ كذباً.
///
/// العلاج: رقم الخادم = مساهمتنا + مساهمة غيرنا. وبمعرفة ما بلّغناه
/// نطرحه فنعزل **مساهمة الأجهزة الأخرى** وحدها، ثم:
///     `usedBytes = مساهمة الغير + مجموعنا المحلي`
/// فالحذف ينزل فوراً ولو ضاع التبليغ (لأن مجموعنا هو الذي نقص)، ويبقى
/// حسابٌ ممتلئ على الخادم ممتلئاً على جهازٍ جديد (مجموعنا صفر ⇒ الغير
/// هو كل الرقم) — وهي الخاصية التي وُجد الأساس الخادمي من أجلها (م136).
const _kLastReported = 'xray.storage.last_reported';

/// الحصة الافتراضية بلا سحابة أو قبل أول جلب — 200 م.ب (أرضية الخادم نفسها)
/// فلا يُمنع الرفع بحصةٍ صفرية خاطئة، ولا يُفتح بلا حدٍّ فيُفاجأ المستخدم.
const int kDefaultQuotaBytes = 200 * 1024 * 1024;

/// تنسيق حجمٍ بالبايت إلى نص عربي مقروء (عشرية واحدة).
String humanBytesAr(int bytes) {
  if (bytes < 1024) return '$bytes ب';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} ك.ب';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} م.ب';
  return '${(mb / 1024).toStringAsFixed(2)} غ.ب';
}

/// عتبات التحذير — نفس عتبات اللوحة (80/90/100).
enum StorageLevel { ok, warn80, warn90, full }

/// حصيلة فحصٍ قبل الرفع.
class StorageCheck {
  const StorageCheck({
    required this.allowed,
    required this.usedBytes,
    required this.quotaBytes,
    required this.addBytes,
  });
  final bool allowed;
  final int usedBytes, quotaBytes, addBytes;

  int get afterBytes => usedBytes + addBytes;
  int get remainingBytes => (quotaBytes - usedBytes).clamp(0, quotaBytes);
}

class StorageMeter {
  // البارامتر باسم `cloud` (اسمٌ عام للمنادي) والحقل خاص — التجاهل مقصود.
  // ignore: prefer_initializing_formals
  StorageMeter(this._db, {StorageTransport? cloud}) : _cloud = cloud;

  final LocalDb _db;
  final StorageTransport? _cloud;

  // ── خريطة الأحجام (مصدر الحقيقة) ──────────────────────────────────────────
  Map<String, int> _sizes() {
    final row = _db.queryFirst('SELECT value FROM metadata WHERE key = ?', [
      _kSizes,
    ]);
    final raw = '${row?['value'] ?? ''}';
    if (raw.isEmpty) return {};
    try {
      final m = jsonDecode(raw);
      if (m is Map) {
        return {
          for (final e in m.entries)
            '${e.key}': int.tryParse('${e.value}') ?? 0,
        };
      }
    } catch (_) {
      /* تالف ⇒ فارغ */
    }
    return {};
  }

  void _saveSizes(Map<String, int> m) => _db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES (?, ?, datetime('now'))",
    [_kSizes, jsonEncode(m)],
  );

  int _readInt(String key) {
    final row = _db.queryFirst('SELECT value FROM metadata WHERE key = ?', [
      key,
    ]);
    return int.tryParse('${row?['value'] ?? ''}') ?? 0;
  }

  void _writeInt(String key, int v) => _db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES (?, ?, datetime('now'))",
    [key, '$v'],
  );

  /// مجموع مساهمة هذا الجهاز (خريطة الأحجام المحلية).
  int get _localSum {
    var sum = 0;
    for (final v in _sizes().values) {
      sum += v;
    }
    return sum;
  }

  /// الأساس المرجعي من الخادم (استهلاك الحساب كاملاً) — يُبذَر عند الدخول.
  int get _serverUsed => _readInt(_kServerUsed);

  /// مساهمة **الأجهزة الأخرى** وحدها.
  ///
  /// م198 — تُقرأ من تصريح الخادم (`device_bytes − my_device_bytes`) متى ورد،
  /// وهو رقمٌ يُعاد حسابه في كل جلبٍ فينزل مع الحذف. والتخمينُ القديم
  /// (`serverUsed − lastReported`) يبقى **تراجعاً لخادمٍ قديم** لا أكثر:
  /// كان يقيّد تقديرَ صفوفنا باسم غيرنا فيصنع سقّاطةً لا تنزل.
  int get _othersUsed {
    final declared = _readInt(_kOthersUsed);
    if (declared > 0) return declared;
    if (_readInt(_kOthersKnown) == 1) return 0; // صرّح الخادم بصفر — نحترمه
    final v = _serverUsed - _readInt(_kLastReported);
    return v > 0 ? v : 0;
  }

  /// م197 — **حقيقةُ الصفوف**: مجموع أحجام صور الحساب كما تسجّلها الصفوف
  /// المتزامنة نفسها (`data.bytes`، م197)، وعددُ الصفوف التي لا حجم لها بعد.
  ///
  ///  هذا هو ما كان ناقصاً في بلاغ المالك: خريطة الأحجام أعلاه **محليةُ
  ///  جهاز** — تنصيبٌ جديد أو جهازٌ آخر يبدأ بخريطةٍ فارغة، و`report_my_storage`
  ///  كان كتابةً مطلقة، فأولُ تبليغٍ من الجهاز الجديد يمحو رقم الحساب
  ///  ويستبدله بمجموع «آخر ما رُفع» وحده. الصفوف على العكس تتزامن كلها إلى
  ///  كل جهاز، فهي المرآة الوحيدة التي ترى **كل صور الحساب**.
  ({int bytes, int exact, int estimated, int known, int unknown})
      get rowsTruth {
    final oc = _db.ownerClause();
    final rows = _db.query(
      'SELECT data FROM xrays WHERE _deleted = 0${oc.sql}',
      oc.params,
    );
    var sum = 0, known = 0, unknown = 0;
    for (final r in rows) {
      final raw = r['data'];
      int? b;
      if (raw is String && raw.trim().isNotEmpty) {
        try {
          final d = jsonDecode(raw);
          if (d is Map) {
            final v = d['bytes'];
            b = v is int ? v : (v is num ? v.toInt() : int.tryParse('$v'));
          }
        } catch (_) {/* كتلةٌ تالفة ⇒ تُحسب مجهولة */}
      }
      if (b != null && b > 0) {
        sum += b;
        known++;
      } else {
        unknown++;
      }
    }
    // م197 — الصفوف القديمة (قبل هذا الميلستون) لا تحمل حجماً. نقدّرها
    // بمتوسط ما نعرفه من صور **هذا الحساب** نفسه — وهو منطق الخادم حرفياً
    // (`storage_recount`)، فتتطابق قراءةُ التطبيق وقراءةُ اللوحة بدل أن
    // يُظهر التطبيق رقماً أصغر لمجرد أن بعض الصفوف قديم. ومع كل رفعٍ جديد
    // يتقلّص التقدير ويحلّ محلَّه اليقين.
    final avg = known > 0 ? sum ~/ known : 0;
    final estimated = unknown > 0 && avg > 0 ? unknown * avg : 0;
    return (
      bytes: sum + estimated,
      exact: sum,
      estimated: estimated,
      known: known,
      unknown: unknown,
    );
  }

  /// عددُ صور الحساب كما تراها الصفوف (لا خريطة الجهاز).
  int get rowsFileCount {
    final t = rowsTruth;
    return t.known + t.unknown;
  }

  /// الاستهلاك الفعّال = **الأكبر** بين قياس الأجهزة وحقيقة الصفوف.
  ///
  /// م191/أ أعطى الشقّ الأول: مساهمة الغير + مجموعنا المحلي — فالحذف ينزل
  /// فوراً ولو ضاع التبليغ، وحسابٌ ممتلئ يظهر ممتلئاً على جهازٍ جديد.
  ///
  /// م197 يضيف الشقّ الثاني ويأخذ الأكبر: صفوفٌ ملتقطةٌ أوفلاين لم تُبلَّغ
  /// بعد، وصورٌ رفعها جهازٌ لم يعُد يبلّغ (أو مُسح)، كلها تظهر. والحدُّ
  /// الأعلى لا يُحدث سقّاطة: رقمُ الخادم نفسه صار إعادةَ عدٍّ للصفوف
  /// (`storage_recount`)، فأي حذفٍ ينزل من الطرفين معاً في الجولة التالية.
  int get usedBytes {
    final byDevices = _othersUsed + _localSum;
    final byRows = rowsTruth.bytes;
    return byDevices > byRows ? byDevices : byRows;
  }

  /// عدد الملفات المعروض: الأكبر بين خريطة الجهاز وصفوف الحساب (م197).
  int get fileCount {
    final local = _sizes().length;
    final rows = rowsFileCount;
    return local > rows ? local : rows;
  }

  /// عددُ الصور التي لم يُسجَّل حجمها بعد (صفوفٌ قديمة قبل م197) — للتشخيص
  /// ولسطر التفصيل في الإعدادات، لا للسلوك.
  int get unsizedFiles => rowsTruth.unknown;

  /// م176 — حجم ملفٍ مسجل بمفتاحه من خريطة الأحجام (0 إن لم يُعرف بعد).
  int sizeOf(String key) => _sizes()[key] ?? 0;

  /// م192/ج — أساس الخطة بالميغابايت (0 = لم يرد بعد).
  int get baseMb => _readInt(_kBaseMb);

  /// م192/ج — المساحة الإضافية بالميغابايت (0 = لا إضافية).
  int get extraMb => _readInt(_kExtraMb);

  /// الحصة المخبَّأة — الافتراضية إن لم تُجلب بعد.
  int get quotaBytes {
    final q = _readInt(_kQuota);
    return q > 0 ? q : kDefaultQuotaBytes;
  }

  double get ratio =>
      quotaBytes <= 0 ? 0 : (usedBytes / quotaBytes).clamp(0.0, 1.0);

  StorageLevel get level {
    final r = ratio;
    if (r >= 1.0) return StorageLevel.full;
    if (r >= 0.9) return StorageLevel.warn90;
    if (r >= 0.8) return StorageLevel.warn80;
    return StorageLevel.ok;
  }

  /// هل يُسمح بإضافة [addBytes]؟ الحجب عند بلوغ/تجاوز 100٪ فقط — 80/90
  /// تحذيرٌ لا منع.
  StorageCheck check(int addBytes) {
    final used = usedBytes;
    final quota = quotaBytes;
    return StorageCheck(
      allowed: used + addBytes <= quota,
      usedBytes: used,
      quotaBytes: quota,
      addBytes: addBytes,
    );
  }

  /// تسجيل رفعٍ ناجح بمفتاحه النهائي وبايتاته الفعلية (idempotent: إعادة
  /// المفتاح نفسه لا تضاعف).
  ///
  /// م191/أ — لم يعد يعبث بالأساس الخادمي. كان يزيده بالفارق ليتراكم فوق
  /// `max`؛ وبعد أن صار الحساب جمعاً (غير + محلي) صارت تلك الزيادة
  /// **احتساباً مزدوجاً**: الخريطة المحلية وحدها تكفي لتمثيل مساهمتنا.
  void addUpload(String key, int bytes) {
    if (key.isEmpty || bytes <= 0) return;
    final m = _sizes();
    m[key] = bytes;
    _saveSizes(m);
  }

  /// حذف صورةٍ بمفتاحها — نقصٌ دقيق من الخريطة المحلية.
  void removeKey(String key) {
    final m = _sizes();
    if (m.remove(key) != null) _saveSizes(m);
  }

  /// جلب الحصة **والاستهلاك الخادمي** وتخبئتهما (أفضل جهد — يبقى المخبَّأ
  /// عند الفشل). بذر الأساس الخادمي هنا هو ما يجعل حساباً ممتلئاً يظهر
  /// ممتلئاً فور الدخول على جهازٍ جديد. يُستدعى عند الدخول وقبل الرفع.
  Future<void> refreshQuota() async {
    final cloud = _cloud;
    if (cloud == null) return;
    try {
      final s = await cloud.getMyStorage(deviceId: _db.deviceId);
      final q = int.tryParse('${s['quota_bytes'] ?? ''}') ?? 0;
      if (q > 0) {
        _writeInt(_kQuota, q);
        _writeInt(_kQuotaAt, DateTime.now().millisecondsSinceEpoch);
      }
      // م192/ج — تفصيل الحصة (أساسية/إضافية) إن ورد من خادمٍ محدَّث.
      if (s.containsKey('base_mb')) {
        _writeInt(_kBaseMb, int.tryParse('${s['base_mb'] ?? ''}') ?? 0);
      }
      if (s.containsKey('extra_mb')) {
        _writeInt(_kExtraMb, int.tryParse('${s['extra_mb'] ?? ''}') ?? 0);
      }
      // الأساس الخادمي: نبذره متى ورد المفتاح (حتى لو صفراً — يمحو أساساً
      // بائتاً لحسابٍ سابق). لا يُنقِص المجموع المحلي (usedBytes = الأكبر).
      if (s.containsKey('used_bytes')) {
        final u = int.tryParse('${s['used_bytes'] ?? ''}') ?? 0;
        _writeInt(_kServerUsed, u < 0 ? 0 : u);
      }
      // م198 — المكوّنات المصرَّحة: نصيبُ الغير = مجموع الأجهزة ناقص مساهمتنا.
      // يُعاد حسابه من حمولةٍ حيّة في كل جلب، فينزل مع الحذف — وهذا هو
      // كسرُ السقّاطة التي أنتجت «20.7م.ب بلا صورةٍ واحدة».
      _absorbComponents(s);
    } catch (_) {
      /* يبقى المخبَّأ — فشل آمن */
    }
  }

  /// اسمٌ دلاليّ أوضح للنداء عند الدخول/التبديل (نفس refreshQuota).
  Future<void> refreshFromServer() => refreshQuota();

  /// تبليغ الخادم بقياسنا الحالي (أفضل جهد).
  ///
  /// م191/أ — **مُسلسَلٌ ومُدمَج**. كان يُطلَق `unawaited` لكل صورةٍ داخل
  /// حلقة الرفع، ودالة الخادم `report_my_storage` كتابةٌ مطلقة لا
  /// `greatest` — فخمسُ صورٍ = خمسةُ نداءاتٍ متسابقة يفوز آخرُها وصولاً
  /// لا آخرُها قيمةً، وقد يبعث تقريرُ رفعٍ متأخّرٌ رقماً سابقاً لحذف.
  /// الآن نداءٌ واحد في الطريق، وأي طلبٍ أثناءه يُدمَج في جولةٍ تالية
  /// تُرسل **القيمة الراهنة** — فآخرُ ما يصل الخادمَ هو آخرُ الحقيقة.
  Future<void> reportUp() {
    final cloud = _cloud;
    if (cloud == null) return Future<void>.value();
    final inFlight = _reporting;
    if (inFlight != null) {
      _reportAgain = true;
      return inFlight;
    }
    return _reporting = _reportLoop(cloud);
  }

  Future<void>? _reporting;
  bool _reportAgain = false;

  Future<void> _reportLoop(StorageTransport cloud) async {
    try {
      do {
        _reportAgain = false;
        // م197 — نبلّغ **مساهمتنا وحدها** (خريطة هذا الجهاز)، لا مجموع
        // الحساب. الخادم يجمع مساهمات الأجهزة (`storage_by_device`) ثم
        // يأخذ الأكبر بينها وبين إعادة عدّ الصفوف — فتبليغُ المجموع الكامل
        // من جهازين كان سيضاعف الرقم.
        final mine = _localSum;
        final res = await cloud.reportMyStorage(
          mine,
          _sizes().length,
          deviceId: _db.deviceId,
        );
        _writeInt(_kLastReported, mine);
        // م198 — **رقمُ الخادم كما ورد، لا قياسُنا المحسوب.** كتابةُ المحسوب
        // هنا كانت الخطأ عينَه: تُضخّم `server_used` بتقدير صفوفنا، ثم يُقرأ
        // الفرقُ عن `last_reported` باسم «نصيب الغير» فيتجمّد ولا ينزل
        // بالحذف. الردُّ يحمل الحقيقة الحيّة — نأخذها ولا نخترعها.
        final ru = int.tryParse('${res['used_bytes'] ?? ''}');
        if (ru != null && ru >= 0) _writeInt(_kServerUsed, ru);
        _absorbComponents(res);
      } while (_reportAgain);
    } catch (_) {
      /* أفضل جهد — لا نلمس المخبَّأ عند الفشل */
    } finally {
      _reporting = null;
      _reportAgain = false;
    }
  }

  /// م198 — يمتصّ مكوّنات الحقيقة من حمولة الخادم إن صرّح بها.
  ///
  ///  الخادم (م198) يعيد `device_bytes` (مجموع مساهمات الأجهزة الحيّة) و
  ///  `my_device_bytes` (مساهمتنا). الفرقُ بينهما نصيبُ الغير **معلوماً**،
  ///  فلا نطرح «آخر ما بلّغناه» من رقمٍ يخالطه تقديرُ صفوفنا. خادمٌ قديم لا
  ///  يصرّح ⇒ لا نلمس شيئاً ويبقى التراجع القديم عاملاً.
  void _absorbComponents(Map<String, Object?> s) {
    if (!s.containsKey('device_bytes')) return;
    final dev = int.tryParse('${s['device_bytes'] ?? ''}') ?? 0;
    final mine = int.tryParse('${s['my_device_bytes'] ?? ''}') ?? 0;
    final others = dev - mine;
    _writeInt(_kOthersUsed, others > 0 ? others : 0);
    _writeInt(_kOthersKnown, 1);
  }

  /// إعادة ضبطٍ كامل (تبديل حساب) — يُستدعى مع مسح بيانات الحساب.
  void reset() {
    for (final k in [
      _kSizes,
      _kQuota,
      _kQuotaAt,
      _kServerUsed,
      _kLastReported, // م191/أ
      _kOthersUsed, // م198
      _kOthersKnown, // م198
    ]) {
      _db.execute('DELETE FROM metadata WHERE key = ?', [k]);
    }
  }

  /// حالة مُصدَّرة للاختبار/التشخيص.
  String debugJson() => jsonEncode({
    'used': usedBytes,
    'files': fileCount,
    'rows_bytes': rowsTruth.bytes,
    'rows_files': rowsFileCount,
    'unsized': unsizedFiles,
    'others': _othersUsed,
    'mine': _localSum,
    'quota': quotaBytes,
    'ratio': ratio,
    'level': level.name,
  });
}
