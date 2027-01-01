/// ============================================================================
///  Sync transport — the injectable server boundary
/// ============================================================================
///
///  The Vue engine called `supabase.rpc('apply_changes' | 'pull_changes')`
///  directly. The Dart port routes BOTH RPCs through this interface so:
///    • the engine is fully testable against an in-memory fake server
///      (the two-device convergence proof), and
///    • M5 plugs in a SupabaseTransport with zero engine changes.
///
///  Wire contracts are verbatim from push.js / pull.js:
///
///  apply_changes(ops):
///    op  = `{ op_id: "<entity>:<id>:<hlc>", entity, action, row }`
///    ack = { results: [ { op_id, id, server_seq } ] }
///
///  pull_changes(p_lower, p_page_txid, p_page_seq, p_upto, p_limit):
///    row = { entity, id, payload, clinic_id, _hlc, _deleted, _origin,
///            server_seq, txid }
///    out = { rows, safe }   // safe = commit-safe txid watermark (pinned)
library;

import 'dart:async';

typedef JsonMap = Map<String, Object?>;

class WireOp {
  const WireOp({
    required this.opId,
    required this.entity,
    required this.action,
    required this.row,
    required this.pushedHlc,
  });

  final String opId;
  final String entity;
  final String action; // 'upsert' | 'delete'
  final JsonMap row;

  /// Client-side only (never sent): the HLC at push time, used to clear
  /// `_dirty` conditionally on ack.
  final String pushedHlc;

  JsonMap toWire() => {
    'op_id': opId,
    'entity': entity,
    'action': action,
    'row': row,
  };
}

class IncompleteAcknowledgement implements Exception {
  const IncompleteAcknowledgement();
}

class ApplyAck {
  const ApplyAck({
    required this.opId,
    required this.id,
    this.serverSeq,
    this.rejected,
    this.applied,
    this.appliedHlc,
    this.ledgerUtc,
    this.ledgerOffset,
  });

  final String opId;
  final String id;
  final int? serverSeq;
  final String? ledgerUtc;
  final int? ledgerOffset;

  /// م193 — سبب رفض الخادم لهذه العملية وحدها (مثل 'clinic_readonly')،
  /// وnull حين قُبلت. الرفض لا يُسقط الدفعة — العميل يحجر الصف محلياً.
  final String? rejected;

  /// م215 — هل **طبّق** الخادمُ كتابتَنا فعلاً؟
  ///
  /// `apply_changes` يُرجع `applied:true/false` لكل عملية: و`false` تعني
  /// أن الصفَّ على الخادم أحدثُ من دفعتنا (خسرنا حسمَ الساعة) فلم تُكتب
  /// قيمتُنا. وكان العميلُ **يتجاهل الحقلَ إطلاقاً** فيمسح `_dirty` وكأن
  /// الكتابة نجحت ⇒ تعديلٌ يظنه المستخدمُ على السحابة وقد تبخّر بلا أثر
  /// ولا يُعاد إرسالُه أبداً. (تدقيقُ م214: أوسعُ بابِ فقدٍ صامتٍ في
  /// المحرك — وهو صامتٌ تماماً: لا سطرَ في `conflict_log` ولا إشارةَ في
  /// الواجهة.)
  ///
  /// الإقرار القديم بلا هذا الحقل لا يُقبل إلا مع رقم تسلسلي موجب.
  final bool? applied;

  /// م215 — ساعةُ الصفِّ على الخادم بعد الدفعة. تُقارن بساعتنا: تطابُقُها
  /// يعني أن قيمتَنا هي القائمةُ فعلاً حتى لو عاد `applied:false` من
  /// تخطٍّ متكرر (`skipped` — نفسُ العملية وصلت مرتين).
  final String? appliedHlc;
}

class PullRow {
  const PullRow({
    required this.entity,
    required this.id,
    required this.payload,
    this.clinicId,
    this.hlc,
    required this.deleted,
    this.origin,
    required this.serverSeq,
    required this.txid,
  });

  final String entity;
  final String id;
  final JsonMap payload;
  final Object? clinicId;
  final String? hlc;
  final bool deleted;
  final String? origin;
  final int serverSeq;
  final int txid;
}

class PullPage {
  const PullPage({
    required this.rows,
    required this.safe,
    this.horizon,
    this.seqHorizon,
    this.archiveHorizon,
  });

