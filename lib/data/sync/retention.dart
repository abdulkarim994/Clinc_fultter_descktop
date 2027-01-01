/// م71 — احتفاظ المواعيد: شطب تلقائي بعد أسبوع + حذف فعلي من السحابة.
///
/// قرار المالك الصريح: «المواعيد تحذف بعد مضي أسبوع تلقائياً — ما في داعي
/// للأبد المواعيد تتخزن». نظام الدور يفعلها أصلاً يومياً (م56)؛ هذه الوحدة
/// تضيف النظير للحجز التقليدي، وتكمل الحلقة المفقودة في النظامين معاً:
/// الشطب وحده يترك شاهد قبر يعيش على الخادم للأبد — هنا يُستدعى
/// `purge_expired` (موجود على الخادم منذ زمن بلا مستدعٍ) ليحذف الشواهد
/// القديمة حذفاً فعلياً.
///
/// المهلتان — ولماذا ليستا رقماً واحداً
/// ─────────────────────────────────────
///   7 أيام  : عمر الموعد الماضي قبل شطبه. **بتاريخ الموعد نفسه** لا بوقت
///             آخر تعديل — موعد مستقبلي لا يُشطب مهما قدُم إنشاؤه.
///   30 يوماً: عمر الشاهد قبل حذفه النهائي من الخادم. الفارق مقصود:
///             الشاهد هو ما يُبلغ بقية الأجهزة بالحذف، فلو حُذف فور
///             الشطب لبقي الموعد حياً على جهاز كان مطفأً أياماً. ثلاثون
///             يوماً تغطي غياب أي جهاز واقعي؛ جهاز غائب أكثر من شهر قد
///             يعرض محلياً موعداً قديماً حُذف — مقبول ومصارَح به (نفس
///             فلسفة نافذة applied_ops وأفق الضغط 0013).
///
/// البوابات: الكنسة مرة يومياً، والحذف الخادمي مرة أسبوعياً — معلّقتان على
/// اكتمال دورة مزامنة (لا على فتح شاشة)، فتعملان حتى لو بقي التطبيق على
/// تبويب واحد طوال اليوم. الحالة في sync_meta لكل حساب.
///
/// الحذف الفعلي يشمل شواهد **كل** الكيانات (مواعيد، دور، سجلات، أشعة…) —
/// الشاهد الذي أدى مهمته التبليغية لا قيمة لبقائه أياً كان كيانه.
library;

import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'engine.dart' show EngineStatus;
import 'context.dart';

/// عقد الحذف الفعلي للشواهد — SupabaseTransport ينفذه فوق RPC
/// `purge_expired`؛ الوضع المحلي بلا منفذ فيُمرَّر null وتصمت الخطوة.
abstract interface class TombstonePurge {
  /// يحذف شواهد قبور المستدعي الأقدم من [retainDays] حذفاً فعلياً.
  /// يعيد عدد المحذوف.
  Future<int> purgeExpired({required int retainDays});
}

class RetentionPolicy {
  const RetentionPolicy({
    this.appointmentsDays = 7,
    this.tombstoneRetainDays = 30,
    this.purgeEveryDays = 7,
    this.auditRetainMonths = 12,
    this.vacuumMinFreePages = 2000,
    this.vacuumEveryDays = 30,
    this.vacuumMinFreeFraction = 0.10,
  });

  /// عمر الموعد الماضي قبل الشطب (بتاريخ الموعد).
  final int appointmentsDays;

  /// عمر الشاهد قبل الحذف الفعلي من الخادم.
  final int tombstoneRetainDays;

  /// تواتر نداء الحذف الفعلي.
  final int purgeEveryDays;

  /// م335 — عمرُ قيدِ التدقيق **المدفوع** قبل حذفه من الجهاز.
  ///
  /// **12 شهراً** — قرارُ المالك 2026-09-03 («نزّله وحتى عام واحد عادي»)،
  /// نازلاً من 24. و**نفسُ رقم الخادم** في
  /// `0089_audit_log_ttl_12_months.sql`: رقمان يفترقان يعنيان ذاكرتين
  /// مختلفتين لسجلٍّ واحد، وشاهدٌ يقرأ الملفّين معاً يمنع ذلك.
  ///
  /// ⚠️ وأُبلغتُ المالكَ صريحاً أنّ هذا الدفترَ هو ما يُسأل عنه في شكوى
  /// خصوصية، وأنّ سنةً أقصرُ من المعتاد طبّياً — والقرارُ قرارُه.
  ///
  /// 🔴 والمدفوعُ وحدَه: القيدُ الذي لم يصل الخادمَ هو **النسخةُ الوحيدة**.
  final int auditRetainMonths;

