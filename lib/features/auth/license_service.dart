/// م135 — خدمة الترخيص (المرحلة ٥ من مشروع التراخيص).
///
///  القرار: هل يُسمح للمستخدم بدخول التطبيق؟ ثلاث حقائق تتضافر:
///    ١) حمولة verify_license من الخادم (status/enforce/expires/server_time…).
///    ٢) التخبئة المحلية لفترة سماحٍ دون اتصال (offline grace) — فالعيادة
///       تعمل بلا إنترنت أياماً، لكن لا للأبد: بعد النافذة يُطلب التحقق.
///    ٣) دفاع تلاعب الساعة: نخزّن آخر «وقت خادمٍ» موقَّتاً رأيناه؛ فإن رجعت
///       ساعة الجهاز خلفه بوضوح فتلك محاولةُ تمديدٍ بتزوير التاريخ ⇒ حجب.
///
///  الإجبار علمٌ خادمي (gate.enforce): بينما هو false يُسمح دائماً (الوضع
///  الحالي) فلا يتغيّر شيءٌ على المستخدمين. حين يُفعَّل: يُحجب المنتهي/
///  المحظور/المجمَّد/بلا اشتراك، ويُعاد للتفعيل.
library;

import 'dart:convert';
import 'dart:io' show Platform;

import '../../core/device/hardware_id.dart' show HardwareId;
import '../../data/db/local_db.dart';
import '../../data/sync/transport.dart' show LicenseTransport;

/// حالة الاشتراك كما يراها العميل بعد الحسم.
enum LicenseGateResult {
  allowed, // ادخل
  needsActivation, // منتهٍ/بلا اشتراك ⇒ شاشة التفعيل
  frozen, // جمّدته الإدارة
  banned, // حظرته الإدارة
  offlineExpired, // انقطع الاتصال وتجاوزنا فترة السماح
  clockTampered, // رجعت ساعة الجهاز خلف آخر وقت خادمٍ موقَّت
  deviceLimit, // تجاوز عدد الأجهزة المسموح (المرحلة ج) — يقرّره الخادم
  sessionRevoked, // م194 — أبطلت الإدارة الجلسات (ارتفعت حقبة الجلسة)
}

/// لقطة الترخيص المحسومة (للعرض والقرار).
class LicenseSnapshot {
  const LicenseSnapshot({
    required this.result,
    required this.status,
    required this.planCode,
    required this.enforce,
    required this.expiresAt,
    required this.fromCache,
    this.features = const {},
    this.deviceAllowed = true,
  });
  final LicenseGateResult result;
  final String status;
  final String planCode;
  final bool enforce;
  final DateTime? expiresAt;
  final bool fromCache; // حُسمت من التخبئة (بلا اتصال)؟

  /// المزايا الفعّالة من حمولة verify_license (max_clinics/max_devices/…)
  /// — مصدر حدود الواجهة. المرحلة ب تقرأ max_clinics منها.
  final Map<String, Object?> features;

  /// هل عدد أجهزة الحساب ضمن الحد؟ (يحسبه الخادم في verify_license) — م ج.
  final bool deviceAllowed;

  bool get allowed => result == LicenseGateResult.allowed;

  /// م348 — هل رفعُ صور الأشعة متاح؟ `allow_xray` الصريحةُ `false` وحدَها
  /// توقفه؛ الغيابُ = مسموح (خططٌ قديمةٌ بلا المفتاح لا تتغيّر).
  bool get xrayAllowed => features['allow_xray'] != false;

  /// حد العيادات الفعّال — 0 يعني بلا حدّ (غير معرّف).
  int get maxClinics => int.tryParse('${features['max_clinics'] ?? ''}') ?? 0;

  /// حد الأجهزة الفعّال — 0 يعني بلا حدّ.
  int get maxDevices => int.tryParse('${features['max_devices'] ?? ''}') ?? 0;

  /// م195 — تحذير المساحة **بعد** تفعيلٍ ناجح (لا منع): يحمل
  /// {used, quota, over} أو null. التفعيل نجح والاشتراك فعّال؛ رفعُ الصور
  /// وحده يبقى مصدوداً حتى يحرّر المستخدم مساحة أو يطلب إضافية.
  Map<String, Object?>? get storageOverAfter {
    final v = features['__storage_over_after'];
    return v is Map ? v.cast<String, Object?>() : null;
  }