  final List<PullRow> rows;

  /// Commit-safe txid watermark for this drain window.
  final int safe;

  /// م65 — أفق الضغط الآمن لكل الأجهزة: أدنى `cursor_txid`.
  final int? horizon;

  /// أفق الضغط بوحدة `server_seq` المطابقة لـ `_birthSeq` (من `pull_changes_v2`).
  final int? seqHorizon;

  /// م73 — **أفق الأرشيف**: أعلى `txid` حُذف فعلاً من الخادم بالأرشفة
  /// الباردة. لا يُخلط بـ[horizon] أعلاه: ذاك أدنى مؤشر مطبَّق (لضغط
  /// الشواهد)، وهذا أعلى ما اختفى (لكشف الفجوة).
  ///
  /// الجهاز الذي يجد مؤشره **تحت** هذا الرقم يعلم أن صفوفاً أُرشفت قبل أن
  /// يصلها، فيستدعي الاسترجاع من تلقائه. غيابه (خادم أقدم) ⇒ null ⇒ لا
  /// كشف فجوة ولا استرجاع تلقائي — فشل آمن يبقي السلوك القديم.
  final int? archiveHorizon;
}

abstract interface class SyncTransport {
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops);

  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  });
}

/// م199 — قناةُ **سؤالِ الخادم عن تهيئة الحساب**، منفصلةً عن SyncTransport
/// بنفس منطق قناة التخزين أدناه: النقلُ المزيّف والوضعُ المحلي وخوادمُ أقدم
/// تبقى سليمةً بلا تنفيذٍ لها، ومن لا يدعمها يعمل بالسلوك القديم حرفياً.
///
///  لماذا وُجدت: الحكمُ «هل هذا حسابٌ جديد؟» كان **محلياً بحتاً** — علمٌ في
///  `metadata` لا يُزامن، و`app.config` المحلي. وعلى جهازٍ ثانٍ نظيف كلاهما
///  فارغ، فيُحكَم بـ«جديد» ويُعرض معالجُ الإعداد على حسابٍ مهيَّأ بالكامل
///  (بلاغ المالك). و«لا أعرف» ليست «جديد» — فالسؤال يجب أن يُوجَّه لمن يعلم.
abstract interface class AccountProbeTransport {
  /// `account_config_probe()` — يعيد:
  /// {configured, center_name, clinics, clinic_count, setup_step,
  ///  settings_rows}. القاعدةُ فيه **نفسها** قاعدة العميل
  /// (`isAccountConfigured` + `setupInProgress`) كي لا يفترق الحكمان.
  Future<Map<String, Object?>> accountConfigProbe();
}

/// م472/P0/P2 — قناةُ جلبِ شهرٍ من الخادم (للجلب عند الطلب بعد إخلاءٍ محليّ).
/// منفصلةٌ عن SyncTransport كي يبقى المزيّفُ والمحليُّ سليمَين بلا تنفيذٍ لها؛
/// من يدعمها ينفّذها (SupabaseTransport + FakeSyncServer للاختبارات)، ومن لا
/// فلا جلبَ عند الطلب — فشلٌ آمنٌ يبقي السلوكَ القديم.
abstract interface class MonthFetchTransport {
  /// صفوفُ (`entity`, شهر `YYYY-MM`) من `sync_rows` كاملةً (تُدمَج محلياً
  /// بالمسار نفسه). فارغةٌ عند نجاح الجلب بلا صفوف؛ ترمي عند تعذّر النقل
  /// كي يبقي المنادي الشهر غير مكتمل ويعيد المحاولة بأمان.
  Future<List<PullRow>> fetchEntityMonth(
    String entity,
    String month, {
    int limit,
  });
}

/// م474 — قناةُ ذيلِ السحب: أحدثُ صفوفِ الحسابِ حسب **الإدخال** (`txid`
/// تنازلياً) لأيِّ كيانٍ وتاريخ — «ما أُدخل حديثاً» حرفياً، ومنه سجلٌّ
/// قديمُ التاريخِ حديثُ الإدخال. منفصلةٌ عن SyncTransport كي يبقى
/// المزيَّفُ والمحليُّ وخوادمُ أقدمُ سليمةً بلا تنفيذٍ لها؛ من يدعمها
/// ينفّذها (`pull_tail`)، ومن لا فالتمهيدُ الشهريُّ وحده — فشلٌ آمن.
abstract interface class TailFetchTransport {
  /// صفوفُ الذيلِ كاملةً (تُدمَج محلياً بالمسار نفسه، والمؤشرُ لا يُمَسّ).
  /// فارغةٌ إن لم يوجد أو تعذّر — لا استثناءَ يصعد.
  Future<List<PullRow>> pullTail({int count});
}

