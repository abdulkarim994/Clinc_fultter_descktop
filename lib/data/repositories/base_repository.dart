/// ============================================================================
///  Base Repository — literal Dart port of repositories/base.repository.js
/// ============================================================================
///
///  The JS original routed between two backends (native SQLite / IndexedDB).
///  The Flutter build has exactly ONE backend (SQLite via LocalDb), so every
///  `isUsingSQLite()` branch collapses to the native path — the IDB fallbacks
///  are intentionally gone, not forgotten.
///
///  Account isolation, tombstone semantics, dirty/HLC stamping and keyset
///  pagination are preserved 1:1.
library;

import 'intent_row_merge.dart';
import '../db/local_db.dart';
import '../db/active_patient_cache.dart';
import '../sync/merge/merge_engine.dart' show deepEqual;
import '../license/clinic_access.dart';
import '../sync/merge/row_fmeta.dart' show stampRowFields;

/// Keyset pagination cursor — `{value, id}` of the last row of the previous
/// page (exclusive).
typedef PageCursor = ({Object? value, String id});

class PageResult {
  const PageResult({
    required this.items,
    required this.nextCursor,
    required this.hasMore,
  });

  final List<Row> items;
  final PageCursor? nextCursor;
  final bool hasMore;
}

final _identRe = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_]*$');

/// م216 — الحدُّ الأعلى (حصراً) لشهرٍ بصيغة `YYYY-MM`: أولُ يومٍ من الشهر
/// التالي. يحوّل `date LIKE 'YYYY-MM%'` إلى نطاقٍ **يستعمل الفهرس**:
/// `date >= 'YYYY-MM-01' AND date < الحدّ`.
///
/// لماذا: `LIKE` بنمطٍ متغيّرٍ يُبطل فهرسَ `idx_*_date` في SQLite فتُمسح
/// الجداولُ كاملةً في كل تقريرٍ شهري (تدقيقُ م214). والمقارنةُ النصّية على
/// `YYYY-MM-DD` مطابقةٌ للترتيب الزمني حرفياً — فالنتائجُ لا تتغير.
///
/// وأيُّ صيغةٍ غيرِ متوقّعة تعيد `null` فيسقط المستدعي إلى `LIKE` القديم:
/// لا سلوكَ يتغير عند مدخلٍ شاذّ.
String? monthUpperBound(String month) {
  if (month.length != 7 || month[4] != '-') return null;
  final y = int.tryParse(month.substring(0, 4));
  final m = int.tryParse(month.substring(5, 7));
  if (y == null || m == null || m < 1 || m > 12) return null;
  final ny = m == 12 ? y + 1 : y;
  final nm = m == 12 ? 1 : m + 1;
  return '${ny.toString().padLeft(4, '0')}-'
      '${nm.toString().padLeft(2, '0')}-01';
}

class BaseRepository {
  BaseRepository(this.db, this.tableName, this.knownColumns);

  final LocalDb db;

  /// SQLite table name.
  final String tableName;

  /// Columns that exist in the SQLite schema (everything else is serialized
  /// into the `data` blob by prepareForStorage).
  final List<String> knownColumns;

  /// م65 — مرادفات الحقول: الاسم بصيغة camelCase ⇒ العمود الحقيقي.
  ///
  /// العلة التي يعالجها: مسارات المال في الديون تكتب `paidAmount` و
  /// `totalAmount`/`total` (وهي أسماء **ليست أعمدة**)، فيوجّهها
  /// `prepareForStorage` إلى كتلة `data` بينما يبقى العمودان الحقيقيان
  /// `paid_amount` و`total_amount` على قيمتهما الأولى إلى الأبد. النتيجة
  /// أن العمود يقول 200 والكتلة تقول 500 — و**الحمولة المدفوعة تحمل
  /// القيمتين المتناقضتين معاً** فتسافران إلى كل الأجهزة، وأي تقرير SQL
  /// يقرأ العمود يكون مخطئاً بكامل تاريخ الدفعات.
  ///
  /// الحل هنا لا في مواضع الاستدعاء: أي كتابة لاسم مرادف تُسقَط أيضاً على
  /// عمودها الحقيقي قبل التقسيم، فتبقى الصيغتان متطابقتين دائماً مهما كان
  /// المصدر (تطبيق Flutter أو صفوف Vue القديمة).
  /// الترتيب مقصود: `total` قبل `totalAmount` كي يفوز الاسم الأدق عند
  /// حضورهما معاً (وهما متساويان في كل مسارات الكتابة أصلاً).
  static const Map<String, String> _columnAliases = {
    'paidAmount': 'paid_amount',
    'total': 'total_amount',
    'totalAmount': 'total_amount',
  };

  /// يُسقط المرادفات على أعمدتها الحقيقية.
  ///
  /// **المرادف يفوز عند حضوره**، لا العمود. السبب أن `getById` يعيد رؤية
  /// مدموجة تحوي العمود دائماً، فلو قدّمنا العمود لما سرى المرادف أبداً —
  /// وهو بالضبط ما يجعل العمود يتجمّد اليوم. ومنطق الأعمال في هذا المشروع
  /// يعدّل صيغة camelCase (`debt['paidAmount'] = ... + amount`)، فهي
  /// القيمة الطازجة والعمود هو الأثر القديم.
  ///
  /// الصفوف التي تكتب العمود وحده (صفوف الخادم مثلاً) لا تحمل المرادف
  /// فلا يمسّها هذا الإسقاط.
  Row applyColumnAliases(Row record) {
    Map<String, Object?>? out;
    for (final e in _columnAliases.entries) {
      if (!record.containsKey(e.key)) continue;
      if (!knownColumns.contains(e.value)) continue;
      final v = record[e.key];
      if (v == null) continue; // لا نمسح عموداً بقيمة غائبة
      (out ??= Map<String, Object?>.from(record))[e.value] = v;
    }
    return out ?? record;
  }

  /// Stamp the owner uid onto a record for storage (never overwrites a set,
  /// foreign owner — mirror of `_withOwner`).
  Row withOwner(Row record) {
    final owner = db.getOwnerUid();
    if (owner == null) return record;
    final existing = record['owner_uid'];
    if (existing != null && existing != '' && existing != owner) {
      return record; // foreign row, leave as-is
    }
    return {...record, 'owner_uid': owner};
  }