  /// م335 — أدنى عددِ صفحاتٍ حرّةٍ يستحقّ `VACUUM`.
  ///
  /// الكنسُ يُعيد كتابةَ الملفِّ كلِّه، فتشغيلُه بلا شيءٍ يُحرَّر تجميدٌ بلا
  /// مقابل. و2000 صفحةٍ ≈ 8 م.ب على صفحةِ 4 ك.ب.
  final int vacuumMinFreePages;

  /// م335 — أقلُّ فاصلٍ بين كنستين.
  final int vacuumEveryDays;

  /// م469 — أدنى نسبةِ صفحاتٍ حرّةٍ إلى صفحاتِ الملف كلِّها (0.10 = عُشر).
  final double vacuumMinFreeFraction;
}

class RetentionSweepResult {
  const RetentionSweepResult({
    required this.swept,
    required this.purged,
    this.auditPruned = 0,
    this.vacuumed = false,
  });

  /// مواعيد شُطبت في هذه الكنسة.
  final int swept;

  /// شواهد حُذفت فعلياً من الخادم (null = لم يحن موعد النداء أو لا منفذ).
  final int? purged;

  /// م335 — قيودُ تدقيقٍ **مدفوعةٌ** حُذفت من الجهاز في هذه الكنسة.
  final int auditPruned;

  /// م335 — هل جرى `VACUUM` فعلاً (لا «هل حان موعدُه»).
  final bool vacuumed;
}

/// سياسة المالك #3 («يمنع الحذف نهائيا»): الجداول السريرية والمالية
/// التي لا يجوز للكنسة المحلية حذفها أو تطهيرها محلياً أبداً.
const Set<String> kRetentionProtectedTables = <String>{
  'patients',
  'records',
  'debts',
  'prosthetics',
  'expenses',
  'xrays',
};

String _dayKey(String uid) => 'retention_day_$uid';
String _purgeKey(String uid) => 'retention_purge_ms_$uid';
String _vacuumKey(String uid) => 'retention_vacuum_ms_$uid';