/// م474 — قناةُ القراءةِ الباردةِ للمريض: القديمُ **عند الطلب** لا بالسحب.
/// البحثُ الاسميُّ حين الغيابِ المحليِّ + ملفُّ المريضِ الكاملُ عند الفتح —
/// فيُعرَض القديمُ بلا انتظارِ سحبِ التاريخِ كلِّه. منفصلةٌ كأخواتِها؛ من
/// يدعمها ينفّذها، ومن لا فمحليٌّ فقط + الخلفيةُ تكمل كالمعتاد.
/// م475 — المرضى النشطون بصفحات (`list_active_patients`، هجرة 0101).
/// النشيطُ = له سجلٌ/تركيبةٌ بتاريخ ≥ الآن − [months]. الصفحاتُ keyset على
/// `id` ([afterId] = آخرُ معرّفٍ استُلم). فارغةٌ عند الغياب أو التعذّر.
abstract interface class ActivePatientsTransport {
  Future<List<PullRow>> listActivePatients({
    int months = 6,
    String? afterId,
    int limit = 200,
  });
}

/// م475/ه-2 — بحث المرضى الخادميّ المقسَّم (`search_patients_paged`، هجرة 0102).
/// [kind]: `name` | `phone` | `file`. الصفحاتُ keyset على id ([afterId]).
/// فارغةٌ عند الغياب أو التعذّر (لا ترمي).
abstract interface class PagedPatientSearchTransport {
  Future<List<PullRow>> searchPatientsPaged({
    required String kind,
    required String query,
    String? afterId,
    int limit = 25,
  });
}

/// Returns true only after a server-confirmed terminal page. A legacy
/// fallback may reach its row cap without proving history completeness.
abstract interface class BatchedHistoryTransport {
  Future<bool> readHistoryBatches({
    String? key,
    String? name,
    required Future<void> Function(List<PullRow>) accept,
    required bool Function() current,
  });
}

abstract interface class RegistryMatchTransport {
  Future<List<PullRow>> registryMatch(String name, {
    String? id,
    required PatientSearchCancellation cancellation,
  });
}

abstract interface class ColdPatientReadTransport {
  /// `search_patients_by_name(p_q)` — صفوفُ `patients` المطابقةُ (يحتوي).
  /// فارغةٌ عند الغيابِ أو التعذُّر — لا استثناءَ يصعد.
  Future<List<PullRow>> searchPatientsByName(String query);

  /// `fetch_patient_history(p_key, p_name)` — ملفُّ المريضِ (كلُّ الكياناتِ
  /// المرتبطةِ به، والشواهدُ مشمولةٌ فيطبّق الدمجُ الحذفَ). فارغةٌ عند
  /// الغيابِ أو التعذُّر — لا استثناءَ يصعد.
  Future<List<PullRow>> fetchPatientHistory({String? key, String? name});
}

/// م134 — قناة حصة التخزين (المرحلة ٣). منفصلة عن SyncTransport كي يبقى
/// النقلُ المزيّف (الوضع المحلي) وخوادمُ أقدمُ سليمةً بلا تنفيذٍ لها؛ من
/// يدعمها يُنفّذها (SupabaseTransport)، ومن لا فالمقياس يعمل محلياً وحده.
abstract interface class StorageTransport {
  /// {used_bytes, file_count, quota_bytes} للمستخدم الحالي.
  ///
  /// م198 — [deviceId] يجعل الخادم يصدّر **مساهمة هذا الجهاز** ضمن الحمولة
  /// (`my_device_bytes`) بجانب المجموع، فيحسب المقياسُ نصيبَ الأجهزة الأخرى
  /// طرحاً معلوماً. كان يخمّنه بطرح «آخر ما بلّغناه» من رقم الخادم — وهو
  /// التخمين الذي أنتج سقّاطةً لا تنزل بالحذف (م198، لقطات المالك).
  Future<Map<String, Object?>> getMyStorage({String? deviceId});

