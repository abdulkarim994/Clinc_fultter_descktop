/// ============================================================================
///  Shared migration runner — literal Dart port of src/platform/db/migrations.js
/// ============================================================================
///
///  Mirrors the Vue project's `runMigrations()` 1:1. The DB handle is replaced
///  by three injected primitives ([MigrationDb]) so ANY backend (package:sqlite3
///  natively, drift executor, in-memory test db) can run the SAME additive and
///  idempotent migrations and end up with an IDENTICAL schema.
///
///  Guard semantics preserved exactly:
///    • ALTERs tolerate "duplicate column" (idempotent re-run).
///    • Backfills run once, gated by a metadata flag.
///    • A failed phase is non-fatal (warned) and never blocks init.
library;

import '../../core/utils/ar_normalize.dart';
import 'local_tiers.dart';
import 'patient_activity_sql.dart';
import 'schema_sql.dart';

/// Injected DB shim — mirrors the JS `{exec, flagExists, setFlag}` object.
abstract interface class MigrationDb {
  /// Run a DDL/DML statement (throws on error).
  void exec(String sql);

  /// Is `metadata[key]` present?
  bool flagExists(String key);

  /// Upsert `metadata[key] = '1'`.
  void setFlag(String key);

  /// FX2 — عدُّ صفوف جدولٍ حتى [cap] (لقرار تأجيل البناء الثقيل).
  int countUpTo(String table, int cap);
}

bool _isDupCol(Object e) =>
    e.toString().toLowerCase().contains('duplicate column');