  /// Get all non-deleted records.
  List<Row> getAll() {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM $tableName WHERE _deleted = 0${oc.sql} ORDER BY rowid',
      oc.params,
    );
    // م266/د — الخرائطُ طازجةٌ من `query` ولم يرَها أحد، فالنسخةُ الثانية
    // هدرٌ محض: 475 مث من أصل 1,357 عند 100 ألف صف.
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// م279/ي-1 — صفوفُ **شهرٍ واحدٍ** بالفهرس، بدل سحبِ الجدول كاملاً.
  ///
  /// 🔴 **لماذا هذا مكافئٌ رياضياً لتصفيةِ الشهر في Dart**: كلُّ مرشّحاتِ
  /// الشهر المالية (`getMonthRecs` · `getMonthPros` · `getMonthRegDebtPays` ·
  /// `getMonthPdPays`) وشريحةُ الخزينة تبدأ كلُّها بالشرط نفسِه —
  /// `'${r['date']}'.startsWith(month)` — على **`date` وحدَه**. فما يُستبعد
  /// هنا لا يمكن أن يدخل أيَّ مجموعٍ هناك.
  ///
  /// ⚠️ **وعمداً على `date` لا `incomeDate`**: دفترُ اليوم يحتسب بيوم وصول
  /// المال (م101)، أمّا الأرباحُ والخزينةُ والأرشيفُ فتحتسب بـ`date`. فهذه
  /// الدالّةُ لمساراتِ الشهر وحدَها، **ولا تُستعمل لدفتر اليوم** وإلا
  /// اختفى مبلغٌ وصل في شهرٍ وسُجّل في آخر.
  ///
  /// و[month] بصيغة `YYYY-MM`. والمدى **نصفُ مفتوح** (`>= الشهر` و`< التالي`)
  /// ليستعمل الفهرسَ بحثاً لا مسحاً — و`LIKE 'شهر%'` قد تسقط إلى مسحٍ كامل.
  List<Row> getForMonth(String month) => getForRange(month, _nextMonth(month));