  /// تبليغ قياس الجهاز — يعيد الحالة المحدَّثة.
  ///
  /// م198 — [deviceId] لم يكن يُمرَّر قط، فكانت مساهماتُ كل الأجهزة تُكتب في
  /// صفٍّ واحد اسمه `legacy` — أي «آخرُ مبلِّغٍ يفوز» بعينه، وهو ما وُجد
  /// جدولُ `storage_by_device` لإبطاله. (القياس: الجدول كان فارغاً تماماً.)
  Future<Map<String, Object?>> reportMyStorage(
    int usedBytes,
    int fileCount, {
    String? deviceId,
  });
}

/// م135 — قناة الترخيص (المرحلة ٥). التحقّق من الاشتراك وتفعيله بالكود.
/// كلاهما محصورٌ بـauth.uid() داخل الدالة على الخادم.
abstract interface class LicenseTransport {
  /// verify_license(device) — يعيد حمولة الترخيص الكاملة:
  /// {enforce, status, plan_code, features, expires_at, server_time,
  ///  session_epoch, trial{enabled,days}, device_allowed, storage{...}}.
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> device);

  /// activate_code(code, device) — يعيد حمولة verify_license بعد التفعيل،
  /// أو يرمي عند كودٍ غير صالح/مستخدَم/محدود المعدّل.
  Future<Map<String, Object?>> activateCode(
    String code,
    Map<String, Object?> device,
  );

  /// المرحلة د: get_my_subscription — تفاصيل إضافية لشاشة الاشتراك:
  /// {status, plan_code, plan_name, trial, starts_at, expires_at,
  ///  code_prefix, last_verified, last_sync, device_count}.
  Future<Map<String, Object?>> getMySubscription();

  /// المرحلة د: list_public_plans — الباقات النشطة للمقارنة (code/name/features).
  Future<List<Map<String, Object?>>> listPublicPlans();

  /// م192/ب — set_active_clinics(list): اختيار العيادات النشطة ضمن حدّ
  /// الخطة؛ الباقي يصير قراءةً فقط على الخادم والعميل معاً. تمرير قائمة
  /// فارغة يمسح الاختيار (يُلغي وضع القراءة-فقط حين يعود العدد ضمن الحد).
  Future<Map<String, Object?>> setActiveClinics(List<String> clinics);

  /// release_my_device(device_id) — **لم يعد يُنادى من التطبيق** (م346):
  /// المقاعدُ لا تتحرّر إلا من لوحة التحكم، والخادمُ (0090) جعل الدالةَ بلا
  /// أثرٍ للنسخ القديمة. يبقى في العقد لتوافق المزوّرات، ويعيد false.
  Future<bool> releaseDevice(String deviceId);
}

/// المرحلة هـ — قناة الإشعارات داخل التطبيق (بلا Firebase/دفع). ثلاثة نداءات
/// خادميّة محصورةٌ بـauth.uid() داخل دوالّها. منفصلةٌ عن SyncTransport كي يبقى
/// النقلُ المزيّف (الوضع المحلي) وخوادمُ أقدمُ سليمةً بلا تنفيذٍ لها؛ من
/// يدعمها يُنفّذها (SupabaseTransport)، ومن لا فالمستدعي يتحقق `t is
/// NotificationsTransport` ويصمت محلياً.
abstract interface class NotificationsTransport {
  /// get_my_notifications() — مصفوفة الإشعارات غير المقروءة للمستخدم الحالي،
  /// كلٌّ `{id,title,body,kind,data,created_at}` و`data`={image_url?,
  /// action_label?, action_url?}. الأقدم أولاً.
  Future<List<Map<String, Object?>>> getMyNotifications();

  /// mark_notification_read(p_id) — يعلّم إشعاراً مقروءاً (self).
  Future<void> markNotificationRead(String id);

  /// get_app_update() — {enabled bool, version text, url text, notes text}.
  Future<Map<String, Object?>> getAppUpdate();
}