/// Run all additive migrations. Returns `syncColsPromoted` so the caller can
/// mirror the mobile `_syncColsPromoted` gate.
({bool syncColsPromoted}) runMigrations(
  MigrationDb db, {
  bool phoneIdentityEnabled = false,
  void Function(String message)? warn,
}) {
  final w = warn ?? (_) {};
  var syncColsPromoted = false;

  // ── 1) Additive sync/isolation columns on pre-Phase-2 tables ─────────────
  for (final table in migrationTables) {
    for (final col in syncColumns) {
      try {
        db.exec('ALTER TABLE $table ADD COLUMN $col;');
      } catch (e) {
        if (!_isDupCol(e)) w('migrate $table.$col: $e');
      }
    }
  }
  for (final idx in migrationIndexes) {
    try {
      db.exec(idx);
    } catch (e) {
      w('index: $e');
    }
  }

  // ── 1-flutter) Additive fix for an upstream schema/repo mismatch ─────────
  // The xrays repository declares a `checksum` column (Phase 6 integrity
  // checksum, referenced by markUploaded's UPDATE) but NO migration in the
  // original codebase ever creates it — a latent prepare-time failure on
  // native SQLite, surfaced by this port's tests. Adding it additively is
  // two-way compatible: the Vue repo already lists `checksum` in its COLUMNS,
  // so its own SQL starts working on a database carrying the column.
  try {
    db.exec('ALTER TABLE xrays ADD COLUMN checksum TEXT;');
  } catch (e) {
    if (!_isDupCol(e)) w('migrate xrays.checksum: $e');
  }

  // ── expenses.payment (نوع دفع المصروف: كاش/تحويل) ────────────────────────
  //  المصروفات كيانٌ حديث؛ النسخُ التي أنشأت جدوله قبل هذا العمود تحتاج
  //  إضافةً لاحقة (والجديدة تُنشئه ضمن CREATE TABLE). الغياب = كاش (COALESCE
  //  في مجاميع المالية)، فلا يفسد صافي الخزينة على البيانات القديمة.
  try {
    db.exec('ALTER TABLE expenses ADD COLUMN payment TEXT;');
  } catch (e) {
    if (!_isDupCol(e)) w('migrate expenses.payment: $e');
  }

  // ── م383) patients.file_code — رقمُ الملفِّ المطبوعُ على اللاصقة ─────────
  //  إضافةٌ محضة: العمودُ الغائبُ يعني «هذا المريضُ بلا رقمِ ملفٍّ بعد»، وهي
  //  حالةٌ مشروعةٌ دائمة (كلُّ مرضى العيادة القدامى كذلك حتى يُطبع لهم).
  //  ⇒ لا ترقيمَ جماعيٌّ ولا تعبئةٌ رجعية: الرقمُ يُمنح حين يُطلب لا قبله.
  //
  //  🔴 وعمودٌ حقيقيٌّ لا مفتاحٌ داخل `data`: حمولةُ `data` تُعاد كتابتُها
  //  كاملةً في كلِّ حفظ (`prepareForStorage`)، فحفظٌ لا يحمل المفتاحَ يمحوه.
  //  والعمودُ الحقيقيُّ لا يُمحى إلا بكتابةٍ صريحةٍ عليه.
  try {
    db.exec('ALTER TABLE patients ADD COLUMN file_code TEXT;');
  } catch (e) {
    if (!_isDupCol(e)) w('migrate patients.file_code: $e');
  }
  try {
    db.exec('CREATE INDEX IF NOT EXISTS idx_patients_file_code '
        'ON patients(file_code);');
  } catch (e) {
    w('migrate idx_patients_file_code: $e');
  }

  // ── م265/د-1) أعمدةُ الطبقات المحلية — لا تسافر أبداً ────────────────────
  //  إضافةٌ محضة: العمودُ الغائبُ يعني «حارّ» (`IFNULL(_tier,0)=0`) فكلُّ
  //  قاعدةٍ قائمةٍ تبقى كما هي حرفياً حتى تُشغَّل النافذة. والعقدُ كلُّه في
  //  `local_tiers.dart` — بما فيه أن `debts` **خارج القائمة إلى الأبد**.
  for (final t in kTieredTables) {
    try {
      db.exec('ALTER TABLE $t ADD COLUMN $kTierColumn INTEGER DEFAULT 0;');
    } catch (e) {
      if (!_isDupCol(e)) w('migrate $t.$kTierColumn: $e');
    }
    try {
      db.exec('ALTER TABLE $t ADD COLUMN $kTierStampColumn TEXT;');
    } catch (e) {
      if (!_isDupCol(e)) w('migrate $t.$kTierStampColumn: $e');
    }
  }

  // ── 2) Phase 1b: promote sync flags from `data` blob → real columns ──────
  try {
    if (!db.flagExists(MigrationFlags.phase1b)) {
      for (final t in phase1bTables) {
        db.exec('''UPDATE $t SET _dirty = json_extract(data,'\$._dirty')
           WHERE data IS NOT NULL AND json_extract(data,'\$._dirty') IS NOT NULL
             AND IFNULL(_dirty,0) <> IFNULL(json_extract(data,'\$._dirty'),0);''');
        for (final col in phase1bTextCols) {
          db.exec('''UPDATE $t SET $col = json_extract(data,'\$.$col')
             WHERE $col IS NULL AND data IS NOT NULL
               AND json_extract(data,'\$.$col') IS NOT NULL;''');
        }
      }
      db.setFlag(MigrationFlags.phase1b);
    }
    syncColsPromoted = true;
  } catch (e) {
    w('phase1b backfill: $e');
  }

  // ── 2ب) دفعة صفر/د (م66): ردم علم التعديل لـ records/xrays وأخواتها ───────
  // بعلمٍ منفصل كي يسري على النسخ التي ثبّتت علم 1ب سابقاً. حرّاس WHERE
  // تجعله بلا أثر على الجداول التي عمودها سليم أصلاً، فإعادة تشغيله آمنة.
  try {
    if (!db.flagExists(MigrationFlags.phase1bRest)) {
      for (final t in phase1bRestTables) {
        db.exec('''UPDATE $t SET _dirty = json_extract(data,'\$._dirty')
           WHERE data IS NOT NULL AND json_extract(data,'\$._dirty') IS NOT NULL
             AND IFNULL(_dirty,0) <> IFNULL(json_extract(data,'\$._dirty'),0);''');
      }
      db.setFlag(MigrationFlags.phase1bRest);
    }
  } catch (e) {
    w('phase1bRest dirty backfill: $e');
  }

  // ── 2ج) م81: عمود «شوهد» لسجل التعارضات ─────────────────────────────────
  // بلا هذا العمود يبقى الجدول يكتب بلا قارئ. إضافة محتملة التكرار ⇒
  // تُبتلع كأي ALTER في هذا الملف.
  try {
    db.exec('ALTER TABLE conflict_log ADD COLUMN seen INTEGER NOT NULL DEFAULT 0;');
  } catch (e) {
    if (!_isDupCol(e)) w('migrate conflict_log.seen: $e');
  }

  // ── 3) Phase 2a: promote hot financial columns on `records` ──────────────
  try {
    for (final (col, typ) in hotRecordColumns) {
      try {
        db.exec('ALTER TABLE records ADD COLUMN $col $typ;');
      } catch (e) {
        if (!_isDupCol(e)) rethrow;
      }
    }
    if (!db.flagExists(MigrationFlags.phase2a)) {
      db.exec('''UPDATE records SET payment = json_extract(data,'\$.payment')
        WHERE payment IS NULL AND data IS NOT NULL AND json_extract(data,'\$.payment') IS NOT NULL;''');
      db.exec('''UPDATE records SET debtId = json_extract(data,'\$.debtId')
        WHERE debtId IS NULL AND data IS NOT NULL AND json_extract(data,'\$.debtId') IS NOT NULL;''');
      for (final c in ['isDebt', 'isPros', 'isDebtPayment']) {
        db.exec(
            '''UPDATE records SET $c = COALESCE(json_extract(data,'\$.$c'), 0) WHERE $c IS NULL;''');
      }
      db.setFlag(MigrationFlags.phase2a);
    }
  } catch (e) {
    w('phase2a backfill: $e');
  }

  // ── 4) Phase 4.1: stable patient_id link column + name-key backfill ──────
  try {
    for (final t in pidTables) {
      try {
        db.exec('ALTER TABLE $t ADD COLUMN patient_id TEXT;');
      } catch (e) {
        if (!_isDupCol(e)) rethrow;
      }
      try {
        db.exec(
            'CREATE INDEX IF NOT EXISTS idx_${t}_patient_id ON $t(patient_id);');
      } catch (_) {
        // non-critical
      }
    }
    if (!db.flagExists(MigrationFlags.phase41)) {
      db.exec('''UPDATE patients SET patient_id = TRIM(name)
        WHERE patient_id IS NULL AND TRIM(IFNULL(name,'')) <> '';''');
      for (final t in pidChildTables) {
        db.exec('''UPDATE $t SET patient_id = TRIM(patient_name)
          WHERE patient_id IS NULL AND TRIM(IFNULL(patient_name,'')) <> '';''');
      }
      db.setFlag(MigrationFlags.phase41);
    }
  } catch (e) {
    w('phase4.1 backfill: $e');
  }

  // ── 5) Phase A: phone-anchored identity (feature-flagged, default OFF) ───
  try {
    if (phoneIdentityEnabled && !db.flagExists(MigrationFlags.phaseA)) {
      final pid =
          "('p:' || ${arNormPhoneSql('phone')} || ':' || ${arNormSql('name')})";
      db.exec('''UPDATE patients SET patient_id = $pid
        WHERE IFNULL(_dirty,0) = 0 AND TRIM(IFNULL(phone,'')) <> '' AND ${arNormPhoneSql('phone')} <> '';''');
      for (final t in ['records', 'debts', 'appointments', 'prosthetics', 'xrays']) {
        db.exec('''UPDATE $t SET patient_id = (
             SELECT MIN(p.patient_id) FROM patients p
             WHERE ${arNormSql('p.name')} = ${arNormSql('$t.patient_name')} AND p.patient_id LIKE 'p:%')
           WHERE IFNULL(_dirty,0) = 0
             AND (SELECT COUNT(DISTINCT p.patient_id) FROM patients p
                  WHERE ${arNormSql('p.name')} = ${arNormSql('$t.patient_name')} AND p.patient_id LIKE 'p:%') = 1;''');
      }
      db.setFlag(MigrationFlags.phaseA);
    }
  } catch (e) {
    w('phaseA identity backfill: $e');
  }

  // ── 6) Phase H: clinic-scoped identity backfill (appointments + xrays) ───
  try {
    if (!db.flagExists(MigrationFlags.phaseH)) {
      db.exec('''UPDATE appointments SET clinic_id = TRIM(clinic)
        WHERE IFNULL(_dirty,0) = 0 AND IFNULL(clinic_id,'') = '' AND TRIM(IFNULL(clinic,'')) <> '';''');
      db.exec('''UPDATE appointments SET clinic_id = TRIM(json_extract(data,'\$.clinic'))
        WHERE IFNULL(_dirty,0) = 0 AND IFNULL(clinic_id,'') = '' AND data IS NOT NULL
          AND TRIM(IFNULL(json_extract(data,'\$.clinic'),'')) <> '';''');
      db.exec('''UPDATE appointments SET patient_id = TRIM(patient_name)
        WHERE IFNULL(_dirty,0) = 0 AND IFNULL(patient_id,'') = '' AND TRIM(IFNULL(patient_name,'')) <> '';''');
      db.exec('''UPDATE appointments SET patient_id = TRIM(json_extract(data,'\$.name'))
        WHERE IFNULL(_dirty,0) = 0 AND IFNULL(patient_id,'') = '' AND data IS NOT NULL
          AND TRIM(IFNULL(json_extract(data,'\$.name'),'')) <> '';''');
      db.exec('''UPDATE xrays SET patient_id = TRIM(patient_name)
        WHERE IFNULL(_dirty,0) = 0 AND IFNULL(patient_id,'') = '' AND TRIM(IFNULL(patient_name,'')) <> '';''');
      db.exec('''UPDATE xrays SET clinic_id = (
           SELECT TRIM(MIN(r.clinic)) FROM records r
           WHERE TRIM(IFNULL(r.clinic,'')) <> '' AND TRIM(r.patient_name) = TRIM(xrays.patient_name))
         WHERE IFNULL(_dirty,0) = 0 AND IFNULL(clinic_id,'') = '' AND TRIM(IFNULL(patient_name,'')) <> ''
           AND (SELECT COUNT(DISTINCT TRIM(r.clinic)) FROM records r
                WHERE TRIM(IFNULL(r.clinic,'')) <> '' AND TRIM(r.patient_name) = TRIM(xrays.patient_name)) = 1;''');
      db.setFlag(MigrationFlags.phaseH);
    }
  } catch (e) {
    w('phaseH clinic-scope backfill: $e');
  }

  // ── 6ب) Phase A2 — الردم الحتمي لهوية الهاتف (م-عزل الهوية) ───────────────
  //
  //  علّة الأصل: هجرة phaseA (القسم 5) تشترط
  //  `COUNT(DISTINCT patient_id) = 1` قبل وسم صفوف الأولاد — فمريضان
  //  متشابهان بهاتفين مختلفين (هويتان) لا يُفصلان أبداً (يبقى العدد ≥ 2
  //  فلا يُلمس شيء)، وهذا جذر اختلاط بياناتهما.
  //
  //  الردم الحتمي هنا **بلا أي شرط تعداد**: كل صفٍّ نظيف (_dirty=0) **له
  //  هاتف** يُوسم بمعرّف هويته المشتق من **هاتفه واسمه هو** (توأم
  //  patientKeyFor: `p:<هاتف مطبَّع>:<اسم مطبَّع>`) — فينفصل السميّان حتماً
  //  على كل الأجهزة بنفس النتيجة. لا يشترط بعلم PHONE_IDENTITY: بيانات
  //  الإنتاج مكتوبةٌ بهذه المفاتيح أصلاً، والردم يوحّد القائم معها.
  //
  //  **صفوف dirty=1 تُترك** عمداً: هجرةٌ لا يصح أن تُنتج تعديلات تُدفع
  //  كتغييرات المستخدم؛ تلك الصفوف تُدفع أولاً ثم تُردَم بجولةٍ لاحقة حين
  //  يعود عمودها dirty=0. والصفوف **بلا هاتف واسمُها مكرَّرٌ بين هويتين
  //  فأكثر** ملتبسةٌ (لا تخمين في إلحاقها بأحدهما) فلا تُلمس، ويُحصَر
  //  عددُها في `metadata` (سجل الهجرة) مع تحذير.
  try {
    if (!db.flagExists('phaseA2_identity_backfill')) {
      const childTables = [
        'records', 'prosthetics', 'debts', 'appointments', 'xrays',
      ];
      // اسم/هاتف الصف مُعامَلان باسم الجدول/اللقب (لا استبدال نصّي هشّ):
      //   الاسم = العمود المرقّى أولاً ثم كتلة الـ blob؛ الهاتف من الكتلة.
      String nameOf(String a) => a.isEmpty
          ? "COALESCE(NULLIF(TRIM(IFNULL(patient_name,'')),''), json_extract(data,'\$.name'))"
          : "COALESCE(NULLIF(TRIM(IFNULL($a.patient_name,'')),''), json_extract($a.data,'\$.name'))";
      String phoneOf(String a) =>
          a.isEmpty ? "json_extract(data,'\$.phone')" : "json_extract($a.data,'\$.phone')";
      final nameExpr = nameOf('');
      final phoneExpr = phoneOf('');
      final normPhone = arNormPhoneSql(phoneExpr);
      final pid = "('p:' || $normPhone || ':' || ${arNormSql(nameExpr)})";

      for (final t in childTables) {
        // (أ) وسمٌ حتمي لكل صفٍّ نظيفٍ له هاتف — بلا شرط تعداد، وبلا
        //     اشتراط فراغ patient_id (إعادة الوسم فوق مفتاحٍ اسميٍّ قديم
        //     أو فوق هوية صحيحة كلاهما آمن: النتيجة نفسها حتماً).
        db.exec('''UPDATE $t SET patient_id = $pid
          WHERE IFNULL(_dirty,0) = 0
            AND data IS NOT NULL
            AND TRIM(IFNULL($phoneExpr,'')) <> '' AND $normPhone <> ''
            AND TRIM(IFNULL($nameExpr,'')) <> '';''');
      }

      // (ب) إعادة بناء صفوف patients هوياتياً:
      //   1) الصفوف التي لها هاتف (عمود phone) تُوسَم بمعرّف هويتها هي —
      //      حتمي، بلا شرط تعداد (توأم phaseA لكن غير مشروط).
      final pPidSelf =
          "('p:' || ${arNormPhoneSql('phone')} || ':' || ${arNormSql('name')})";
      db.exec('''UPDATE patients SET patient_id = $pPidSelf
        WHERE IFNULL(_dirty,0) = 0
          AND TRIM(IFNULL(phone,'')) <> '' AND ${arNormPhoneSql('phone')} <> ''
          AND TRIM(IFNULL(name,'')) <> '';''');
      //   2) هويات موجودة في صفوف الأولاد وغائبة عن جدول المرضى ⇒ تُنشأ
      //      صفوف مرضى جديدة (اسمها اسمُ أول صفٍّ، هاتفها من مفتاح الهوية):
      //      فيحصل كل سميٍّ على صفّه المستقل. المعرّف = patient_id الهوياتي.
      for (final t in childTables) {
        db.exec('''INSERT INTO patients (id, name, patient_id, _dirty, _deleted, owner_uid)
          SELECT c.patient_id,
                 (SELECT $nameExpr FROM $t c2
                    WHERE c2.patient_id = c.patient_id AND c2.data IS NOT NULL
                    ORDER BY c2.rowid LIMIT 1),
                 c.patient_id, 0, 0,
                 (SELECT c3.owner_uid FROM $t c3
                    WHERE c3.patient_id = c.patient_id ORDER BY c3.rowid LIMIT 1)
          FROM (SELECT DISTINCT patient_id FROM $t
                WHERE IFNULL(_dirty,0) = 0 AND patient_id LIKE 'p:%'
                  AND IFNULL(_deleted,0) = 0) c
          WHERE NOT EXISTS (SELECT 1 FROM patients p WHERE p.id = c.patient_id)
            AND NOT EXISTS (SELECT 1 FROM patients p WHERE p.patient_id = c.patient_id);''');
      }

      // (ج) حصر الملتبس: صفوف نظيفة **بلا هاتف** واسمُها (مطبَّعاً) يحمل
      //     هويتين هاتفيتين فأكثر بين صفوف الأولاد ⇒ لا تُلمس. نعدّها في
      //     سجل الهجرة (metadata) لأن شيم الهجرة لا يقرأ (exec فقط).
      final ambiguousUnion = [
        for (final t in childTables)
          '''SELECT '$t' AS tbl, x.rowid AS rid
             FROM $t x
             WHERE IFNULL(x._dirty,0) = 0 AND IFNULL(x._deleted,0) = 0
               AND x.data IS NOT NULL
               AND TRIM(IFNULL(${phoneOf('x')},'')) = ''
               AND TRIM(IFNULL(${nameOf('x')},'')) <> ''
               AND (
                 SELECT COUNT(DISTINCT ${arNormPhoneSql(phoneOf('y'))})
                 FROM $t y
                 WHERE IFNULL(y._dirty,0) = 0 AND y.data IS NOT NULL
                   AND ${arNormSql(nameOf('y'))} = ${arNormSql(nameOf('x'))}
                   AND TRIM(IFNULL(${phoneOf('y')},'')) <> ''
                   AND ${arNormPhoneSql(phoneOf('y'))} <> ''
               ) >= 2''',
      ].join('\nUNION ALL\n');
      db.exec('''INSERT OR REPLACE INTO metadata(key, value)
        VALUES ('phaseA2_ambiguous_count',
                (SELECT CAST(COUNT(*) AS TEXT) FROM ($ambiguousUnion)));''');
      // العدّاد في metadata.phaseA2_ambiguous_count هو التقرير (الشيم لا
      // يقرأ نتائج SQL فلا يمكن شرطُ تحذيرٍ بالعدد — وتحذيرٌ غير مشروط
      // يلوّث إقلاع كل قاعدةٍ نظيفة ويكسر عقد «إقلاع بلا تحذيرات»).

      db.setFlag('phaseA2_identity_backfill');
    }
  } catch (e) {
    w('phaseA2 identity backfill: $e');
  }

  // ── 6.5) م279/ي-1: فهرسُ تاريخٍ **مفردٌ** للتركيبات ──────────────────
  //
  // 🔴 **لماذا فهرسٌ جديدٌ والعمودُ مفهرسٌ سلفاً**: الفهرسُ القائم
  // `idx_pros_clinic_date` **مركّبٌ يبدأ بـ`clinic_id`**، وSQLite لا تقفز
  // على عمودٍ ثانٍ بلا قيدٍ على الأول. فاستعلامُ «تركيباتُ هذا الشهر»
  // (بلا عيادة) كان **مسحاً كاملاً للجدول** رغم وجود فهرسٍ يحمل اسمَ
  // العمود — وهو بالضبط نوعُ الفهرس الذي يبدو موجوداً ولا يعمل.
  //
  // و`records` عندها `idx_records_date` مفردٌ سلفاً فلا تحتاج شيئاً.
  // وإضافةُ فهرسٍ **لا تمسّ بياناً ولا رقماً**: أسوأُ أثرها مساحةٌ ووقتُ
  // كتابةٍ ضئيلان — ولذلك تُشحن بلا مفتاحٍ خلافاً لبقية م279.
  try {
    db.exec('CREATE INDEX IF NOT EXISTS idx_pros_date ON prosthetics(date);');
  } catch (e) {
    w('م279 idx_pros_date: $e');
  }

  // ── 6.6) م293 — **ونفسُ العلّةِ حرفياً في `expenses`** ────────────────
  //
  // كشفه تدقيقُ م292: فهرسا المصروفات كلاهما **مركّبٌ** —
  // `idx_expenses_clinic_date(clinic_id, date)` و
  // `idx_expenses_cat_date(category, date)` — ولا فهرسَ تاريخٍ مفرد.
  // وكلُّ استعلاماتِ المدى في `expenses_repository.dart` (الأسطر 37 · 53 ·
  // 66 · 83 · 130 · 147) تقيّد **التاريخَ وحدَه** بلا عيادةٍ ولا تصنيف:
  //
  //     WHERE _deleted = 0 AND date >= ? AND date < ?
  //
  // فلا تُستعمل بادئةُ أيِّ فهرسٍ ⇒ **مسحٌ كاملٌ للجدول**. ومنها
  // `monthExpenseTotals` (السطر 147) الذي تناديه الخزينةُ والأرباحُ في
  // **كلِّ** فتحةِ شهر — أي أثقلُ مسارٍ يمكن أن يخفيه فهرسٌ ناقص.
  //
  // وهذه هي **م279 نفسُها في جدولٍ آخر**: فهرسٌ يحمل اسمَ العمود ولا
  // يخدم الاستعلام. والدرسُ العامّ: وجودُ `date` في اسمِ فهرسٍ ليس دليلَ
  // خدمةٍ — **الترتيبُ هو الحكم**.
  //
  // وإضافةُ فهرسٍ **لا تمسّ بياناً ولا رقماً** (أسوأُ أثرها مساحةٌ ووقتُ
  // كتابةٍ ضئيلان) ⇒ تُشحن بلا مفتاح، كنظيرها في م279.
  try {
    db.exec('CREATE INDEX IF NOT EXISTS idx_expenses_date ON expenses(date);');
  } catch (e) {
    w('م293 idx_expenses_date: $e');
  }

  // ── 6.7) م302 — فهرسُ **تعبيرٍ** على وصلةِ التركيبةِ في كتلةِ الديون ──
  //
  // ## لماذا
  //
  // م302 قاس أرضيةَ شاشاتِ المال بشكلِ العشر سنين: **92–94% من زمنها قراءةُ
  // جدولِ الديون كاملاً** (158 مث من 168)، والجمعُ في Dart **1%**. والصفوفُ
  // اللازمةُ فعلاً **2.1%** من الجدول، وتُحضَر من ثلاثةِ أبوابٍ — أحدُها
  // البحثُ بـ`prostheticId`، وهو **داخلَ كتلةِ JSON** (لا عمودَ له). فبلا
  // فهرسِ تعبيرٍ يصير مسحاً كاملاً فيُبطَل المكسبُ من حيث جاء.
  //
  // 🔴 **وأمّا `date` فله فهرسُه منذ م225** — `idx_debts_data_date` في
  // `schema_sql.dart`. وكنتُ أضفتُ هنا نظيراً له باسمٍ آخر، فأسقط ذلك
  // **حارسَ م225** (`m225_stop_rereads_test.dart`) لأن SQLite صار يختار
  // فهرسي المكرَّر بدل المتوقَّع. والدرسُ: **قبل إضافةِ فهرسٍ، فتِّشْ عن
  // فهرسٍ على التعبيرِ نفسِه** — والحارسُ هو من كشفه لا القراءة.
  //
  // 🔴 **وفهرسُ التعبير ليس مصدرَ حقيقةٍ ثانياً** — وهو الفرقُ الجوهريُّ عن
  // «ترقيةِ حقلٍ عموداً بترحيل» التي **رُفضت** في م284: العمودُ المرقّى
  // يجب أن يُحدَّث في كلِّ مسارِ كتابةٍ بيدنا، فيتقادم صامتاً إن نسينا
  // مساراً — «وعمودٌ ماليٌّ يتقادم صامتاً أسوأُ من شاشةٍ أبطأ». أمّا فهرسُ
  // التعبير فـ**SQLite** يبنيه من `data` نفسِها ويحدّثه في كلِّ
  // `INSERT/UPDATE` آليّاً ⇒ **يستحيل أن يتقادم**.
  //
  // وإضافةُ فهرسٍ لا تمسّ بياناً ولا رقماً ⇒ تُشحن بلا مفتاح، كنظيرَيها في
  // م279 وم293. (والقراءةُ التي تستفيد منها **مطفأةٌ** بمفتاحها الخاصّ.)
  try {
    db.exec('CREATE INDEX IF NOT EXISTS idx_debts_jpros '
        "ON debts(json_extract(data, '\$.prostheticId'));");
  } catch (e) {
    // نسخةُ SQLite دون 3.9 لا تعرف فهارسَ التعبير. والقراءةُ المستفيدةُ
    // مطفأةٌ افتراضاً، فالفشلُ هنا لا يُعطّل شيئاً.
    w('م302 idx_debts_jpros: $e');
  }

  // ── 6.8) م303 — فهارسُ **يومِ احتسابِ المال** ووصلةِ السجلِّ ───────────
  //
  // دفترُ اليوم يعرض **يوماً** ويقرأ **عشرَ سنين** (مقيسٌ: 974.8 مث عند
  // 42,500 صفٍّ على 120 شهراً). وقراءتُه المقصورةُ شرطُها `incomeDate`
  // (م101 — يومُ وصولِ المال لا تاريخُ الصف) و`recordId` في جدول الديون
  // (م93 — الرابطُ الحقيقيُّ يكتبه الحفظُ على صفِّ الدَّين لا على السجل).
  // وكلاهما **داخلَ كتلةِ JSON** فلا يخدمهما فهرسُ عمود.
  //
  // ولا فهرسَ يُضاف لـ`prostheticId` هنا: أضافه م302 (6.7).
  for (final ix in const [
    'CREATE INDEX IF NOT EXISTS idx_records_jincome '
        "ON records(json_extract(data, '\$.incomeDate'));",
    'CREATE INDEX IF NOT EXISTS idx_pros_jincome '
        "ON prosthetics(json_extract(data, '\$.incomeDate'));",
    'CREATE INDEX IF NOT EXISTS idx_debts_jrecord '
        "ON debts(json_extract(data, '\$.recordId'));",
    // ووصلةُ التحليل بزيارتِه الأصل — يخدم فهرسَ علامات «التحاليل ✓»
    // في دفتر اليوم بلا قراءةِ كلِّ السجلات.
    'CREATE INDEX IF NOT EXISTS idx_records_janalysisof '
        "ON records(json_extract(data, '\$.analysisOf'));",
    // م329 — حسمُ «هل للعيادة صفٌّ؟» باستعلامِ وجودٍ مُفهرَس (clinicHasRows).
    // العيادةُ عمودٌ حيث `clinic` عمودٌ معروف (سجلات · مواعيد · دور)، وJSON
    // حيث ليس كذلك (تركيبات · أشعة · ديون) — قاعدةُ prepareForStorage.
    'CREATE INDEX IF NOT EXISTS idx_records_clinic ON records(clinic);',
    'CREATE INDEX IF NOT EXISTS idx_appts_clinic ON appointments(clinic);',
    'CREATE INDEX IF NOT EXISTS idx_pros_jclinic '
        "ON prosthetics(json_extract(data, '\$.clinic'));",
    'CREATE INDEX IF NOT EXISTS idx_xrays_jclinic '
        "ON xrays(json_extract(data, '\$.clinic'));",
    'CREATE INDEX IF NOT EXISTS idx_debts_jclinic '
        "ON debts(json_extract(data, '\$.clinic'));",
  ]) {
    try {
      db.exec(ix);
    } catch (e) {
      w('م303 فهرسُ تعبير: $e');
    }
  }

  // ── 6.9) م470 — فهارسُ **الاسمِ والموعدِ** داخل الكتلة ────────────────
  //
  // المرحلةُ 1 من دراسة التحمّل تُخرج `moneyTablesProvider` (التاريخُ كلُّه
  // في الذاكرة) من الشاشات. وأكثرُ ما تحتاجه الشاشاتُ منه سؤالان:
  //   • «صفوفُ هذا الاسم» — `getByBlobNames` (ملفُّ المريض، دَينُ صاحبِ
  //     الموعد، هاتفُ الاقتراح). و`name` **في الكتلة** لا عمود (عمودُه
  //     `patient_name` قد يتخلّف — م382) ⇒ بلا فهرسٍ كان مسحاً كاملاً.
  //   • «الصفوفُ الحاملةُ موعداً» — `buildApptMap`. **جزئيٌّ** على الحاضر
  //     وحده: قلّةٌ من السجلات تحمل موعداً، فلا يُدفع حجمُ فهرسٍ لكلِّها.
  //
  // لا مصدرَ حقيقةٍ ثانياً (SQLite يبنيها من `data` نفسِها) ⇒ بلا مفتاح.
  for (final ix in [
    'CREATE INDEX IF NOT EXISTS idx_records_jname '
        "ON records(json_extract(data, '\$.name'));",
    'CREATE INDEX IF NOT EXISTS idx_pros_jname '
        "ON prosthetics(json_extract(data, '\$.name'));",
    'CREATE INDEX IF NOT EXISTS idx_debts_jname '
        "ON debts(json_extract(data, '\$.name'));",
    'CREATE INDEX IF NOT EXISTS idx_records_jappt '
        "ON records(json_extract(data, '\$.appointment')) "
        "WHERE json_extract(data, '\$.appointment') IS NOT NULL;",
    'CREATE INDEX IF NOT EXISTS idx_pros_jappt '
        "ON prosthetics(json_extract(data, '\$.appointment')) "
        "WHERE json_extract(data, '\$.appointment') IS NOT NULL;",
    // دليلُ الهواتف لاقتراحات «زيارة جديدة» (`EntrySuggestIndex`): يُعاد بناؤه
    // بعد كلِّ حفظ، فبلا فهرسٍ كان مسحاً للجداول الثلاثة بكتلها. والجزئيُّ
    // المُغطّي يجعله مسحَ فهرسٍ صغيرٍ مرتّبٍ بلا شجرةِ تجميعٍ مؤقّتة.
    for (final t in const ['records', 'prosthetics', 'debts'])
      'CREATE INDEX IF NOT EXISTS idx_${t}_jphone '
          "ON $t(json_extract(data, '\$.phone')) "
          "WHERE json_extract(data, '\$.phone') IS NOT NULL;",
  ]) {
    try {
      db.exec(ix);
    } catch (e) {
      w('م470 فهرسُ تعبير: $e');
    }
  }

  // ── 6.95) المرحلة 8 — فهارسُ المختبرات ───────────────────────────────
  //
  // شاشةُ المختبرات كانت تحمّل تاريخَ كلِّ مختبرٍ بمسحٍ كاملٍ لجدول التركيبات
  // (`labName` داخل الكتلة بلا فهرس) ولجدول السجلات (`debtId` بلا فهرس).
  //   • `idx_pros_jlabname`: فهرسُ **تعبيرٍ** على التعبير نفسِه حرفياً الذي
  //     تستعمله `labs_scoped.dart` — لا مصدرَ حقيقةٍ ثانياً (SQLite يبنيه من
  //     `data` ويُحدّثه آلياً ⇒ يستحيل أن يتقادم).
  //   • `idx_records_debtid`: عمودٌ حقيقيٌّ قائم (م66/phase2a) — دفعاتُ دَينٍ.
  // إضافةُ فهرسٍ لا تمسّ بياناً ولا رقماً ⇒ بلا مفتاح. وفشلُها (SQLite قديم)
  // غيرُ مُعطِّل: الاستعلاماتُ تعمل بمسحٍ أبطأ.
  for (final ix in const [
    'CREATE INDEX IF NOT EXISTS idx_pros_jlabname '
        "ON prosthetics(json_extract(data, '\$.labName'));",
    'CREATE INDEX IF NOT EXISTS idx_records_debtid ON records(debtId);',
  ]) {
    try {
      db.exec(ix);
    } catch (e) {
      w('م8 فهرس المختبرات: $e');
    }
  }

  // ── 7) Phase 4.2: FTS5 patient-name index + triggers + one-time populate ─
  try {
    for (final stmt in ftsStatements()) {
      db.exec(stmt);
    }
    if (!db.flagExists(MigrationFlags.phase42)) {
      db.exec('DELETE FROM patients_fts;');
      db.exec('''INSERT INTO patients_fts(rowid, pid, norm)
        SELECT rowid, id, ${arNormSql('name')} FROM patients WHERE name IS NOT NULL;''');
      db.setFlag(MigrationFlags.phase42);
    }
  } catch (e) {
    w('phase4.2 FTS build: $e');
  }

  // ── 7.05) م382 — إصلاحُ عمودِ الاسم المتخلّف (لِما انكسر قبل 2308) ────
  //
  //  🔴 **المصدرُ الموثوقُ هو حقلُ `name` في الحمولة** — لا العمود. ودليلُه
  //  من الكود نفسِه: `base_repository` و`pull.dart` كلاهما يشتقّ العمودَ
  //  **من الحمولة** (ولمرّةٍ واحدةٍ فقط). فالحمولةُ هي ما يكتبه التطبيقُ
  //  وما يعرضه لكلِّ شاشة؛ والعمودُ **مشتقٌّ منها** ومتخلّفٌ عنها.
  //
  //  ⚠️ ولا يُمسّ صفٌّ **بلا حمولةِ اسمٍ** ولا صفٌّ متطابقٌ سلفاً — فالشرطُ
  //  ضيّقٌ: حمولةٌ غيرُ فارغةٍ **وتخالف** العمودَ.
  //
  //  🔴 **وصفرُ مسٍّ لأيِّ مبلغ**: تحديثُ عمودِ بحثٍ نصّيٍّ لا حسابيّ.
  try {
    if (!db.flagExists(MigrationFlags.phase382)) {
      for (final tbl in const [
        'records',
        'prosthetics',
        'debts',
        'appointments',
        'xrays',
        'queue_patients',
      ]) {
        try {
          db.exec("""UPDATE $tbl
             SET patient_name = TRIM(json_extract(data,'\$.name'))
             WHERE data IS NOT NULL
               AND TRIM(COALESCE(json_extract(data,'\$.name'),'')) <> ''
               AND TRIM(COALESCE(patient_name,''))
                   <> TRIM(json_extract(data,'\$.name'));""");
        } catch (e) {
          w('phase382 $tbl: $e');
        }
      }
      db.setFlag(MigrationFlags.phase382);
    }
  } catch (e) {
    w('phase382 repair: $e');
  }

  // ── 7.1) م306/ي-5: فهرسُ **الثلاثيات** لبحثِ المقاطع ──────────────────
  //
  // نظيرُ 7 حرفاً بحرف، بمُقطِّعٍ آخر. انظر [patientsTrigramStatements]
  // للسبب المقيس (م305: `unicode61` يفقد **كلَّ** مطابقاتِ وسطِ الكلمة).
  //
  // ⚠️ **يفشل بسلام**: `trigram` يلزمه SQLite ≥ 3.34 (ومحرّكُنا 3.49.1 —
  // فُحص). وعلى محرّكٍ أقدمَ يُبتلع الخطأُ فيبقى البحثُ على مسارِه الحالي
  // بلا نقصان — فالقارئُ الجديدُ **مطفأٌ بمفتاحه** أصلاً.
  try {
    for (final stmt in patientsTrigramStatements()) {
      db.exec(stmt);
    }
    if (!db.flagExists(MigrationFlags.phase43)) {
      db.exec('DELETE FROM patients_tri;');
      db.exec('''INSERT INTO patients_tri(rowid, pid, norm)
        SELECT rowid, id, ${arNormSql('name')} FROM patients WHERE name IS NOT NULL;''');
      db.setFlag(MigrationFlags.phase43);
    }
  } catch (e) {
    w('م306 phase4.3 trigram build: $e');
  }

  // ── 8) S2-B — جدولُ نشاط المرضى (patient_activity) ───────────────────
  //
  // الجدولُ والفهارسُ والمشغِّلاتُ تُنشأ في كلِّ إقلاع (IF NOT EXISTS)؛
  // والبناءُ الأوّلُ من الصفر مرّةً واحدةً خلف علمٍ — وما يلي ذلك تصونه
  // المشغِّلاتُ تزايدياً. انظر patient_activity_sql.dart.
  try {
    // جدولُ التحكّم قبل المشغِّلات (تقرأ علمَ التوقيف في WHEN).
    for (final stmt in moneySnapshotCtlStatements()) {
      db.exec(stmt);
    }
    for (final stmt in patientActivityDdl) {
      db.exec(stmt);
    }
    for (final stmt in patientActivityTriggers()) {
      db.exec(stmt);
    }
    // FX2 — قاعدةٌ كبيرةٌ ⇒ لا بناءَ متزامناً في الإقلاع (يؤخّر الشاشة):
    // القراءةُ تعمل بالمسح القديم حتى يبنيَ التطبيقُ الجدولَ بعد أول إطار
    // (`PatientsRepository.ensurePatientActivityBuilt`). المحفّزاتُ جاريةٌ
    // لكنّ DELETE+INSERT في بناءٍ واحدٍ يمسح ما تراكم فلا ازدواج.
    final big = db.countUpTo('records', 5001) +
            db.countUpTo('prosthetics', 5001) +
            db.countUpTo('debts', 5001) >
        5000;
    if (!db.flagExists(patientActivityFlag) && !big) {
      db.exec('BEGIN;');
      try {
        for (final stmt in rebuildSql()) {
          db.exec(stmt);
        }
        db.exec('COMMIT;');
      } catch (_) {
        db.exec('ROLLBACK;');
        rethrow;
      }
      db.setFlag(patientActivityFlag);
    }
  } catch (e) {
    w('S2-B patient_activity: $e');
  }

  // ── 7.2) S4 — لقطاتُ المال الشهرية (جدولٌ محليٌّ + محفّزاتُ إبطال) ────
  //
  // بعد كلِّ الهجرات (المحفّزاتُ تشير إلى أعمدةٍ ساخنةٍ أُضيفت أعلاه).
  // محليةٌ فقط: لا تدخل `syncTables` ولا الدفع. فشلُها غيرُ مُعطِّل: بلا جدولٍ
  // لا لقطات ⇒ المسارُ الحيُّ الكاملُ كالسابق.
  // كلُّ جملةٍ في try خاصٍّ بها: فشلُ واحدةٍ لا يُسقط الباقي؛ وreadValid يرفض
  // اللقطاتِ ما لم تكن كلُّ المحفّزات موجودة.
  for (final stmt in moneySnapshotStatements()) {
    try {
      db.exec(stmt);
    } catch (e) {
      w('S4 money snapshots: $e');
    }
  }

  return (syncColsPromoted: syncColsPromoted);
}