class RetentionSweeper {
  RetentionSweeper({
    required this.ctx,
    this.purge,
    this.policy = const RetentionPolicy(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final SyncContext ctx;
  final TombstonePurge? purge;
  final RetentionPolicy policy;
  final DateTime Function() _now;

  String get _uid => ctx.db.getOwnerUid() ?? 'local';

  bool _busy = false;

  /// خطاف المحرك — يُسجَّل في statusListeners.
  void onEngineStatus(EngineStatus s) {
    if (s.phase != 'complete' || _busy) return;
    _busy = true;
    Future(() async {
      try {
        await sweep();
      } catch (_) {/* أفضل جهد — الدورة التالية تعيد */} finally {
        _busy = false;
      }
    });
  }

  String _dateStr(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// الكنسة الكاملة: شطب المواعيد القديمة (مرة يومياً) ثم الحذف الفعلي
  /// للشواهد (مرة أسبوعياً). قابلة للنداء اليدوي من الاختبارات.
  Future<RetentionSweepResult> sweep({bool force = false}) async {
    // A clinic login must never launch tenant-wide cleanup, including
    // implicit appointment deletions on first sync.
    if (ctx.isStaleEpoch) {
      return const RetentionSweepResult(swept: 0, purged: null);
    }
    final managesTenant = ctx.clinicPermissions?.call() == null;
    final today = _dateStr(_now());
    var swept = 0;

    // ── ١) شطب المواعيد الماضية — بوابة يوم ──────────────────────────────
    final lastDay = '${getMetaValue(ctx.db, _dayKey(_uid)) ?? ''}';
    if (force || lastDay != today) {
      if (managesTenant) swept = _sweepAppointments();
      setMetaValue(ctx.db, _dayKey(_uid), today, _uid);
    }

    // ── ٢) الحذف الفعلي للشواهد — بوابة أسبوع ────────────────────────────
    int? purged;
    final p = purge;
    if (p != null && managesTenant) {
      final lastMs =
          int.tryParse('${getMetaValue(ctx.db, _purgeKey(_uid)) ?? ''}') ?? 0;
      final due = _now().millisecondsSinceEpoch - lastMs >
          policy.purgeEveryDays * 24 * 60 * 60 * 1000;
      if (force || due) {
        // فشل النداء لا يقدّم البوابة — يُعاد مع الدورة المكتملة التالية.
        purged = await p.purgeExpired(retainDays: policy.tombstoneRetainDays);
        if (ctx.isStaleEpoch) {
          return RetentionSweepResult(swept: swept, purged: purged);
        }
        setMetaValue(ctx.db, _purgeKey(_uid),
            '${_now().millisecondsSinceEpoch}', _uid);
      }
    }

    // ── ٣) م335 — سقفُ سجلِّ التدقيق على الجهاز — بوابةُ اليوم نفسِها ────
    //
    //  🔴 لم يكن في المشروع كلِّه `DELETE` واحدٌ على `audit_events`: كلُّ
    //  فتحةِ ملفِّ مريضٍ تُضيف قيداً يبقى إلى الأبد على جهاز الصديق.
    //  والخادمُ يقلّم بعد 12 شهراً (0089، م336) — فالجهازُ بالرقم نفسِه.
    var auditPruned = 0;
    if (force || lastDay != today) {
      auditPruned = _pruneAudit();
    }

    // ── ٤) م335 — الكنسُ الفعليّ — بوابةُ شهرٍ وعتبةُ صفحاتٍ حرّة ─────────
    //
    //  🔴 الحذفُ وحدَه **لا يحرّر بايتاً**: SQLite يُفرّغ الصفحاتِ ويُبقي
    //  حجمَ الملفّ. فبلا كنسٍ تكبر قاعدةُ الجهاز في اتجاهٍ واحدٍ فقط مهما
    //  حذفنا. والكنسُ ثمنُه إعادةُ كتابةِ الملفِّ كلِّه ⇒ بوّابتان معاً:
    //  الزمنُ (شهر) **والجدوى** (صفحاتٌ حرّةٌ تستحقّ).
    final vacuumed = _maybeVacuum(force: force);

    return RetentionSweepResult(
      swept: swept,
      purged: purged,
      auditPruned: auditPruned,
      vacuumed: vacuumed,
    );
  }

  /// يحذف قيودَ التدقيق **المدفوعة** الأقدمَ من [RetentionPolicy.auditRetainMonths].
  ///
  /// 🔴 `pushed = 1` شرطٌ لا زينة: القيدُ الذي لم يصل الخادمَ هو **النسخةُ
  /// الوحيدة**، وحذفُه ثقبٌ في سجلٍّ طبّيٍّ قانونيّ. وجهازٌ بلا إنترنتَ
  /// شهوراً حالةٌ واقعيةٌ لا فرضيّة.
  ///
  /// ولا `ownerClause` هنا: `audit_events` جدولٌ محلّيٌّ بلا عمود مالك،
  /// وقيودُه تُدفع بمعرّف الفاعل. (فحصٌ على البنية لا افتراض.)
  int _pruneAudit() {
    final cutoff = DateTime(
      _now().year,
      _now().month - policy.auditRetainMonths,
      _now().day,
    ).millisecondsSinceEpoch;
    final n = ctx.db.queryFirst(
      'SELECT COUNT(*) AS n FROM audit_events WHERE pushed = 1 AND at < ?',
      [cutoff],
    );
    final count = (n?['n'] as int?) ?? 0;
    if (count == 0) return 0;
    ctx.db.execute(
      'DELETE FROM audit_events WHERE pushed = 1 AND at < ?',
      [cutoff],
    );
    return count;
  }

  /// `VACUUM` حين يستحقّ — ويعيد **هل جرى فعلاً** لا «هل حان موعدُه».
  ///
  /// 🔴 خارجَ أيِّ معاملة: SQLite يرمي «cannot VACUUM from within a
  /// transaction». ولذلك يُنادى هنا في آخرِ الكنسة، بعد أن أُغلقت كلُّ
  /// معاملاتِ الشطب.
  bool _maybeVacuum({bool force = false}) {
    // م469 — 🔴 كانت `'\${…}'` (دولارٌ مهرَّب) ⇒ نصٌّ حرفيٌّ لا قيمة، فـ
    // `lastMs` صفرٌ دائماً وبوّابةُ الشهر **لا تعمل أبداً**: كلُّ دورةٍ
    // مكتملةٍ تجد 2000 صفحةٍ حرّة تُعيد كتابةَ القاعدة كلِّها.
    final lastMs =
        int.tryParse('${getMetaValue(ctx.db, _vacuumKey(_uid)) ?? ''}') ?? 0;
    final due = _now().millisecondsSinceEpoch - lastMs >
        policy.vacuumEveryDays * 24 * 60 * 60 * 1000;
    if (!force && !due) return false;

    // الجدوى: صفحاتٌ حرّةٌ تستحقّ إعادةَ الكتابة. وبدونها الكنسُ تجميدٌ
    // بلا مقابلٍ عند كلِّ دورةِ مزامنةٍ مكتملة.
    final free = ctx.db.queryFirst('PRAGMA freelist_count');
    final pages = (free?.values.first as num?)?.toInt() ?? 0;
    if (pages < policy.vacuumMinFreePages) return false;
    // م469 — والجدوى **نسبيةٌ** أيضاً: قاعدةٌ بعدّة غيغابايتات لا تُعاد
    // كتابتُها كاملةً لتحرير 8 م.ب. يلزم أن تبلغ الصفحاتُ الحرّةُ عُشرَ
    // الملف على الأقل ([RetentionPolicy.vacuumMinFreeFraction]).
    final total = ctx.db.queryFirst('PRAGMA page_count');
    final totalPages = (total?.values.first as num?)?.toInt() ?? 0;
    if (totalPages > 0 &&
        pages < totalPages * policy.vacuumMinFreeFraction) {
      return false;
    }

    ctx.db.execute('VACUUM');
    // م469 — بعد VACUUM يبقى WAL بحجم القاعدة؛ نقطةُ تفتيشٍ مقتطِعة تعيده
    // صفراً (ويقصّه `journal_size_limit` بعد كلِّ نقطة لاحقة).
    try {
      ctx.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (_) {/* best-effort */}
    setMetaValue(
        ctx.db, _vacuumKey(_uid), '${_now().millisecondsSinceEpoch}', _uid);
    return true;
  }

  /// م336 — 🔴 يُفرّغ من الشاهد كلَّ ما يدلّ على شخص.
  ///
  /// ## القياسُ الذي أوجبها
  ///
  /// `delete()` يكتب `{...existing, _deleted: 1}` — **يُبقي الصفَّ كلَّه**
  /// بما فيه اسمُ المريض. والشاهدُ يعيش 30 يوماً على الخادم قبل
  /// `purge_expired` ⇒ اسمُ المريض يبقى **37 يوماً لا 7**. وقرارُ المالك:
  /// «المواعيدُ القديمة ما الها داعي».
  ///
  /// ## ولماذا التفريغُ لا تقصيرُ نافذة الشاهد
  ///
  /// الشاهدُ **هو ما يُخبر الأجهزةَ الأخرى أن تحذف**. تقصيرُه إلى أسبوع
  /// يجعل جهازاً مطفأً ثمانيةَ أيامٍ يحتفظ بالموعد إلى الأبد. فالتفريغُ
  /// يعطي المطلوبَ بلا هذا الثمن.
  ///
  /// ## وحدودُه
  ///
  /// * تُنادى **من الكنسة التلقائية وحدَها** — لا من حذف المستخدم اليدويّ
  ///   (مسارٌ قد يُتراجَع عنه، وتغييرُه خارجَ ما طُلب).
  /// * كتابةٌ مباشرةٌ بـ`UPDATE` لا عبر المستودع: `upsertLocal` يقارن
  ///   بالحاضر ويُسقط الحقولَ التي لم تتغيّر منطقياً، والمطلوبُ هنا
  ///   **محوٌ صريح**. والساعةُ والقذارةُ وُضعتا لحظةَ `delete` قبل سطر.
  /// * ويبقى ما لا يدلّ على أحد (التاريخُ والوقتُ والعيادة) فلا نكسر
  ///   منطقَ مزامنةٍ أو تطهيرٍ لا يلزم كسرُه.
  void _redactSweptAppointment(String id) {
    ctx.db.execute(
      'UPDATE appointments SET patient_name = NULL, notes = NULL, '
      'service = NULL, data = NULL, patient_id = NULL '
      'WHERE id = ? AND _deleted = 1',
      [id],
    );
  }

  /// شطب المواعيد التقليدية الأقدم من [RetentionPolicy.appointmentsDays].
  /// بتاريخ الموعد حصراً: بلا تاريخ أو بتاريخ مستقبلي/حديث ⇒ لا يُمسّ.
  /// الشطب عبر repo.delete: شاهد قبر بساعة جديدة + _dirty فينتشر بالمزامنة
  /// لكل الأجهزة (وdb.kickSync يدفعه فوراً).
  int _sweepAppointments() {
    final cutoff =
        _dateStr(_now().subtract(Duration(days: policy.appointmentsDays)));
    final oc = ctx.db.ownerClause();
    final rows = ctx.db.query(
      'SELECT id FROM appointments '
      "WHERE IFNULL(_deleted,0) = 0 AND IFNULL(date,'') <> '' "
      'AND date < ?${oc.sql}',
      [cutoff, ...oc.params],
    );
    for (final r in rows) {
      final id = '${r['id'] ?? ''}';
      if (id.isEmpty) continue;
      ctx.repos.appointments.delete(id);
      _redactSweptAppointment(id);
    }
    return rows.length;
  }
}