/// م384 — **البحثُ السحابيُّ برقمِ الملفّ**: نداءٌ خادميٌّ واحدٌ للقراءة.
///
/// ## لماذا واجهةٌ منفصلةٌ لا إضافةٌ إلى [SyncTransport]
///
/// نفسُ سببِ [NotificationsTransport] حرفياً: النقلُ المزيَّف (الوضعُ المحليّ)
/// وخوادمُ أقدمُ لا تملك الدالّةَ، فإضافتُها إلى الواجهة الأمِّ تُكسر كلَّ
/// مُنفِّذٍ. ومن يدعمها يُنفّذها، والمستدعي يتحقّق `t is FileCodeSearchTransport`
/// **ويعمل محلياً وحدَه** إن لم تكن مدعومة.
///
/// ## 🔴 ولماذا لزمت أصلاً — والقياسُ يصحّح ادّعاءً قديماً
///
/// كان في المستودع مسلكُ «محليٌّ أوّلاً ثمّ سحابيّ» للهاتف
/// (`patients_repository._coldAugment` مع خطّافِ `coldPhoneSearch`) — **وقِيس
/// أنّه ميّتٌ في الإنتاج**: الخطّافُ لا يُسنَد في `lib` كلِّه، و`isOnline`
/// افتراضُها `false` ولا تُسنَد. أي بوّابتان مستقلّتان تضمنان ألّا يعمل.
///
/// ⇒ فالمسلكُ الجديدُ **مربوطٌ فعلاً** لا خطّافاً ينتظر مَن يوصله.
abstract interface class FileCodeSearchTransport {
  /// `search_patients_by_file_code(p_code)` — صفوفُ مرضى الحساب الحاليِّ
  /// المطابقةُ للرقم **مطابقةً تامّة**، محصورةٌ بـ`auth.uid()` داخل الدالّة.
  ///
  /// تعيد قائمةً (فارغةً = لا مطابقَ على الخادم)، **وترمي عند تعذُّر
  /// الاتصال** — والتمييزُ بينهما لازمٌ لا تحسين: «لا مطابق» و«لم أستطع
  /// السؤال» نتيجتان تُقالان للمستخدم بعبارتين مختلفتين.
  Future<List<Map<String, Object?>>> searchPatientsByFileCode(String code);
}

// ════════════════════════════════════════════════════════════════════════════
//  البحث الموحّد — `search_patients_v2` (هجرة 0110)
// ════════════════════════════════════════════════════════════════════════════

/// صفُّ نتيجةٍ **نحيف**: ما يلزم بطاقةَ النتيجة فقط (لا حمولةَ ولا ملفَّ كاملاً).
class PatientSearchRow {
  final bool registered;
  final String lastActivity;
  const PatientSearchRow({
    required this.id,
    this.registered = true,
    this.lastActivity = '',
    required this.name,
    this.fileCode = '',
    this.clinicId = '',
    required this.bucket,
    required this.sortKey,
  });

  final String id;
  final String name;
  final String fileCode;

  /// `sync_rows.clinic_id` (= TRIM(اسم العيادة) — `clinicKeyFor`).
  final String clinicId;

  /// 0 تامّ · 1 بادئة · 2 احتواء · 3 مشابه.
  final int bucket;

  /// Opaque server ordering key (including fuzzy score prefixes). Echo exactly
  /// in the keyset; never reconstruct it from the displayed name.
  final String sortKey;
}

/// Last consumed raw tuple, excluding lookahead and before client filtering.
/// Keys are echoed unchanged; the client does not reconstruct server ranks.
class PatientSearchCursor {
  const PatientSearchCursor({
    required this.bucket,
    required this.sortKey,
    required this.id,
  });

  final int bucket;
  final String sortKey;
  final String id;
}

/// سببُ تعذّر السؤال — **ليس** «لا نتائج». (درسُ م384: «لا مطابق» و«لم أستطع
/// السؤال» جوابان مختلفان يُقالان للمستخدم بعبارتين مختلفتين.)
enum PatientSearchFailure {
  /// لا شبكة (البوابة المحلية قالت أوفلاين) — لم يُرسَل شيء.
  offline,

  /// أُرسل الطلبُ وفشل (مهلة/شبكة/5xx/401 بعد التجديد/دالةٌ غائبة...).
  unreachable,
}

/// نتيجةُ نداء البحث — **لا تُبتلع الأخطاء**: إمّا صفوفٌ (قد تكون فارغةً =
/// «لا نتائج» حقيقية) وإمّا [failure] غيرُ null.
class PatientSearchResult {
  const PatientSearchResult.ok(this.rows)
      : failure = null,
        detail = null;

  const PatientSearchResult.failed(PatientSearchFailure this.failure,
      {this.detail})
      : rows = const [];