  /// م192/ب — العيادات النشطة المختارة (فارغة = لم تُختَر/لا تخفيض).
  List<String> get activeClinics {
    final a = features['active_clinics'];
    if (a is! List) return const [];
    return [
      for (final e in a)
        if ('$e'.trim().isNotEmpty) '$e'.trim(),
    ];
  }
}

const _kCache = 'license.cache'; // آخر حمولة verify_license (JSON)
const _kCacheAt = 'license.cache_at'; // مللي عند آخر تحقق ناجح (ساعة الجهاز)
const _kLastServer = 'license.last_server_ms'; // آخر server_time موقَّت رأيناه

/// م194 — حقبة الجلسة المعروفة لهذا الجهاز. ارتفاعُها على الخادم يعني أن
/// الإدارة أبطلت كل الجلسات ⇒ خروجٌ فوري عند أول اتصال (ولو بعد أيام
/// أوفلاين). تُخزَّن مستقلةً عن التخبئة كي تنجو من أي مسحٍ جزئي لها.
const _kEpoch = 'license.session_epoch';

/// م194 — الافتراض المحافظ لفترة السماح حين لا يرسلها الخادم: **يوم واحد**
/// لا سبعة. الافتراض المتساهل السابق كان يبتلع إعداد المالك كاملاً (بلاغه:
/// ضُبطت 3 أيام فعمل الجهاز 5) لأن verify_license لم تكن ترسل grace_days
/// أصلاً — فكان العميل يسقط دائماً إلى 7. **فشلٌ آمن لا متساهل.**
const int kDefaultGraceDays = 1;

class LicenseService {
  // البارامتر باسم `cloud` عام للمنادي والحقل خاص — التجاهل مقصود.
  LicenseService(this._db, {LicenseTransport? cloud, DateTime Function()? now})
    // ignore: prefer_initializing_formals
    : _cloud = cloud,
      _now = now ?? DateTime.now;

  final LocalDb _db;
  final LicenseTransport? _cloud;
  final DateTime Function() _now;

  String? _readMeta(String k) {
    final row = _db.queryFirst('SELECT value FROM metadata WHERE key = ?', [k]);
    final v = '${row?['value'] ?? ''}';
    return v.isEmpty ? null : v;
  }