  /// م281/ي-1 — الأساسُ العامّ: صفوفُ **مدىً نصفِ مفتوح** `[from, toExcl)`.
  ///
  /// و[getForMonth] غلافٌ عليه. والمدى نصفُ المفتوح مقصود: يجعل الحدَّ
  /// الأعلى **بدايةَ** الفترة التالية، فلا يلزم معرفةُ آخر يومٍ في الشهر
  /// (28/29/30/31) ولا يتسرّب صفٌّ من الشهر التالي.
  ///
  /// وشاشةُ الأرباح تحتاج **سنتين** (المختارة والسابقة للمقارنة السنوية)،
  /// فتُقرأان بمدىً واحدٍ لا باستعلامين.
  List<Row> getForRange(String from, String toExcl) {
    // مدىً مقلوبٌ أو فاسد ⇒ لا شيء. **أأمنُ من سحبِ الجدول كلِّه** عند
    // مُدخلٍ غيرِ متوقّع.
    if (from.isEmpty || toExcl.isEmpty || from.compareTo(toExcl) >= 0) {
      return const [];
    }
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM $tableName '
      'WHERE date >= ? AND date < ? AND _deleted = 0${oc.sql}',
      [from, toExcl, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// م294/ي-8 — صفوفٌ بمعرّفاتٍ معروفةٍ سلفاً، **باستعلامٍ واحدٍ لا بحثةً
  /// لكلِّ معرّف**.
  ///
  /// ## القياسُ الذي أوجبها
  ///
  /// شاشةُ سجلِّ التحاليل تحلّ هويةَ كلِّ صفٍّ بالمشي على الروابط، وآباؤها
  /// **مجموعةٌ محدودةٌ معروفةٌ قبل البناء** (قيمُ `analysisOf` المميّزة).
  /// وقياسُ م294 على 1,675 أباً:
  ///
  /// | الطريق | الزمن |
  /// |---|---|
  /// | ثلاثُ قراءاتٍ كاملةٍ + فهرسٌ عالميّ (اليوم) | 197.2 مث |
  /// | بحثةٌ بالمفتاح لكلِّ صفٍّ (1,853 بحثة) | 187.2 مث — **لا مكسب** |
  /// | **استعلامٌ واحدٌ مجمَّع** | **34.0 مث ⇒ ×5.8** |
  ///
  /// 🔴 **والدرسُ**: «الكسلُ» وحدَه لم يكسب شيئاً لأنّ الجدولَ يبني كلَّ
  /// صفوفه (حلقةُ `for` لا `ListView.builder`)، فألفُ بحثةٍ بالمفتاح ≈
  /// قراءةُ الجدول. المكسبُ في **عددِ الاستعلامات** لا في تأجيلها.
  ///
  /// ⚠️ **والتجزئةُ إلزاميةٌ لا تحسينية**: حدُّ متغيّرات SQLite الافتراضيُّ
  /// 999 (`SQLITE_MAX_VARIABLE_NUMBER`)، فقائمةُ ألفِ معرّفٍ **تُفشل
  /// الاستعلامَ بخطأِ تحضيرٍ** — لا ببطء. فيُقسَّم إلى دفعاتٍ من 500.
  ///
  /// وترتيبُ الناتج غيرُ مضمونٍ (كأيِّ `IN`) — فلا يُعتمد عليه، والمستدعي
  /// يفهرسُه بالمعرّف.
  List<Row> getByIds(Iterable<String> ids) {
    final want = {
      for (final id in ids)
        if (id.isNotEmpty && id != 'null') id,
    }.toList();
    if (want.isEmpty) return const [];
    final oc = db.ownerClause();
    final out = <Row>[];
    const chunk = 500;
    for (var i = 0; i < want.length; i += chunk) {
      final slice = want.sublist(
        i,
        i + chunk > want.length ? want.length : i + chunk,
      );
      final marks = List.filled(slice.length, '?').join(',');
      final rows = db.query(
        'SELECT * FROM $tableName '
        'WHERE id IN ($marks) AND _deleted = 0${oc.sql}',
        [...slice, ...oc.params],
      );
      for (final r in rows) {
        out.add(parseRowDataInPlace(r));
      }
    }
    return out;
  }

  /// م291/ي-8 — الصفوفُ التي يحمل فيها **علمٌ في الكتلة** قيمةً، مرشَّحةً
  /// في القاعدة لا في Dart.
  ///
  /// ## لماذا
  ///
  /// بلاغُ المالك (2026-08-31): «السجلاتُ والتحاليلُ عندما أفتحهم فيها
  /// بطء». وسجلُّ التحاليل يقرأ **كلَّ** السجلات ثم يُرشّح في Dart. وعلى
  /// قاعدةِ المالك المقيسة: **1,010 صفَّ تحليلٍ من 8,693** = 11.6% — أي
  /// تُقرأ وتُفكُّ كتلةُ JSON لثمانيةِ أضعافِ ما يُعرض.
  ///
  /// ⚠️ **والترشيحُ على الوجود (`IS NOT NULL`) لا على القيمة (`= 1`)**:
  /// القيمةُ في الكتلة قد تكون `true` منطقيةً أو `1` رقماً أو `"true"`
  /// نصّاً — والكودُ يحكم عليها بـ`jsTruthy`. فـ`= 1` **يفقد صفوفاً** بحسب
  /// كيف كُتب الصف، ولا يُكشف ذلك إلا على بياناتٍ مختلطةِ العمر. فيُرشَّح
  /// على الوجود هنا، **ويبقى الحكمُ المنطقيُّ لـ`jsTruthy` في Dart حرفياً**
  /// — فالترشيحُ يُضيّق القراءةَ ولا يُصدر حكماً.
  ///
  /// 🔴 ولا تُبنى جملةُ SQL من نصٍّ يأتي من مُدخلٍ: [jsonFlag] اسمُ حقلٍ
  /// ثابتٌ في الكود، ويُتحقَّق من شكله هنا فلا يتسرّب شيءٌ إلى الاستعلام.
  List<Row> getWhereJsonFlagPresent(String jsonFlag) {
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(jsonFlag)) {
      throw ArgumentError('اسمُ حقلٍ غيرُ مقبول: «$jsonFlag»');
    }
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM $tableName '
      "WHERE _deleted = 0 AND json_extract(data, '\$.$jsonFlag') IS NOT NULL"
      '${oc.sql}',
      oc.params,
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// م302 — الصفوفُ التي **حقلٌ في كتلتها** يساوي إحدى قيمٍ معطاة.
  ///
  /// نظيرُ [getByIds] لمفتاحٍ داخلَ الكتلة (`prostheticId` مثلاً — ولا عمودَ
  /// له في `debts`). ويخدمُه فهرسُ التعبير المضافُ في م302/6.7.
  ///
  /// ⚠️ نفسُ حدِّ متغيّراتِ SQLite (999) ⇒ التجزئةُ إلزاميةٌ لا تحسينية.
  ///
  /// 🔴 والصفُّ يُرجَع **بكتلته كاملةً** — لا إسقاطَ عمودٍ ولا اسمَ مستعار.
  /// فالعقدان اللذان أسقطا ي-2 (م283: `installments as List?` تصير `null`
  /// صامتاً · و`containsKey` ينقلب بالأسماء المستعارة) **لا يُلامسان هنا**:
  /// هذا تضييقُ **صفوفٍ** لا تضييقُ **أعمدة**.
  List<Row> getByJsonFieldIn(String jsonField, Iterable<String> values) {
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(jsonField)) {
      throw ArgumentError('اسمُ حقلٍ غيرُ مقبول: «$jsonField»');
    }
    final want = {
      for (final v in values)
        if (v.isNotEmpty && v != 'null') v,
    }.toList();
    if (want.isEmpty) return const [];
    final oc = db.ownerClause();
    final out = <Row>[];
    const chunk = 500;
    for (var i = 0; i < want.length; i += chunk) {
      final slice = want.sublist(
        i,
        i + chunk > want.length ? want.length : i + chunk,
      );
      final marks = List.filled(slice.length, '?').join(',');
      final rows = db.query(
        'SELECT * FROM $tableName WHERE _deleted = 0 '
        "AND json_extract(data, '\$.$jsonField') IN ($marks)${oc.sql}",
        [...slice, ...oc.params],
      );
      for (final r in rows) {
        out.add(parseRowDataInPlace(r));
      }
    }
    return out;
  }

  /// م303 — صفوفٌ بمعرّفاتٍ معروفةٍ، **مرتَّبةً بترتيبِ الجدول نفسِه**.
  ///
  /// ## 🔴 العلّةُ التي أوجبتها — وكشفها اختبارٌ لا قراءة
  ///
  /// [getByIds] و[getByJsonFieldIn] ترجعان بترتيبٍ **غيرِ مضمون** (كأيِّ
  /// `IN`، وأشدُّ عند التجزئة). وكتبتُ أوّلاً قراءةً مقصورةً لدفتر اليوم
  /// بهما، فجاء **العددُ نفسُه (874 صفّاً) والترتيبُ مختلفٌ عند الصفِّ
  /// الرابع** — لأن `todayLedgerRows` يفرز بـ`createdAt` **وفكُّ التعادلِ
  /// بترتيبِ الإدخال**. أي: لا رقمَ يتغيّر، **وترتيبُ سطورِ دفترِ المالك
  /// يتغيّر** — تغييرٌ مرئيٌّ لم يطلبه.
  ///
  /// وأثرٌ ثانٍ أخفى: `home_logic` يبني `debtByPros` و`debtByRecord`
  /// بالإسنادِ المباشر (**الأخيرُ يفوز**)، وخريطتا `treasury_logic` تأخذان
  /// **أوّلَ** مطابقٍ (`break`). فترتيبُ الديون يحدّد **أيَّ صفٍّ يُختار**
  /// عند تكرارِ `prostheticId` — وذاك بيانٌ شاذٌّ ممكنٌ لا مستحيل.
  ///
  /// ## والحلُّ: مرحلتان — كشفٌ نحيفٌ ثم إحضارٌ بالترتيب
  ///
  ///   ١) كشفٌ بلا كتلة: `SELECT rowid, id` للمعرّفات (رخيصٌ — لا `data`).
  ///   ٢) ترتيبُ المعرّفات بـ`rowid` ثم إحضارُ الصفوف دفعاتٍ **مرتَّبةً**.
  ///
  /// فالتسلسلُ الناتجُ **مطابقٌ لترتيبِ المسحِ الكامل** (وهو ترتيبُ `rowid`)،
  /// لأن الدفعاتَ نفسَها مبنيّةٌ على ترتيبِ `rowid`.
  ///
  /// 🔴 و`rowid` **لا يدخل الصفَّ المُرجَع**: يُقرأ في المرحلة الأولى وحدَها،
  /// فلا مفتاحَ زائدٌ يظهر ولا تتغيّر مقارنةُ «مفتاحاً بمفتاح».
  List<Row> getByIdsInTableOrder(Iterable<String> ids) {
    final want = {
      for (final id in ids)
        if (id.isNotEmpty && id != 'null') id,
    }.toList();
    if (want.isEmpty) return const [];
    final oc = db.ownerClause();
    const chunk = 500;

    // ── ١) كشفٌ نحيفٌ: المعرّفُ ورقمُ صفِّه، بلا كتلةِ JSON ──────────────
    final rowidOf = <String, int>{};
    for (var i = 0; i < want.length; i += chunk) {
      final slice = want.sublist(
        i,
        i + chunk > want.length ? want.length : i + chunk,
      );
      final marks = List.filled(slice.length, '?').join(',');
      for (final r in db.query(
        'SELECT rowid AS rid, id FROM $tableName '
        'WHERE id IN ($marks) AND _deleted = 0${oc.sql}',
        [...slice, ...oc.params],
      )) {
        final id = '${r['id']}';
        final rid = r['rid'];
        if (rid is int) rowidOf[id] = rid;
      }
    }
    if (rowidOf.isEmpty) return const [];

    // ── ٢) إحضارٌ بترتيبِ الجدول: الدفعاتُ نفسُها مرتَّبةٌ بـrowid ────────
    final ordered = rowidOf.keys.toList()
      ..sort((a, b) => rowidOf[a]!.compareTo(rowidOf[b]!));
    final out = <Row>[];
    for (var i = 0; i < ordered.length; i += chunk) {
      final slice = ordered.sublist(
        i,
        i + chunk > ordered.length ? ordered.length : i + chunk,
      );
      final marks = List.filled(slice.length, '?').join(',');
      final rows = db.query(
        'SELECT * FROM $tableName '
        'WHERE id IN ($marks) AND _deleted = 0${oc.sql} ORDER BY rowid',
        [...slice, ...oc.params],
      );
      for (final r in rows) {
        out.add(parseRowDataInPlace(r));
      }
    }
    return out;
  }

  /// م310/ي-8 — صفوفُ **أسماءِ مرضىً بعينهم**، عبر عياداتهم كلِّها.
  ///
  /// ## 🔴 ولماذا بلا مرشِّحِ عيادةٍ عمداً
  ///
  /// `IdentityIndex` يحلّ هاتفَ الصفِّ **بالمشي على الروابط** (`debtId` ·
  /// `analysisOf` …)، وقد يقع الصفُّ الأصلُ في **عيادةٍ أخرى**. فترشيحُ
  /// الجلبِ بالعيادةِ قد يقطع سلسلةَ الوراثة فيُحلَّ هاتفٌ مختلف.
  ///
  /// ⚠️ **وتصحيحُ ما كتبتُه أوّلاً**: قلتُ إنّ قرارَ الانقسام (م90) نفسَه
  /// يُتَّخذ من صفوفِ المريضِ **عبر عياداته** — وذاك خطأ: `groupPhones`
  /// مفتاحُه `clinicScopedKey(اسم، عيادة)` ⇒ **القرارُ لكلِّ عيادةٍ على
  /// حدة**. وشاهدي السالبُ لم يسقط، فصُحِّح النصُّ بدل تجميله (م310).
  ///
  /// ⇒ فالمعيارُ **الاسمُ لا العيادة** احتياطاً لسلسلةِ الوراثة، والترشيحُ
  /// بالعيادةِ يبقى حيث هو اليوم: في `clinicPatients` بعد البناء.
  ///
  /// و**الاسمُ من الكتلة** (`$.name`) لا من العمود: `buildPatientMap` يجمع
  /// بـ`r['name']`، و`records` عمودُه `patient_name` وقد يختلف. فالمصدرُ
  /// واحدٌ في القراءةِ والتجميع.
  List<Row> getByBlobNames(Iterable<String> names, {String? column}) {
    final want = {
      for (final n in names)
        if (n.trim().isNotEmpty) n.trim(),
    }.toList();
    if (want.isEmpty) return const [];
    final oc = db.ownerClause();
    final expr = column ?? "json_extract(data, '\$.name')";
    final out = <Row>[];
    const chunk = 500;
    for (var i = 0; i < want.length; i += chunk) {
      final slice = want.sublist(
        i,
        i + chunk > want.length ? want.length : i + chunk,
      );
      final marks = List.filled(slice.length, '?').join(',');
      final rows = db.query(
        'SELECT * FROM $tableName WHERE _deleted = 0 '
        'AND $expr IN ($marks)${oc.sql} ORDER BY rowid',
        [...slice, ...oc.params],
      );
      for (final r in rows) {
        out.add(parseRowDataInPlace(r));
      }
    }
    return out;
  }

  /// م303 — صفوفُ **تاريخٍ واحدٍ بعينه** (`date = ?`)، بالفهرس.
  ///
  /// تختلف عن [getForIncomeDay] عن قصد: تلك بيومِ **احتسابِ المال** (م101)
  /// لمساراتِ الدخل، وهذه بتاريخِ **الصفِّ** لما يُفهرَس بالتاريخ نفسِه
  /// (مفتاحُ `byPatDay` في فهرسِ التحاليل: `الاسم|r['date']`).
  List<Row> getForDateExact(String day) {
    if (day.isEmpty) return const [];
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM $tableName WHERE _deleted = 0 AND date = ?${oc.sql} '
      'ORDER BY rowid',
      [day, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// م303 — **معرّفاتُ** الصفوف التي حقلٌ في كتلتها يساوي إحدى قيمٍ معطاة.
  ///
  /// نظيرُ [getByJsonFieldIn] بلا كتلةِ `data` إطلاقاً: يُستعمل لـ**كشفِ**
  /// المعرّفات قبل إحضارها بـ[getByIdsInTableOrder]. وبدونه يُحضَر الصفُّ
  /// مرّتين — مرّةً ليُعرف معرّفُه ومرّةً بالترتيب.
  Set<String> getIdsByJsonFieldIn(String jsonField, Iterable<String> values) {
    if (!_identRe.hasMatch(jsonField)) {
      throw ArgumentError('اسمُ حقلٍ غيرُ مقبول: «$jsonField»');
    }
    final want = {
      for (final v in values)
        if (v.isNotEmpty && v != 'null') v,
    }.toList();
    if (want.isEmpty) return const {};
    final oc = db.ownerClause();
    final out = <String>{};
    const chunk = 500;
    for (var i = 0; i < want.length; i += chunk) {
      final slice = want.sublist(
        i,
        i + chunk > want.length ? want.length : i + chunk,
      );
      final marks = List.filled(slice.length, '?').join(',');
      for (final r in db.query(
        'SELECT id FROM $tableName WHERE _deleted = 0 '
        "AND json_extract(data, '\$.$jsonField') IN ($marks)${oc.sql}",
        [...slice, ...oc.params],
      )) {
        out.add('${r['id']}');
      }
    }
    return out;
  }

  /// م303 — صفوفُ **يومٍ واحدٍ** بيومِ احتسابِ المال، لا بتاريخِ الصفِّ وحدَه.
  ///
  /// ## 🔴 الفخُّ الذي تتجنّبه هذه الدالّةُ
  ///
  /// م101: يومُ الاحتساب `incomeDate` إن وُجد وإلا `date`. ولذلك حذّر م279
  /// نصّاً من استعمالِ [getForMonth] لدفتر اليوم: «وإلا اختفى مبلغٌ وصل في
  /// شهرٍ وسُجّل في آخر».
  ///
  /// فالشرطُ هنا **`date = اليوم` أو `incomeDate = اليوم`** — و**مجموعةٌ
  /// أوسعُ** من `effDay == اليوم` لا أضيقُ: صفٌّ تاريخُه اليومَ وقبضُه في
  /// يومٍ آخر **يُقرأ** ثم **يستبعده Dart** بمنطقِه الأصليِّ حرفياً.
  ///
  /// ⇒ **SQL يُضيّق، وDart يحكم** — نفسُ مبدأ م291. فلا حكمَ ينتقل إلى
  /// الاستعلام، ولا صفَّ لازمٌ يسقط، ولا تُمسّ القيمةُ الحارسةُ
  /// `kNoIncomeDay` (لا تطابق يوماً فلا تُقرأ ولا تُحسب — كما كانت).
  ///
  /// و`ORDER BY rowid` **شرطُ تكافؤٍ لا زينة**: `todayLedgerRows` يفكُّ
  /// تعادلَ `createdAt` بترتيبِ الإدخال (انظر [getByIdsInTableOrder]).
  List<Row> getForIncomeDay(String day) {
    if (day.isEmpty) return const [];
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM $tableName WHERE _deleted = 0 '
      "AND (date = ? OR json_extract(data, '\$.incomeDate') = ?)"
      '${oc.sql} ORDER BY rowid',
      [day, day, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// م302 — الصفوفُ التي **تاريخُها في الكتلة** يقع في المدى نصفِ المفتوح.
  ///
  /// لجداولَ بلا عمودِ تاريخ (`debts`). ويخدمُه `idx_debts_data_date`
  /// **الموجودُ منذ م225** — نفسُ التعبيرِ حرفياً، فلا فهرسَ جديدٌ يُضاف.
  /// والمدى نصفُ المفتوح `[from, toExcl)` **مقصودٌ** كنظيرِه في م279:
  /// يجعل الحدَّ الأعلى بادئةَ شهرٍ فلا يحتاج آخرَ يومٍ ولا كبيسةً.
  List<Row> getByJsonDateRange(String from, String toExcl) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM $tableName WHERE _deleted = 0 '
      "AND json_extract(data, '\$.date') >= ? "
      "AND json_extract(data, '\$.date') < ?${oc.sql}",
      [from, toExcl, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  static final _yearRe = RegExp(r'^\d{4}$');

  /// السنواتُ التي فيها بياناتٌ فعلاً — `DISTINCT` في القاعدة بدل مسحِ
  /// كلِّ الصفوف في Dart لبناء مجموعةِ سنوات.
  List<String> distinctYears() {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT DISTINCT substr(date, 1, 4) y FROM $tableName '
      "WHERE _deleted = 0 AND date IS NOT NULL AND date <> ''${oc.sql} "
      'ORDER BY y',
      oc.params,
    );
    return [
      for (final r in rows)
        if ('${r['y'] ?? ''}'.length == 4) '${r['y']}',
    ];
  }

  /// Distinct valid 4-digit years extracted from `data.$field` (e.g. `debts`
  /// whose table has no top-level `date` column, or `records.incomeDate`).
  List<String> distinctJsonYears([String field = 'date']) {
    if (!_identRe.hasMatch(field)) {
      throw ArgumentError.value(field, 'field', 'Invalid JSON field');
    }
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT DISTINCT substr(json_extract(data, ?), 1, 4) y '
      'FROM $tableName WHERE _deleted = 0 AND json_valid(data) '
      "AND length(json_extract(data, ?)) >= 4${oc.sql} "
      'ORDER BY y',
      ['\$.$field', '\$.$field', ...oc.params],
    );
    return [
      for (final r in rows)
        if (_yearRe.hasMatch('${r['y'] ?? ''}')) '${r['y']}',
    ];
  }

  /// الشهرُ التالي بصيغة `YYYY-MM` — الحدُّ الأعلى غيرُ الشامل.
  static String _nextMonth(String month) {
    final y = int.tryParse(month.length >= 4 ? month.substring(0, 4) : '') ?? 0;
    final m = int.tryParse(month.length >= 7 ? month.substring(5, 7) : '') ?? 0;
    // شهرٌ غيرُ صالح ⇒ حدٌّ لا يطابق شيئاً. أأمنُ من مدىً مفتوحٍ يسحب الجدول.
    if (y == 0 || m < 1 || m > 12) return month;
    final ny = m == 12 ? y + 1 : y;
    final nm = m == 12 ? 1 : m + 1;
    return '${ny.toString().padLeft(4, '0')}-'
        '${nm.toString().padLeft(2, '0')}';
  }

  /// Get ALL records including soft-deleted tombstones (used by sync/backfill
  /// paths that must know about deleted rows to prevent resurrection).
  List<Row> getAllIncludingDeleted() {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM $tableName WHERE 1 = 1${oc.sql}',
      oc.params,
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Account-scoped ids of soft-deleted rows (tombstones) — the AUTHORITATIVE
  /// deletion signal for the read-path projection.
  List<String> getDeletedIds() {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT id FROM $tableName WHERE _deleted = 1${oc.sql}',
      oc.params,
    );
    return [
      for (final r in rows)
        if (r['id'] is String && (r['id'] as String).isNotEmpty)
          r['id'] as String,
    ];
  }

  /// Get a single live record by ID.
  Row? getById(String id) => parseRowData(db.getById(tableName, id));

  /// م410 — صفوف طفلٍ تحمل patient_id دقيقاً، بلا fallback اسمي.
  List<Row> getByExactPatientId(String patientId) {
    if (patientId.isEmpty) return const [];
    final oc = db.ownerClause();
    // م429 — 🔴 **طابِق الصيغتين** (بلاغ المالك: دفعتان على نفس الدين، ظهرت
    // إحداهما وغابت الأخرى). الجذر المقيس على الخادم: الدفعتان كُتبتا
    // بمعرّفَي هوية مختلفين — «إيمان امجيحيد» (صرف) و«n:ايمان امجيحيد»
    // (مطبَّع بـ normAr يحذف التشكيل). فالمطابقة الحرفية `patient_id = ?`
    // تقصي إحداهما. فنطابق المعرّفَ الدقيقَ **أو** الاسمَ الصرفَ المشتقَّ
    // منه (normAr يطيّب «n:X» و«X» للشخص نفسه) — فتظهر كل الصفوف مهما
    // كُتبت. بلا لمس البيانات المكتوبة: قراءةٌ أوسع لا كتابة.
    final rows = db.query(
      'SELECT * FROM $tableName WHERE (patient_id = ? OR patient_name = ?) '
      'AND _deleted = 0${oc.sql}',
      [patientId, _patientNameFromId(patientId), ...oc.params],
    );
    return [for (final row in rows) parseRowDataInPlace(row)];
  }

  /// م429 — الاسم الصرف من معرّف الهوية: «n:X»/«p:هاتف:X» ← X.
  /// يفكّ البادئة الهوياتية فيطابق الصف المكتوب بالاسم الصرف والمكتوب
  /// بالمعرّف المطبَّع معاً.
  static String _patientNameFromId(String patientId) {
    final t = patientId.trim();
    final i = t.lastIndexOf(':');
    return i >= 0 ? t.substring(i + 1) : t;
  }

  /// م410 — هل المفتاح محجوز صراحةً لمالك آخر في قاعدة الجهاز؟
  /// PK محلي عالمي، بينما ownerClause يخفي الصف الأجنبي؛ لذلك يجب منع
  /// ON CONFLICT من إعادة ختمه باسم الحساب الحالي.
  bool idBelongsToAnotherOwner(String id) {
    final owner = db.getOwnerUid();
    if (id.isEmpty || owner == null) return false;
    final row = db.queryFirst(
      'SELECT owner_uid FROM $tableName WHERE id = ? LIMIT 1',
      [id],
    );
    if (row == null) return false;
    final stored = '${row['owner_uid'] ?? ''}'.trim();
    return stored.isNotEmpty && stored != owner;
  }

  /// م410 — Get one account-scoped row even when it is a tombstone.
  /// Identity writers use this point lookup before reusing a derived ID; scanning
  /// all tombstones would make every rename cost grow with the whole registry.
  Row? getByIdIncludingDeleted(String id) {
    if (id.isEmpty) return null;
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM $tableName WHERE id = ?${oc.sql} LIMIT 1',
      [id, ...oc.params],
    );
    if (rows.isEmpty) return null;
    final raw = rows.single;
    final deleted = raw['_deleted'];
    final parsed = parseRowDataInPlace(raw);
    parsed['_deleted'] = deleted;
    return parsed;
  }

  /// Insert or update a single record.
  void upsert(Row record) {
    final id = record['id'];
    if (id == null || id == '') return;
    final stamped = withOwner(applyColumnAliases(record));
    final row = prepareForStorage(stamped, knownColumns);
    db.upsertRecord(tableName, row, knownColumns);
  }

  /// Partial update: merges updates into the existing record then upserts.
  ///
  /// ⚠ يمرّ عبر [upsert] الذي **لا يختم** `_dirty`/`_hlc`/`_origin` — أي أن
  /// التعديل لا يدخل طابور الدفع فلا يتزامن. مناسبٌ فقط للكتابة الصادرة من
  /// الخادم (تطبيع). للتعديل المحلي الذي يجب أن يتزامن استعمل [updateLocal].
  Row? update(String id, Row updates) {
    final existing = getById(id);
    if (existing == null) return null;
    final merged = {...existing, ...updates, 'id': id};
    upsert(merged);
    return merged;
  }

  /// م-إصلاح — تعديل جزئي **محلّي يتزامن**: يدمج [updates] فوق الصف القائم
  /// ويمرّ عبر [upsertLocal] مع تمرير `base: existing` — فيُختم `_dirty=1`
  /// و`_hlc` وتُدَقّ ساعات الحقول المتغيّرة، ويدخل التعديل طابور المزامنة،
  /// ويُحسم الدمج الحقلي الثلاثي فلا يمسح تعديلَ جهازٍ آخر على حقلٍ مختلف.
  /// (نظير [update] لكنه المسار الصحيح لأي تحرير من الواجهة.)
  Row? updateLocal(String id, Row updates) {
    final existing = getById(id);
    if (existing == null) return null;
    final merged = {...existing, ...updates, 'id': id};
    upsertLocal(merged, base: existing);
    return merged;
  }

  /// Bulk insert/update records (one transaction).
  void bulkUpsert(List<Row> records) {
    if (records.isEmpty) return;
    for (final r in records) {
      if (r['id'] != null && r['id'] != '') {
        // Bulk imports are still local writes. Keep the same membership
        // boundary as single-row upserts so offline clinic writes cannot
        // bypass the outbox guard through an import path.
        db.guardMemberWrite?.call(tableName, r);
      }
    }
    final rows = [
      for (final r in records)
        if (r['id'] != null && r['id'] != '')
          // م84 — `applyColumnAliases` كان مفقوداً هنا وحاضراً في `upsert`
          // المفرد. بدونه تهبط المفاتيح camelCase (‏totalAmount…) في مدونة
          // `data` وحدها بينما تبقى الأعمدة الحقيقية صفراً، فيقرأ أي SQL
          // على العمود قيمةً خاطئة. لا مسار شحن يجمّع الديون/السجلات اليوم،
          // لكن أول استيراد جماعي من كائنات المجال يُصيب — وهو عينُ صنف
          // العطل (isDebt) الذي أُصلح سابقاً. الاتّساق مع المفرد يسدّه.
          prepareForStorage(withOwner(applyColumnAliases(r)), knownColumns),
    ];
    db.bulkUpsert(tableName, rows, knownColumns);
  }

  /// Soft-delete a record: writes a tombstone (`_deleted = 1`) stamped
  /// `_dirty = 1` with a fresh HLC + device origin so the delta sync engine
  /// PROPAGATES the delete. The row is kept ("no hard delete" invariant).
  void delete(String id) {
    if (id.isEmpty) return;
    final existing = getById(id);
    db.guardMemberWrite?.call(tableName, {...?existing, '_deleted': 1});
    // م372 — الحسابُ كلُّه قراءةٌ فقط: الحذفُ كتابةٌ فيُصدّ. ويسري على
    // `settings` وعلى الصفوف التي لا عيادةَ لها — وهو ما لا يغطّيه حارسُ
    // العيادة أدناه.
    //
    // 🔴 **ويُستثنى صفٌّ لم يصله الخادمُ قط** (`server_seq` فارغ) بنفس منطق
    // م193: حذفُه محليٌّ خالصٌ لا يمسّ السحابةَ ولا يحتاج شاهدَ قبر، ومنعُه
    // يُعيد عقدةَ «صورٌ معلّقةٌ لا تُحذف ولا خروج» التي حسمها المالكُ صريحاً
    // (وشاهدُه على الخادم سيُرفض أصلاً فلا معنى لإبقائه). أي أنّ الاستثناءَ
    // هنا **ليس ثغرةً في وضع القراءة** بل تطهيرُ ما لم يُغادر الجهازَ يوماً.
    if (existing != null && subscriptionReadOnly(db)) {
      final seqRow = db.queryFirst(
        'SELECT server_seq FROM $tableName WHERE id = ?',
        [id],
      );
      final neverSynced = seqRow == null || seqRow['server_seq'] == null;
      if (!neverSynced) throw const SubscriptionReadOnlyException();
      db.execute('DELETE FROM $tableName WHERE id = ?', [id]);
      db.kickSync();
      return;
    }
    // م192/ب + م193 — عيادة قراءة-فقط: الحذف كتابةٌ يُصدّ هنا (منفذ
    // الكتابة الوحيد)… **إلا لصفٍّ لم يصله الخادم قط** (server_seq فارغ:
    // التُقط أوفلاين بتخبئةٍ باردة قبل وصول التخفيض). هذا يُطهَّر محلياً
    // تطهيراً حقيقياً بلا شاهد قبر — لا شيء على الخادم يخصّه، وشاهدُه
    // سيُرفض أصلاً — فتنحل عقدة «صور معلقة لا تُحذف ولا خروج» (قرار
    // المالك: لو حصل التقاطٌ أوفلاين تُحذف عادي). البيانات التاريخية
    // المتزامنة تبقى مصدودة.
    if (existing != null && tableName != 'settings') {
      final clinic = '${existing['clinic'] ?? existing['clinic_id'] ?? ''}'
          .trim();
      if (clinic.isNotEmpty && clinicAccessOf(db).isReadonly(clinic)) {
        final seqRow = db.queryFirst(
          'SELECT server_seq FROM $tableName WHERE id = ?',
          [id],
        );
        final neverSynced = seqRow == null || seqRow['server_seq'] == null;
        if (neverSynced) {
          db.execute('DELETE FROM $tableName WHERE id = ?', [id]);
          db.kickSync();
          return;
        }
        throw ClinicReadonlyException(clinic);
      }
    }
    if (existing != null) {
      final stamped = {
        ...existing,
        '_deleted': 1,
        '_dirty': 1,
        '_hlc': db.hlc.tick(db.deviceId),
        '_origin': db.deviceId,
        '_mod': DateTime.now().millisecondsSinceEpoch,
      };
      if (_tracksPatientActivity) {
        db.transaction(() {
          upsert(stamped);
          _recordPatientActivity(id);
          db.kickSync();
        });
      } else {
        upsert(stamped);
        db.kickSync();
      }
      return;
    }
    // v32 — «الحذف ينتشر دائماً»: الصف غير الموجود محلياً (لم يصل بعد
    // من المزامنة، أو محذوف سلفاً) كان يسقط إلى تحديث صامت بلا شاهد ولا
    // _dirty — فيضيع الحذف ويعود الصف حياً عند وصوله. الآن يُكتب شاهد
    // قبر قذر بساعة جديدة ينتشر لكل الأجهزة حتماً.
    final tomb = <String, Object?>{
      'id': id,
      '_deleted': 1,
      '_dirty': 1,
      '_hlc': db.hlc.tick(db.deviceId),
      '_origin': db.deviceId,
      '_mod': DateTime.now().millisecondsSinceEpoch,
    };
    upsert(tomb);
    db.kickSync();
  }

  /// Precise per-action local write: upsert a record stamped `_dirty = 1` with
  /// a fresh HLC + origin, then kick a sync. UI write paths use this;
  /// server-origin writes must keep using [upsert].
  /// v31 — كتابة محلية **مطابقة لنيّة المستخدم**: عند تمرير [base] (لقطة
  /// الصف التي بنت عليها الواجهة تعديلها) تُطبَّق الحقول التي تغيّرت فعلاً
  /// فقط فوق الصف المخزّن الآن. بدونها كانت الكتابة تُرسل الصف كاملاً
  /// بساعة جديدة، فأي حقل عدّله جهاز آخر ووصل بين القراءة والحفظ يعود
  /// لقيمته القديمة ⇒ «جهاز يمسح تعديل الآخر».
  void upsertLocal(Row record, {Row? base, bool activatePatient = true}) {
    final id = record['id'];
    if (id == null || id == '') return;
    db.guardMemberWrite?.call(tableName, record);
    // م372 — الحسابُ كلُّه قراءةٌ فقط (اشتراكٌ منتهٍ) ⇒ صدٌّ **قبل** حساب
    // العيادة. ولماذا لا يكفي حارسُ العيادة أدناه: هو يُعفي صفوفَ
    // `settings` ويُعفي كلَّ صفٍّ لا عيادةَ له — وقرارُ المالك أنّ
    // **الإعدادات كلَّها** بوضع القراءة أيضاً. فهذا هو المخنقُ الحقيقيّ.
    _guardSubscriptionWritable();
    // م192/ب — عيادة قراءة-فقط: يُصدّ الإنشاء والتعديل في منفذ الكتابة
    // الوحيد (لا إخفاء أزرار فحسب). تُفحص وجهة الكتابة الجديدة **وأيضاً**
    // الصف المخزَّن — فلا يُنقَل صفٌّ خارج عيادةٍ مقروءة ولا إليها.
    _guardClinicWritable(record);
    // قراءةُ الصفِّ المخزَّن مرّةً واحدةً (تشمل المحذوف) بدل 4 استعلاماتٍ متكررة.
    final raw = db.queryFirst('SELECT * FROM $tableName WHERE id = ? LIMIT 1', [
      '$id',
    ]);
    final rawDeleted = '${raw?['_deleted'] ?? 0}' == '1';
    final owner = db.getOwnerUid();
    final rawOwner = raw?['owner_uid'];
    final ownedOrLegacy =
        owner == null || rawOwner == null || rawOwner == owner;
    final storedLive = (raw != null && !rawDeleted && ownedOrLegacy)
        ? parseRowDataInPlace(Map<String, Object?>.from(raw))
        : null;
    _guardClinicWritable(storedLive);
    if (storedLive != null) db.guardMemberWrite?.call(tableName, storedLive);
    var record0 = record;
    if (base != null && storedLive != null) {
      record0 = mergeIntentRow(
        stored: Map<String, Object?>.from(storedLive),
        base: Map<String, Object?>.from(base),
        incoming: Map<String, Object?>.from(record),
        entity: tableName,
      );
    }
    final hlc = db.hlc.tick(db.deviceId);
    var stamped = <String, Object?>{
      ...record0,
      '_dirty': 1,
      '_hlc': hlc,
      '_origin': db.deviceId,
      '_mod': DateTime.now().millisecondsSinceEpoch,
    };
    // م81 — ختم ساعات الحقول المتغيّرة.
    //
    // بلا هذا الختم يُحسم كل حقل متعارض بساعة **الصف كلّه**، فتعديلان
    // متزامنان على حقلين مختلفين يجعل أحدهما يختفي بصمت بحسب ترتيب
    // الوصول. الختم هنا — في منفذ الكتابة الوحيد — يجعل الدمج يحسم كل
    // حقل بساعة الجهاز الذي لمسه فعلاً.
    //
    // يُقرأ المخزَّن للمقارنة: الحقل الذي لم تتغيّر قيمته لا يُختَم، وإلا
    // فاز جهازٌ بحقلٍ لم يمسّه.
    try {
      stamped = stampRowFields(storedLive, stamped, hlc);
    } catch (_) {
      /* أفضل جهد — الختم تحسين لا شرط صحة */
    }
    // ══════════════════════════════════════════════════════════════════
    //  م389 — 🔴 **إحياءُ صفٍّ محذوفٍ حين يُعاد إدخالُه محلياً**
    // ══════════════════════════════════════════════════════════════════
    try {
      final asksDelete = '${record0['_deleted'] ?? 0}' == '1';
      if (!asksDelete && raw != null && rawDeleted) {
        stamped['_deleted'] = 0;
      }
    } catch (_) {
      /* أفضل جهد — لا يُسقط الكتابةَ نفسَها */
    }
    // م21 — اشتقاق عمودَي ربط المريض عند الكتابة المحلية (توأم تطبيع
    // الدمج normalizeServerRow في conflict): كائنات الواجهة تحمل الاسم في
    // حقل `name` وحده؛ ملء العمودين هنا يوحّد شكل الصف بين الجهاز الكاتب
    // والجهاز الساحب (تقارب بايتاً-ببايت) ويجعل استعلامات القوائم
    // `WHERE patient_name = ?` ترى الكتابات فوراً. لا نمس قيمة حاضرة.
    String t(Object? v) => '${v ?? ''}'.trim();
    // 🔴 م380 — **المرآةُ العامّةُ جُرّبت ورُفضت.** جعلتُ العمودَ يتبع
    //   الحقلَ كلّما مُرِّر اسمٌ صريح — فأسقط ذلك `m355_xray_rows_source`
    //   فوراً: في جدول الأشعّة `name` هو **عنوانُ الصورة** («أ»، «ب») لا
    //   اسمُ المريض (`_setDataKey(id, 'name', n)`), فدهس العنوانُ اسمَ
    //   المريض في العمود. أي أنّ افتراضي «حيث يوجد `patient_name` فـ`name`
    //   اسمُ مريض» **باطلٌ بجدولٍ واحدٍ على الأقلّ**.
    //
    //   فبقي هذا السطرُ كما كان (ملءٌ لمرّةٍ واحدة)، وانتقلت مسؤوليةُ
    //   تحديثِ العمود إلى **مسار إعادة التسمية وحدَه** حيث يُعرف معنى كلِّ
    //   جدولٍ صراحةً (`editPatientCascadeDetailed`). أضيقُ نطاقاً وأأمن.
    if (knownColumns.contains('patient_name') &&
        t(stamped['patient_name']).isEmpty &&
        t(stamped['name']).isNotEmpty) {
      stamped['patient_name'] = t(stamped['name']);
    }
    if (knownColumns.contains('patient_id') &&
        t(stamped['patient_id']).isEmpty) {
      final link = knownColumns.contains('patient_name')
          ? t(stamped['patient_name'])
          : t(stamped['name']);
      if (link.isNotEmpty) stamped['patient_id'] = link;
    }
    // The dirty row itself is the durable delta queue. Its activity marker
    // commits atomically with that row, never from a server-origin upsert.
    final activates = activatePatient && _tracksPatientActivity &&
        (storedLive == null || _patientDomainChanged(storedLive, record0));
    if (activates) {
      db.transaction(() {
        upsert(stamped);
        _recordPatientActivity('$id');
        db.kickSync();
      });
    } else {
      upsert(stamped);
      db.kickSync();
    }
  }

  bool get _tracksPatientActivity =>
      ActivePatientCache.patientTables.contains(tableName) &&
      db.getOwnerUid() != null;

  void _recordPatientActivity(String id) {
    final row = db.queryFirst('SELECT * FROM $tableName WHERE id = ?', [id]);
    if (row == null) return;
    final scope = <String, Object?>{
      for (final key in ['owner_uid', 'id', 'patient_id', 'clinic_id', 'clinic'])
        if (row[key] != null && '${row[key]}'.trim().isNotEmpty)
          key: row[key],
      'owner_uid': row['owner_uid'],
    };
    final parsed = parseRowDataInPlace(row)..addAll(scope);
    // A data blob cannot override a populated authoritative scope column.
    final atMs = DateTime.now().millisecondsSinceEpoch;
    ActivePatientCache(db).recordRowMutation(tableName, parsed, atMs);
  }

  // Saving an unchanged form is not an actual mutation. Ignore sync
  // metadata and timestamps; domain fields (including nested treatment
  // plans) are compared structurally.
  bool _patientDomainChanged(Row stored, Row incoming) {
    const excluded = {'id', 'owner_uid', 'server_seq', 'created_at',
      'updated_at', 'data'};
    return incoming.entries.any((entry) =>
        !entry.key.startsWith('_') &&
        !excluded.contains(entry.key) &&
        !deepEqual(stored[entry.key], entry.value));
  }

  /// م192/ب — صدّ الكتابة لعيادةٍ قراءة-فقط. تسكن العيادة الحقل 'clinic'
  /// (السجلات/الديون/المواعيد) أو 'clinic_id' (الأشعة). صفوف الإعدادات
  /// وكتابات المزامنة الواردة (upsert الخام) خارج الصدّ بالتصميم.
  /// م372 — صدُّ الكتابة حين يكون **الحسابُ كلُّه** بوضع القراءة (اشتراكٌ
  /// منتهٍ). يسري على كلِّ جدولٍ **بما فيه `settings`** وعلى الصفوف التي لا
  /// عيادةَ لها — وهو ما لا يغطّيه حارسُ العيادة بالتصميم.
  ///
  /// وكتاباتُ المزامنة الواردة (`upsert` الخام) خارجَ الصدّ كما هي: تلك
  /// بياناتُ الخادم تنزل إلى الجهاز، ومنعُها يعني عيادةً لا ترى ما دفعت
  /// لأجله. المصدودُ هو ما يصعد لا ما ينزل.
  void _guardSubscriptionWritable() {
    if (subscriptionReadOnly(db)) throw const SubscriptionReadOnlyException();
  }

  void _guardClinicWritable(Row? row) {
    if (row == null || tableName == 'settings') return;
    final clinic = '${row['clinic'] ?? row['clinic_id'] ?? ''}'.trim();
    if (clinic.isEmpty) return;
    final access = clinicAccessOf(db);
    if (access.isReadonly(clinic)) {
      throw ClinicReadonlyException(clinic);
    }
  }

  /// Mark an existing row dirty by id (e.g. after an out-of-band change).
  void markDirty(String id) {
    final existing = getById(id);
    if (existing == null) return;
    upsertLocal(existing, activatePatient: false);
  }

  /// Records modified after [timestamp] (for sync).
  List<Row> getModifiedSince(int timestamp) {
    final rows = db.getModifiedSince(tableName, timestamp);
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Total count of non-deleted records.
  int count() {
    final oc = db.ownerClause();
    final result = db.queryFirst(
      'SELECT COUNT(*) as cnt FROM $tableName WHERE _deleted = 0${oc.sql}',
      oc.params,
    );
    return (result?['cnt'] as int?) ?? 0;
  }

  /// Keyset (seek) pagination over an indexed column — literal port of
  /// getPage(): one page ordered by `(orderBy, id)` with a strict keyset
  /// predicate instead of OFFSET, `id` as the stable tie-breaker, and one
  /// extra row fetched to detect `hasMore` without a COUNT.
  PageResult getPage({
    String orderBy = 'date',
    String dir = 'DESC',
    int limit = 50,
    PageCursor? cursor,
    String where = '',
    List<Object?> whereParams = const [],
  }) {
    // orderBy/where are code-controlled, never user input. Whitelisted as
    // defence-in-depth against accidental injection.
    if (!_identRe.hasMatch(orderBy)) {
      throw ArgumentError("getPage: invalid orderBy '$orderBy'");
    }
    final lim = limit < 1 ? 50 : limit;
    final dirSql = dir == 'ASC' ? 'ASC' : 'DESC';
    final cmp = dirSql == 'ASC' ? '>' : '<';
    final oc = db.ownerClause();
    final clauses = <String>['_deleted = 0'];
    final params = <Object?>[];
    if (where.isNotEmpty) {
      clauses.add('($where)');
      params.addAll(whereParams);
    }
    if (oc.sql.isNotEmpty) {
      clauses.add(oc.sql.replaceFirst(RegExp(r'^\s*AND\s*'), ''));
      params.addAll(oc.params);
    }
    if (cursor != null && cursor.value != null) {
      clauses.add('($orderBy $cmp ? OR ($orderBy = ? AND id $cmp ?))');
      params
        ..add(cursor.value)
        ..add(cursor.value)
        ..add(cursor.id);
    }
    final sql =
        'SELECT * FROM $tableName WHERE ${clauses.join(' AND ')} '
        'ORDER BY $orderBy $dirSql, id $dirSql LIMIT ?';
    params.add(lim + 1); // one extra row to detect hasMore without a COUNT
    final rows = db.query(sql, params);
    final hasMore = rows.length > lim;
    final page = [
      for (final r in (hasMore ? rows.sublist(0, lim) : rows))
        parseRowDataInPlace(r),
    ];
    final last = page.isEmpty ? null : page.last;
    final nextCursor = last == null
        ? null
        : (value: last[orderBy], id: last['id'] as String);
    return PageResult(items: page, nextCursor: nextCursor, hasMore: hasMore);
  }
}