  final List<PatientSearchRow> rows;
  final PatientSearchFailure? failure;

  /// نصُّ الخطأ الخام للتشخيص (لا يُعرض للمستخدم).
  final String? detail;

  bool get ok => failure == null;
}

/// قناةُ البحث الموحّد. منفصلةٌ كأخواتها: من لا يدعمها (خوادمُ أقدم/مزيّفاتٌ
/// قديمة) يبقى سليماً، والمستدعي يتحقّق `t is UnifiedPatientSearchTransport`.
abstract interface class UnifiedPatientSearchTransport {
  /// `search_patients_v2(p_q, p_after_bucket, p_after_key, p_after_id, p_limit)`.
  /// [limit] = حجمُ الصفحة + 1 عادةً (21) ليُعرف «بقي المزيد».
  /// 🔴 **لا ترمي ولا تبتلع**: الفشلُ يعود [PatientSearchResult.failed].
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  });
}

/// One request's cancellation signal, never a shared HTTP client shutdown.
/// Cancellation is synchronous/idempotent; the future completes normally.
/// HTTP abort support does not imply termination of an executing SQL statement.
class PatientSearchCancellation {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }
}

/// Optional capability. Legacy unified transports remain source compatible.
abstract interface class RegistrySearchTransport implements ClinicPatientSearchTransport {
  @override
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query, PatientSearchCursor? after, int limit = 21,
    required PatientSearchCancellation cancellation, String? clinic,
    bool registeredOnly = false,
  });
}

abstract interface class ClinicPatientSearchTransport implements CancellablePatientSearchTransport {
  @override
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query, PatientSearchCursor? after, int limit = 21,
    required PatientSearchCancellation cancellation, String? clinic,
  });
}

abstract interface class CancellablePatientSearchTransport {
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
    required PatientSearchCancellation cancellation,
  });
}

// ════════════════════════════════════════════════════════════════════════════
//  S6 — نافذةُ أولِ مزامنةٍ سريعة (`bootstrap_window`، هجرة 0127)
// ════════════════════════════════════════════════════════════════════════════

/// مؤشّرُ صفحةِ `bootstrap_window`: (مرحلة، مفتاح أ، مفتاح ب). يُمرَّر كما عاد من
/// الخادم ولا يُفسَّر في العميل.
class BootstrapCursor {
  const BootstrapCursor({required this.phase, this.a, this.b});

  final int phase;
  final String? a;
  final String? b;

  @override
  String toString() => 'BootstrapCursor($phase, $a, $b)';
}

/// صفحةٌ من النافذة. [highWater] ثابتٌ طوالَ الجلسة (يُمرَّر في الصفحات التالية)،
/// ومنه يبدأ السحبُ العاديّ: `pullChanges(lower: highWater, …)`.
class BootstrapWindowPage {
  const BootstrapWindowPage({
    this.deferredLogo = false,
    required this.rows,
    required this.next,
    required this.highWater,
    this.maxTxid,
    this.maxServerSeq,
    this.maxFileSeq,
  });

  final List<PullRow> rows;

  /// null = انتهت النافذة.
  final BootstrapCursor? next;

  /// The logo must be merged before committing the window cursor.
  final bool deferredLogo;

  bool get hasMore => next != null;

  /// أدنى txid لم يُضمَن ظهورُه في النافذة؛ نقطةُ بدءِ السحب العاديّ.
  final int highWater;
  final int? maxTxid;
  final int? maxServerSeq;

  /// T2 — أعلى تسلسل رقم ملفٍّ على الخادم (يشمل المحذوفين)، في أولِ صفحةٍ
  /// من مرحلة المرضى فقط (0130). سجلُّ المرضى المحلّيُّ جزئيٌّ فهو أرضيّةُ الترقيم.
  final int? maxFileSeq;
}

/// يُرمى حين لا يملك الخادمُ `bootstrap_window` (هجرة 0127 غير مطبَّقة): المستدعي
/// يرجع إلى السحب الكامل القديم — فشلٌ آمن، لا صمت.
class BootstrapWindowUnavailable implements Exception {
  const BootstrapWindowUnavailable([this.detail]);
  final String? detail;
  @override
  String toString() => 'BootstrapWindowUnavailable(${detail ?? ''})';
}