  void _writeMeta(String k, String v) => _db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES (?, ?, datetime('now'))",
    [k, v],
  );

  Map<String, Object?> get _cache {
    final raw = _readMeta(_kCache);
    if (raw == null) return const {};
    try {
      final m = jsonDecode(raw);
      return m is Map ? m.cast<String, Object?>() : const {};
    } catch (_) {
      return const {};
    }
  }

  /// فترة السماح دون اتصال (يوم) — من حمولة الخادم المخبَّأة (grace_days)،
  /// وإلا الافتراضي ٧ (يطابق license.grace_days على الخادم).
  int get _graceDays {
    final g = _cache['grace_days'];
    if (g == null) return kDefaultGraceDays; // الخادم لم يرسلها ⇒ محافظ
    final n = g is num ? g.toInt() : int.tryParse('$g');
    if (n == null) return kDefaultGraceDays;
    // صفرٌ يعني «لا سماح إطلاقاً» ويُحترم حرفياً (كان يُقلب إلى 7).
    return n < 0 ? 0 : n;
  }

  /// حمولة الجهاز لـverify_license/activate_code.
  Map<String, Object?> _device() {
    // م346 — هويةُ المقعد: بصمةُ الجهاز الفيزيائيّ مهشَّرةً بالحساب. تُحذف
    // حين لا بصمة (فشلٌ آمن: يعود الخادم إلى هوية التنصيب كما كان).
    final hw = HardwareId.seatId(_db.getOwnerUid());
    return {
      'device_id': _db.deviceId,
      'hw_id': ?hw,
      'platform': 'android',
      'app_version': _appVersion,
      // المرحلة ج — إثراء الجهاز لإدارته من اللوحة. os_version من dart:io بلا
      // اعتمادية (يغطي «إصدار أندرويد»). model/brand يملؤهما تعزيزٌ لاحق
      // (device_info_plus) إن لزم — والبنية تدعمهما أصلاً.
      'os_version': _osVersion(),
    };
  }

  static String _osVersion() {
    try {
      return Platform.operatingSystemVersion;
    } catch (_) {
      return '';
    }
  }

  String _appVersion = '';
  set appVersion(String v) => _appVersion = v;

  /// خبّئ حمولة خادمٍ ناجحة + اختم وقتها ووقت الخادم (لكشف التلاعب).
  void _store(Map<String, Object?> payload) {
    _writeMeta(_kCache, jsonencodeSafe(payload));
    _writeMeta(_kCacheAt, '${_now().millisecondsSinceEpoch}');
    // م194 — حقبة الجلسة: نخزّنها عند كل حمولةٍ حيّة. الكشف نفسه في
    // [_epochRevoked] قبل الخزن (يقارن الجديدة بالمعروفة).
    final ep = _epochOf(payload);
    if (ep != null) _writeMeta(_kEpoch, '$ep');
    final st = DateTime.tryParse('${payload['server_time'] ?? ''}');
    if (st != null) {
      final prev = int.tryParse(_readMeta(_kLastServer) ?? '') ?? 0;
      final ms = st.millisecondsSinceEpoch;
      if (ms > prev) _writeMeta(_kLastServer, '$ms');
    }
  }

  /// م194 — حقبة الجلسة من حمولة (null إن غابت — خادمٌ أقدم).
  static int? _epochOf(Map<String, Object?> p) {
    final v = p['session_epoch'];
    if (v == null) return null;
    return v is num ? v.toInt() : int.tryParse('$v');
  }

  /// الحقبة المعروفة لهذا الجهاز (null = لم نرَ واحدةً بعد).
  int? get knownEpoch => int.tryParse(_readMeta(_kEpoch) ?? '');

  /// هل أبطلت الإدارة الجلسات؟ حقبة الخادم أعلى مما نعرف.
  /// أولُ اتصالٍ بعد الإبطال يكشفه — ولو كان الجهاز أوفلاين أياماً.
  bool _epochRevoked(Map<String, Object?> live) {
    final serverEp = _epochOf(live);
    if (serverEp == null) return false; // خادمٌ لا يرسلها ⇒ لا حكم
    final known = knownEpoch;
    if (known == null) return false; // أول حمولة ⇒ نتبنّاها بلا حكم
    return serverEp > known;
  }

  /// الحسم من حمولةٍ (حيّة أو مخبَّأة).
  LicenseGateResult _classify(Map<String, Object?> p, {required bool cached}) {
    final enforce = p['enforce'] == true;
    if (!enforce) return LicenseGateResult.allowed; // الإجبار مطفأ

    final status = '${p['status'] ?? 'none'}';
    if (status == 'banned') return LicenseGateResult.banned;
    if (status == 'frozen') return LicenseGateResult.frozen;

    // انتهاء فعلي بالتاريخ (حتى لو بقيت الحالة active في التخبئة).
    final exp = DateTime.tryParse('${p['expires_at'] ?? ''}');
    final expired = exp != null && exp.isBefore(_effectiveNow());
    if (status == 'expired' || expired) {
      return LicenseGateResult.needsActivation;
    }
    if (status == 'active' || status == 'trial') {
      // المرحلة ج — حد الأجهزة: الخادم يقرّره خلف مفتاحه (device_block يكون
      // true فقط حين enforce_devices مفعّل وعدد الأجهزة تجاوز الحد). فالعميل
      // يطيعه دون قرارٍ محلي — لا حجب جديد حتى يقرّره المالك.
      if (p['device_block'] == true) return LicenseGateResult.deviceLimit;
      return LicenseGateResult.allowed;
    }
    return LicenseGateResult.needsActivation; // none/غير معروف
  }

  /// «الآن» المقاوم للتلاعب: أكبر ساعة الجهاز وآخر وقت خادمٍ رأيناه — فلا
  /// يفيد إرجاعُ الساعة للوراء في تمديد اشتراكٍ منتهٍ.
  DateTime _effectiveNow() {
    final dev = _now();
    final lastMs = int.tryParse(_readMeta(_kLastServer) ?? '') ?? 0;
    final last = DateTime.fromMillisecondsSinceEpoch(lastMs);
    return dev.isAfter(last) ? dev : last;
  }

  /// كشف تلاعب الساعة: ساعة الجهاز أقدم من آخر وقت خادمٍ بأكثر من يومٍ
  /// كامل (هامش للمناطق الزمنية والانحراف الطبيعي).
  bool _clockTampered() {
    final lastMs = int.tryParse(_readMeta(_kLastServer) ?? '') ?? 0;
    if (lastMs == 0) return false;
    final dev = _now().millisecondsSinceEpoch;
    return dev < lastMs - 24 * 3600 * 1000;
  }

  /// القرار الكامل: يحاول الخادم؛ فإن تعذّر سقط للتخبئة ضمن السماح.
  Future<LicenseSnapshot> evaluate() async {
    // ١) تلاعب الساعة يُحسم أولاً — لا يُنقذه اتصالٌ ولا تخبئة.
    if (_clockTampered()) {
      return _snap(LicenseGateResult.clockTampered, _cache, cached: true);
    }

    // ٢) المحاولة الحيّة.
    final cloud = _cloud;
    if (cloud != null) {
      try {
        final p = await cloud.verifyLicense(_device());
        if (p.isNotEmpty) {
          // م194 — إبطالُ الإدارة للجلسات يُحسم **قبل** أي شيء آخر: حقبةٌ
          // أعلى مما نعرف ⇒ خروجٌ فوري. يعمل ولو كان الجهاز أوفلاين منذ
          // الإبطال — اللحظة التي يتصل فيها هي لحظة اكتشافه.
          final revoked = _epochRevoked(p);
          _store(p);
          if (revoked) {
            return _snap(LicenseGateResult.sessionRevoked, p, cached: false);
          }
          return _snap(_classify(p, cached: false), p, cached: false);
        }
      } catch (_) {
        /* نسقط للتخبئة */
      }
    }

    // ٣) بلا اتصال (أو بلا سحابة): التخبئة ضمن فترة السماح.
    final cache = _cache;
    if (cache.isEmpty) {
      // بلا سحابة أصلاً (وضع محلي) ⇒ اسمح؛ ومع سحابةٍ بلا تخبئةٍ بعد،
      // لا نحجب أول إقلاعٍ أوفلاين (فشل آمن، والإجبار يُحسم أول اتصال).
      return _snap(LicenseGateResult.allowed, const {
        'enforce': false,
      }, cached: true);
    }
    // عمرُ التخبئة يُقاس بالزمن **المقاوم للتلاعب**: أكبر ساعة الجهاز وآخر
    // وقت خادمٍ رأيناه. إرجاعُ الساعة لا يُطيل السماح (م194).
    final atMs = int.tryParse(_readMeta(_kCacheAt) ?? '') ?? 0;
    final ageDays =
        (_effectiveNow().millisecondsSinceEpoch - atMs) / (24 * 3600 * 1000);

    // م194 (تحسين المالك «ب») — **سقف صلابة قاطع**: مضيُّ ضِعف فترة السماح
    // بلا أي تحقق ناجح يحجب مهما قالت التخبئة، حتى لو كانت enforce=false
    // فيها (تخبئةٌ قديمة من زمن إطفاء الإجبار لا تصلح رخصةً أبدية).
    // الأرضية يومان كي لا يحجب إعداد grace=0 جهازاً بلا سببٍ لحظياً.
    final hardCapDays = (_graceDays * 2) < 2 ? 2 : (_graceDays * 2);
    if (atMs > 0 && ageDays > hardCapDays) {
      return _snap(LicenseGateResult.offlineExpired, cache, cached: true);
    }

    if (cache['enforce'] != true) {
      return _snap(LicenseGateResult.allowed, cache, cached: true);
    }
    if (atMs > 0 && ageDays > _graceDays) {
      return _snap(LicenseGateResult.offlineExpired, cache, cached: true);
    }
    return _snap(_classify(cache, cached: true), cache, cached: true);
  }

  /// تفعيل بكود — يعيد لقطةً محسومة (مسموحة عند النجاح).
  Future<LicenseSnapshot> activate(String code) async {
    final cloud = _cloud;
    if (cloud == null) {
      throw const LicenseException('التفعيل يتطلّب اتصالاً بالخادم.');
    }
    try {
      final p = await cloud.activateCode(code.trim(), _device());
      if (p.isEmpty) throw const LicenseException('ردٌّ فارغ من الخادم.');
      _store(p);
      // م195 — التفعيل نجح. إن حمل الردُّ تحذير مساحةٍ (الخطة الجديدة أصغر
      // من المستهلك) نمرّره داخل اللقطة كي تعرضه الواجهة نافذةَ خيارين —
      // **بلا رفض التفعيل** (قرار المالك: يُفعّل مع تحذير والرفع مصدود).
      final over = p['storage_over_after'];
      if (over is Map) {
        final f = Map<String, Object?>.from(
          (p['features'] as Map?)?.cast<String, Object?>() ?? const {},
        )..['__storage_over_after'] = over;
        final enriched = Map<String, Object?>.from(p)..['features'] = f;
        return _snap(
          _classify(enriched, cached: false),
          enriched,
          cached: false,
        );
      }
      return _snap(_classify(p, cached: false), p, cached: false);
    } on LicenseException {
      rethrow;
    } catch (e) {
      // ترجمة أخطاء الخادم الشائعة لعربيةٍ مفهومة.
      final s = '$e';
      // م192/ج — تخفيضٌ يصطدم بالمساحة: استثناءٌ مهيكلٌ بالأرقام كي تعرض
      // الواجهة نافذة الخيارين بدل رسالةٍ نصية.
      final overLimit = parseStorageOverLimit(s);
      if (overLimit != null) throw overLimit;
      final msg = s.contains('invalid activation code')
          ? 'الكود غير صحيح.'
          : s.contains('already used or revoked')
          ? 'الكود مستخدَم أو مُبطَل.'
          : s.contains('rate limited')
          ? 'محاولات كثيرة — انتظر قليلاً ثم أعد المحاولة.'
          : 'تعذّر التفعيل: $s';
      throw LicenseException(msg);
    }
  }

  LicenseSnapshot _snap(
    LicenseGateResult r,
    Map<String, Object?> p, {
    required bool cached,
  }) => LicenseSnapshot(
    result: r,
    status: '${p['status'] ?? 'none'}',
    planCode: '${p['plan_code'] ?? ''}',
    enforce: p['enforce'] == true,
    expiresAt: DateTime.tryParse('${p['expires_at'] ?? ''}'),
    fromCache: cached,
    features: (p['features'] as Map?)?.cast<String, Object?>() ?? const {},
    deviceAllowed: p['device_allowed'] != false,
  );

  /// حد العيادات من آخر حمولة مخبَّأة (متزامن، بلا شبكة) — 0 = بلا حدّ.
  /// تستعمله الواجهات لفرض الحدّ دون نداءٍ إضافي.
  int cachedMaxClinics() {
    final f = _cache['features'];
    if (f is Map) return int.tryParse('${f['max_clinics'] ?? ''}') ?? 0;
    return 0;
  }

  /// م348 — رفعُ الأشعة من التخبئة (قبل أوّل حسمٍ حيّ أو أوفلاين).
  /// نفسُ قاعدة [LicenseSnapshot.xrayAllowed]: `false` الصريحةُ وحدَها توقف.
  bool cachedXrayAllowed() {
    final f = _cache['features'];
    if (f is Map) return f['allow_xray'] != false;
    return true;
  }

  /// م192/ب — اختيار العيادات النشطة على الخادم ثم تحديث التخبئة بإعادة
  /// تحقق فوري (فتظهر القراءة-فقط في كل الواجهات بلا إعادة تشغيل).
  Future<LicenseSnapshot> setActiveClinics(List<String> clinics) async {
    final cloud = _cloud;
    if (cloud == null) {
      throw const LicenseException('اختيار العيادات النشطة يتطلب اتصالاً.');
    }
    try {
      await cloud.setActiveClinics(clinics);
    } catch (e) {
      final s = '$e';
      final msg = s.contains('active_clinics_over_limit')
          ? 'العدد المختار يتجاوز حدّ خطتك.'
          : 'تعذّر حفظ الاختيار: $s';
      throw LicenseException(msg);
    }
    return evaluate();
  }

  /// م192/ب — القائمة النشطة من آخر حمولة مخبَّأة (متزامن، بلا شبكة).
  List<String> cachedActiveClinics() {
    final f = _cache['features'];
    if (f is! Map) return const [];
    final a = f['active_clinics'];
    if (a is! List) return const [];
    return [
      for (final e in a)
        if ('$e'.trim().isNotEmpty) '$e'.trim(),
    ];
  }

  /// ══ م318 — إعادةُ تسميةِ عيادةٍ **تحمل معها اختيارَ النشطة** ══
  ///
  /// `active_clinics` تعيش في حمولة الترخيص، وإعادةُ التسمية تكنس الصفوفَ
  /// والإعداداتِ ولا تمسّها ⇒ يبقى الاختيارُ على الاسم القديم فيبطل
  /// (`hasValidActive == false`). وقد كان ذلك **يفتح الحدَّ كلَّه** (م318 في
  /// `clinic_access.dart`)؛ وبعد الفشلِ الآمن صار يُغلقه ويطلب اختياراً
  /// جديداً — وكلاهما إزعاجٌ لا داعيَ له، فالمالكُ **لم يغيّر اختياره** بل
  /// غيّر اسماً.
  ///
  /// فتُعاد التسميةُ **داخل التخبئة** فوراً (تعمل أوفلاين)، ويتكفّل
  /// [setActiveClinics] بإبلاغ الخادم حين يتوفّر اتصال.
  ///
  /// 🔴 ولا تُنشئ خانةً ولا تُوسّع الحدّ: **استبدالُ اسمٍ باسمٍ** لا غير —
  /// فلو لم يكن القديمُ نشطاً لم يتغيّر شيء، ولا يزيد الطولُ بحال.
  /// يعيد `true` إن كان الاسمُ القديمُ ضمن النشطة فعلاً.
  bool renameActiveClinic(String oldName, String newName) {
    final from = oldName.trim();
    final to = newName.trim();
    if (from.isEmpty || to.isEmpty || from == to) return false;
    final cache = Map<String, Object?>.from(_cache);
    final f = cache['features'];
    if (f is! Map) return false;
    final feats = Map<String, Object?>.from(f);
    final a = feats['active_clinics'];
    if (a is! List) return false;
    var hit = false;
    final next = <String>[];
    for (final e in a) {
      final s = '$e'.trim();
      if (s.isEmpty) continue;
      if (s == from) {
        hit = true;
        // الاسمُ الجديدُ قد يكون نشطاً سلفاً (دمجُ اسمين) ⇒ لا يُكرَّر.
        if (!next.contains(to)) next.add(to);
      } else if (!next.contains(s)) {
        next.add(s);
      }
    }
    if (!hit) return false;
    feats['active_clinics'] = next;
    cache['features'] = feats;
    _writeMeta(_kCache, jsonencodeSafe(cache));
    return true;
  }

  /// مسح تخبئة الترخيص (تبديل حساب).
  void reset() {
    for (final k in [_kCache, _kCacheAt, _kLastServer]) {
      _db.execute('DELETE FROM metadata WHERE key = ?', [k]);
    }
  }
}

/// ترميز JSON آمن (لا يرمي على قيمٍ غير قابلة للترميز — يُسقطها).
String jsonencodeSafe(Object? v) {
  try {
    return jsonEncode(v);
  } catch (_) {
    return '{}';
  }
}

class LicenseException implements Exception {
  const LicenseException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// م192/ج — تخفيضٌ مرفوض: المستهلَك أكبر من حصة الخطة الجديدة. يحمل
/// الأرقام الثلاثة كي تعرض الواجهة نافذة الخيارين (تحرير مساحة / مساحة
/// إضافية من مزوّد الخدمة). **الكود يبقى صالحاً** ويُعاد إدخاله بعد الحل.
class StorageOverLimitException extends LicenseException {
  const StorageOverLimitException({
    required this.usedBytes,
    required this.quotaBytes,
    required this.overBytes,
  }) : super('المساحة المستخدمة أكبر من حصة الخطة الجديدة.');
  final int usedBytes;
  final int quotaBytes;
  final int overBytes;
}

/// يلتقط حمولة `storage_over_limit:{"used":..,"quota":..,"over":..}` من نص
/// خطأ الخادم — null إن لم تكن منه.
StorageOverLimitException? parseStorageOverLimit(String error) {
  final i = error.indexOf('storage_over_limit:');
  if (i < 0) return null;
  final start = error.indexOf('{', i);
  final end = error.indexOf('}', start);
  if (start < 0 || end < 0) {
    return const StorageOverLimitException(
      usedBytes: 0,
      quotaBytes: 0,
      overBytes: 0,
    );
  }
  try {
    final m = jsonDecode(error.substring(start, end + 1));
    if (m is! Map) throw const FormatException();
    int n(Object? v) => int.tryParse('$v') ?? 0;
    return StorageOverLimitException(
      usedBytes: n(m['used']),
      quotaBytes: n(m['quota']),
      overBytes: n(m['over']),
    );
  } catch (_) {
    return const StorageOverLimitException(
      usedBytes: 0,
      quotaBytes: 0,
      overBytes: 0,
    );
  }
}