/// قناةُ النافذة. منفصلةٌ كأخواتها (لا تكسر مزيّفاً لا يدعمها). **ترمي** عند
/// التعذّر ([BootstrapWindowUnavailable] عند غياب الدالة) — «لم أستطع السؤال» لا
/// يُقرأ «نافذةٌ فارغة».
abstract interface class BootstrapWindowTransport {
  /// [since] بصيغة `YYYY-MM-DD`. [highWater] null في الصفحة الأولى ثم قيمةُ
  /// الصفحة الأولى. [apptSince] اختياريٌّ لنافذة المواعيد وحدها.
  Future<BootstrapWindowPage> bootstrapWindow({
    required String since,
    BootstrapCursor? after,
    int? highWater,
    int limit = 1000,
    String? apptSince,
  });
}

/// Optional, backwards-compatible startup reads. Access-only recovery
/// continues to use the ordinary, complete bootstrapWindow response.
abstract interface class StartupImageTransport
    implements BootstrapWindowTransport, TailFetchTransport {
  @override
  Future<BootstrapWindowPage> bootstrapWindow({
    required String since,
    BootstrapCursor? after,
    int? highWater,
    int limit = 1000,
    String? apptSince,
    bool deferLogo = false,
    bool logoOnly = false,
  });

  @override
  Future<List<PullRow>> pullTail({int count = 1500, String? knownLogoHlc});
}

// ════════════════════════════════════════════════════════════════════════════
//  R2 — لقطاتُ المال على الخادم (`money_month_snapshots`)
// ════════════════════════════════════════════════════════════════════════════

/// ناتجُ `money_month_fingerprints`: بصمةُ شهرٍ على الخادم.
class ServerMonthFp {
  const ServerMonthFp({
    required this.month,
    required this.fp,
    required this.liveCount,
    required this.maxTxid,
  });
  final String month;
  final String fp;
  final int liveCount;
  final int maxTxid;
}

/// صفُّ لقطةٍ كما يخزّنه الخادم/يعيده `get_money_snapshots`.
class ServerSnapshotRow {
  const ServerSnapshotRow({
    required this.clinicKey,
    required this.month,
    required this.calcVersion,
    required this.fields,
    required this.usesFallback,
    this.doctorPct,
  });
  final String clinicKey;
  final String month;
  final int calcVersion;
  final Map<String, Object?> fields;
  final bool usesFallback;
  final num? doctorPct;

  Map<String, Object?> toJson() => {
        'clinic_key': clinicKey,
        'calc_version': calcVersion,
        'fields': fields,
        'uses_fallback': usesFallback,
        'doctor_pct': doctorPct,
      };
}

/// قناةُ لقطاتِ المال (اختيارية كأخواتها). **null = الدالةُ غير موجودة على
/// الخادم** (تُحفظ للجلسة) ⇒ المستدعي يتصرّف كما قبل R2. أيُّ تعذّرٍ آخر يرمي.
abstract interface class MoneySnapshotTransport {
  Future<List<ServerMonthFp>?> moneyMonthFingerprints(List<String> months);
  Future<List<ServerSnapshotRow>?> getMoneySnapshots(List<String> months);

  /// true = كُتبت · false = رُفضت (بصمةٌ تغيّرت/عضو) · null = غير مدعومة.
  Future<bool?> upsertMoneySnapshots({
    required String expectedFp,
    required String month,
    required List<ServerSnapshotRow> rows,
  });
}

/// T4 — حسابُ أرقامِ شهرٍ على الخادم (`compute_money_month`، هجرة 0132). **null = الدالةُ غيرُ موجودة**
/// (تُحفظ للجلسة). لا يُعتمد ناتجُها إلا بعد إثبات التكافؤ للقرش على الجهاز نفسه
/// (money_snapshot_sync.dart ← verifyServerCalcParity).
abstract interface class MoneyComputeTransport {
  Future<List<ServerSnapshotRow>?> computeMoneyMonth(
      String month, num doctorPct);
}

class ProfileSlice {
  const ProfileSlice(this.rows, this.next, this.count);
  final List<PullRow> rows;
  final Map<String, dynamic>? next;
  final int? count;
}


/// Owner-only, on-demand history. Does not advance the main sync watermark.
typedef RevenuePage = ({List<PullRow> rows, JsonMap? next});
abstract interface class RevenueHistoryTransport {
  Future<RevenuePage> revenuePage(String owner, JsonMap? after);
}
