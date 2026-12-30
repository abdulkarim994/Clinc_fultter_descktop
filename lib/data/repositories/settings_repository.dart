/// ============================================================================
///  Settings Repository — port of repositories/settings.repository.js
/// ============================================================================
///
///  One row per setting key: a null/partial server value can never wipe the
///  whole config blob. Includes the `setBaseline` seed semantics — the fix for
///  "clinic names revert to default on reinstall": a baseline row is never
///  pushed (`_dirty = 0`) and always loses the merge (sentinel HLC '0:0:seed').
library;

import 'dart:convert';
import '../audit/audit_trail.dart' show recordAudit;

import '../settings/config_rows.dart';

import '../../core/utils/js_compat.dart';
import '../db/local_db.dart';
import '../license/clinic_access.dart'
    show SubscriptionReadOnlyException, subscriptionReadOnly;

const seedHlc = '0:0:seed';

class SettingsRepository {
  SettingsRepository(this.db);

  final LocalDb db;

  /// v30 — قراءة `app.config` = تركيب الكتلة القديمة + صفوف الأوراق
  /// والعناصر المستقلة (المصدر الحقيقي للإعدادات بعد v30).
  ///
  /// م264/د-8أ — **الشعارُ مستثنى من التركيب**. القياسُ على الإنتاج:
  /// صفُّ `app.config` الأرشيفيُّ **1,920,914 بايتاً**، منها **1,915,659
  /// للشعار وحدَه** (99.7٪)، وصفُّ الورقة `cfg:s:logo` مليونٌ آخر. وكلُّ
  /// نداءِ تركيبٍ كان: يقرأ الأرشيفَ ويُحلّله، ثم **يستنسخه بإعادة ترميزٍ
  /// كامل** داخل `assembleConfig`، ثم يقرأ ورقةَ الشعار ويُحلّلها.
  /// المقيس: **152 مث مع الشعار مقابل 31 مث بدونه** — و18 موضعَ استدعاءٍ
  /// خارج المزوّد المذكَّر (الإقلاعُ وحدَه يمرّ بعدّةٍ منها).
  ///
  /// والشعارُ لا يُقرأ إلا في **ثلاثة مواضع** (الطباعة · استوديو المقارنة ·
  /// شاشة الإعدادات) — فحملُه في كلِّ قراءةِ إعدادٍ ثمنٌ بلا مقابل.
  /// `logoDataUrl()` أدناه هو البابُ الوحيد له.
  ///
  /// 🔴 والاستثناءُ **قراءةٌ فقط**: الشعارُ يبقى صفَّ إعدادٍ مُزامَناً كما
  /// هو، يصل كلَّ الأجهزة، ولا يُحذف ولا يُهاجَر. لا شيءَ يفقده المستخدم.
  /// م268/د-8ب — **تذكيرٌ ببصمةٍ مشتقّةٍ من البيانات، لا بإبطالٍ يدويّ.**
  ///
  /// التركيبُ يقرأ **كلَّ** صفوف الإعدادات ويبنيها شجرةً في كلِّ نداء،
  /// وله **18 موضعَ استدعاءٍ خارج المزوّد المذكَّر** — منها مسارُ الإقلاع
  /// وبوّابةُ العيادات و`configAddItem` نفسُها (ربطُ أشعةٍ بمريضٍ يستدعي
  /// تركيباً كاملاً لمجرّد معرفةِ طول قائمة!).
  ///
  /// وصفوفُ الإعدادات **تنمو مع النشاط لا مع الزمن**: على الإنتاج اليوم
  /// 757 صفَّ `xrayMeta` و265 صفَّ `patientXrays` لـ372 أشعة — أي ~2.7
  /// صفَّ إعدادٍ لكلِّ صورة. فعيادةٌ ببضعة آلافِ صورةٍ تصل عشراتِ الآلاف
  /// من صفوف الإعدادات، وكلُّ نداءٍ يقرؤها كلَّها.
  ///
  /// 🔴 **ولماذا البصمةُ من البيانات لا عدّادٌ يدويّ:** صفوفُ الإعدادات
  /// تُكتب من مساراتٍ عدّة — `set` و`softDelete` و**مسارُ دمج المزامنة**
  /// الذي يكتب بـSQL خامٍ مباشرةً (`_putSettingServer` / `_putSettingLocal`).
  /// فعدّادٌ يدويٌّ يعني أن يتذكّر كلُّ مسارٍ جديدٍ أن يزيده — والنسيانُ
  /// يُنتج **إعداداتٍ قديمةً معروضة**، وهو عطلٌ صامتٌ أسوأُ من البطء.
  /// أمّا البصمةُ فتُشتقُّ من الجدول نفسِه، فتلتقط أيَّ كتابةٍ مهما كان
  /// بابُها — حتى كتابةً لم تُكتب بعد.
  ///
  /// 🔴 **وأوّلُ صياغةٍ للبصمة كانت `COUNT` + `MAX(_mod)` + `MAX(_hlc)`،
  /// وكانت معطوبةً — كشفه شاهدٌ سالبٌ كتبتُه لغرضٍ آخر.** العلّةُ أن
  /// `MAX` لا يتحرّك إلا إذا كان الصفُّ المكتوبُ هو الأقصى. وصفٌّ يصل من
  /// المزامنة بـ`_mod` مستقبليٍّ (ساعةُ جهازٍ آخرَ مضبوطةٌ خطأً، أو صفٌّ
  /// قديمٌ بقيمةٍ شاذّة) **يُجمّد الأقصى إلى الأبد**، فتصير كلُّ كتابةٍ
  /// لاحقةٍ غيرَ مرئيةٍ للبصمة ⇒ **إعداداتٌ قديمةٌ تُعرض بلا نهاية**.
  ///
  /// فالبصمةُ الآن `total_changes()` — عدّادُ SQLite لعددِ الصفوف التي
  /// غيّرها هذا الاتصال. يتقدّم مع **أيِّ** إدراجٍ أو تعديلٍ أو حذفٍ مهما
  /// كان بابُه أو قيمُه، بكلفة O(1) بلا مسحِ جدول. ومعه `COUNT(*)` كي
  /// تبقى البصمةُ صحيحةً بعد إعادةِ فتح الاتصال (حيث يبدأ العدّادُ صفراً).
  ///
  /// وثمنُه إبطالٌ زائدٌ: كتابةُ **سجلٍّ** تُبطل مخبأَ الإعدادات أيضاً.
  /// وهو ثمنٌ مقبولٌ ومقصود — التركيبُ يقع عند قراءةِ إعدادٍ لا عند كلِّ
  /// كتابة، **والزيادةُ في الإبطال تُكلّف وقتاً، والنقصانُ فيه يُكلّف
  /// صحّةً.**
  static int _localStamp = 0;

  static void _bumpSettingsStamp(LocalDb db) {
    _localStamp++;
    LocalDb.onTableMutated(db, 'settings');
  }

  String _settingsStamp() =>
      '${db.getOwnerUid() ?? ''}|${LocalDb.tableMutationStamp(db, 'settings')}|$_localStamp';

  Map<String, Object?> assembledConfig() {
    final stamp = _settingsStamp();
    final hit = db.cfgCache;
    // نسخةٌ سطحيةٌ عند الخروج: المُستدعون كلُّهم ينسخون اليوم، لكنَّ
    // المخبوءَ لا يُبنى على عادةٍ يمكن أن تتغيّر بسطرٍ جديد.
    if (hit != null && db.cfgStamp == stamp) {
      return Map<String, Object?>.from(hit);
    }

    final raw = _rawValue('app.config', omitJsonPaths: const [r'$.logo']);
    final blob = raw is Map
        ? Map<String, Object?>.from(raw)
        : <String, Object?>{};
    // م355/ج — معرضُ الأشعة تقاعد من الإعدادات: صفوفُه تُستثنى في SQL
    // ومفاتيحُه تُنزع من الكتلة القديمة — فلا تُجمَّع آلافُ صفوفٍ لا يقرؤها
    // أحد (الجذرُ المقيس: ~2.7 صفٍّ لكل صورة في كلِّ قراءةِ إعدادات).
    for (final k in kRetiredConfigKeys) {
      blob.remove(k);
    }
    final out = assembleConfig(
      blob: blob,
      leafRows: rowsWithPrefix(
        kCfgLeafPrefix,
        exclude: const {kLogoLeafKey},
        excludePrefixes: kRetiredConfigRowPrefixes,
      ),
      itemRows: rowsWithPrefix(
        kCfgItemPrefix,
        excludePrefixes: kRetiredConfigRowPrefixes,
      ),
    );
    db.cfgCache = out;
    db.cfgStamp = stamp;
    return Map<String, Object?>.from(out);
  }

  /// م355/ج — **عرضُ الأشعة القديم** (`patientXrays` + `xrayMeta`) من صفوفه
  /// النائمة والكتلة القديمة — **للردم وحدَه** ([runXrayBackfillIfNeeded]):
  /// جهازٌ يقفز من نسخةٍ قديمةٍ مباشرةً إلى ما بعد ج يجد صورَه القديمةَ
  /// هنا فيُكمل صفوفَها. ولا يُكتب إليه أحد.
  ///
  /// م472/P4 — **يُخبَّأ ببصمةٍ مشتقّةٍ من جدول الإعدادات** (نمطُ
  /// [assembledConfig] نفسُه · م268). السببُ مقيس: المنادي (`runXrayBackfillIfNeeded`)
  /// يعمل في `applyAutoSync` **في كلِّ بناءٍ للصدفة** (تنقّلُ تبويبٍ مثلاً)،
  /// وكان يبني هذا العرض من الصفر في كلِّ مرّة — تركيبٌ كاملٌ فوق صفوفٍ تنمو
  /// لكلِّ صورة. والبصمةُ تلتقط أيَّ كتابةٍ (حتى من مسار دمج المزامنة بـSQL
  /// الخام) فتُعيد البناءَ عند التغيّر الحقيقيِّ فقط، وتبقى صحيحةً دائماً.
  Map<String, Object?> retiredXrayConfigView() {
    final stamp = _settingsStamp();
    final hit = db.retiredXrayCache;
    if (hit != null && db.retiredXrayStamp == stamp) {
      return Map<String, Object?>.from(hit);
    }
    final raw = _rawValue('app.config', omitJsonPaths: const [r'$.logo']);
    final blob = <String, Object?>{};
    if (raw is Map) {
      for (final k in kRetiredConfigKeys) {
        if (raw[k] is Map) blob[k] = raw[k];
      }
    }
    final leaf = <String, CfgRow>{};
    final items = <String, CfgRow>{};
    for (final p in kRetiredConfigRowPrefixes) {
      if (p.startsWith(kCfgLeafPrefix)) {
        leaf.addAll(rowsWithPrefix(p));
      } else {
        items.addAll(rowsWithPrefix(p));
      }
    }
    final out = assembleConfig(blob: blob, leafRows: leaf, itemRows: items);
    final view = {
      for (final k in kRetiredConfigKeys)
        if (out[k] is Map) k: out[k],
    };
    db.retiredXrayCache = view;
    db.retiredXrayStamp = stamp;
    return Map<String, Object?>.from(view);
  }

  /// م264/د-8أ — الشعارُ وحدَه، بقراءةِ صفٍّ واحد. يُفضَّل صفُّ الورقة
  /// (المصدرُ الحيُّ بعد v30) ويرتدُّ إلى الأرشيف للأجهزة التي لم تكتب
  /// شعاراً بعد v30 قط — فلا يختفي شعارُ أحد.
  String logoDataUrl() {
    final oc = db.ownerClause();
    final leaf = db.queryFirst(
      'SELECT value FROM settings WHERE id = ? AND _deleted = 0${oc.sql}',
      [kLogoLeafKey, ...oc.params],
    );
    if (leaf != null) {
      final v = _decode(leaf['value']);
      final s = v is Map ? '${v['v'] ?? ''}' : '';
      if (s.isNotEmpty) return s;
      // ورقةٌ موجودةٌ بقيمةٍ فارغة = المستخدمُ **مسح** الشعارَ عمداً.
      // لا يُرتدُّ إلى الأرشيف هنا وإلا عاد الشعارُ المحذوف من قبره.
      return '';
    }
    final arch = db.queryFirst(
      "SELECT json_extract(value, '\$.logo') AS logo FROM settings "
      "WHERE id = 'app.config' AND _deleted = 0${oc.sql}",
      [...oc.params],
    );
    return '${arch?['logo'] ?? ''}';
  }

  /// صفوف ببادئة مع حالة الحذف (لازمة لتطبيق شواهد القبور).
  ///
  /// [exclude] — مفاتيحُ تُستبعد من القراءة نفسِها (لا بعدها): استبعادُها
  /// بعد الجلب يدفع ثمنَ التحليل كاملاً وهو الثمنُ المقصودُ تجنّبُه.
  Map<String, CfgRow> rowsWithPrefix(
    String prefix, {
    Set<String> exclude = const {},
    // م355/ج — بادئاتٌ تُستثنى في SQL (المفاتيحُ المتقاعدة) — لا تُحمَّل أصلاً.
    List<String> excludePrefixes = const [],
  }) {
    final oc = db.ownerClause();
    final notIn = exclude.isEmpty
        ? ''
        : ' AND id NOT IN (${List.filled(exclude.length, '?').join(',')})';
    final notLike = excludePrefixes.isEmpty
        ? ''
        : List.filled(excludePrefixes.length, ' AND id NOT LIKE ?').join();
    final rows = db.query(
      'SELECT id, value, _deleted FROM settings WHERE id LIKE ?$notIn$notLike${oc.sql}',
      [
        '$prefix%',
        ...exclude,
        for (final p in excludePrefixes) '$p%',
        ...oc.params,
      ],
    );
    final out = <String, CfgRow>{};
    for (final r in rows) {
      out['${r['id']}'] = CfgRow(
        _decode(r['value']),
        jsNumber(r['_deleted']) == 1,
      );
    }
    return out;
  }

  /// [omitJsonPaths] — مساراتٌ تُحذف **داخل SQLite** قبل أن تعبر الحدَّ إلى
  /// دارت. الفرقُ ليس تجميلياً: حذفُها في دارت يوجب تحليلَ النصِّ كاملاً
  /// أولاً — وهو الثمنُ عينُه (م264: 1.9 م.ب لكلِّ قراءةِ إعداد).
  Object? _rawValue(String key, {List<String> omitJsonPaths = const []}) {
    final oc = db.ownerClause();
    final expr = omitJsonPaths.isEmpty
        ? 'value'
        : 'json_remove(value, ${List.filled(omitJsonPaths.length, '?').join(', ')})';
    final row = db.queryFirst(
      'SELECT $expr AS value FROM settings WHERE id = ? AND _deleted = 0${oc.sql}',
      [...omitJsonPaths, key, ...oc.params],
    );
    if (row == null) return null;
    return _decode(row['value']);
  }

  /// Read a single setting value (JSON-decoded) by key.
  Object? get(String key) {
    // v30 — الإعدادات تُقرأ مركّبة من صفوفها المستقلة (وnull إن لم يوجد
    // أي شيء بعد، كسلوك الصف الغائب سابقاً).
    if (key == 'app.config') {
      final asm = assembledConfig();
      if (asm.isEmpty) return null;
      return asm;
    }
    final oc = db.ownerClause();
    final row = db.queryFirst(
      'SELECT * FROM settings WHERE id = ? AND _deleted = 0${oc.sql}',
      [key, ...oc.params],
    );
    if (row == null) return null;
    final value = row['value'];
    if (value is! String) return value;
    try {
      return jsonDecode(value);
    } catch (_) {
      return value;
    }
  }

  /// Read all settings as a flat map { key: value }.
  Map<String, Object?> getAll() {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM settings WHERE _deleted = 0${oc.sql}',
      oc.params,
    );
    final out = <String, Object?>{};
    for (final r in rows) {
      final parsed = parseRowDataInPlace(r);
      out[parsed['id'] as String] = _decode(parsed['value']);
    }
    return out;
  }

  /// Upsert a single setting key/value (stamped `_dirty = 1`).
  bool set(
    String key,
    Object? value, {
    String clinicId = '',
    String? hlc,
    String? origin,

    /// v30 — لقطة الإعدادات التي بنت عليها الواجهة قيمتها الجديدة. تمريرها
    /// يجعل الفرق **مطابقاً لنيّة المستخدم تماماً**: يُكتب ما غيّره فقط،
    /// فلا تُرجَع قيمة قديمة فوق تعديل وصل من جهاز آخر بين القراءة والحفظ.
    Map<String, Object?>? configBase,
  }) {
    db.guardMemberWrite?.call('settings', {'id': key});
    // م372 — الحسابُ بوضع القراءة (اشتراكٌ منتهٍ) ⇒ صدٌّ في المنفذ نفسِه.
    //
    // 🔴 **ولماذا هنا لا في `BaseRepository` وحدَه**: هذا المستودعُ **لا
    // يمرّ** بـ`upsertLocal` — يكتب بـSQL خامٍّ مباشرةً. فحارسُ القاعدة
    // هناك لا يراه إطلاقاً، وقرارُ المالك أنّ **كلَّ الإعدادات** بوضع
    // القراءة. (كشفه اختبارُ م372/د — ولولاه لبقيت الإعداداتُ مكتوبةً.)
    //
    // والمزامنةُ الواردةُ غيرُ متأثّرة: صفوفُ الخادم تنزل عبر
    // `sync/conflict.dart` لا عبر هذا المنفذ. و`setBaseline` تكتب
    // `_dirty = 0` فلا تصعد أصلاً ⇒ لا يرفضها خادمٌ ولا تُحرَس.
    if (subscriptionReadOnly(db)) throw const SubscriptionReadOnlyException();
    // كل مستدعيات set في التطبيق الأصلي تمرر hlc/origin صراحةً
    // (writeThrough: hlc: tick(deviceId())). نجعل ذلك الافتراضي هنا حتى لا
    // يعلق صف إعدادات بلا ساعة فلا يُمسح علمه بعد الإقرار أبداً.
    hlc ??= db.hlc.tick(db.deviceId);
    origin ??= db.deviceId;
    // v27 — ختم كل ورقة تغيّرت داخل أشجار الإعدادات بساعتها: هو ما يجعل
    // تعديل جهازين لحقلين مختلفين ينجو معاً (لا حسم بساعة الصف كله).
    // v30 — حفظ الإعدادات = كتابة **الصفوف المتغيّرة فقط**: كل ورقة
    // إعداد وكل عنصر قائمة صفٌّ مستقل يتزامن بنفسه، فلا تُلمس إعدادات
    // لم يغيّرها المستخدم ولا يمكن لجهاز أن يمسح عمل الآخر.
    if (key == 'app.config' && value is Map) {
      final before = configBase ?? assembledConfig();
      final after = Map<String, Object?>.from(value);
      final writes = diffConfigToRows(before, after);
      db.transaction((){
      for (final w in writes) {
        if (w.delete) {
          softDelete(w.key);
        } else {
          set(w.key, w.value);
        }
      }
      // الكتلة القديمة لا تُكتب مطلقاً بعد v30 (أرشيف قراءة فقط).
      if(writes.isNotEmpty) recordAudit(db,action:'config.edit',entity:'settings',detail:{'count':writes.length});
      });
      _bumpSettingsStamp(db);
      return true;
    }
    final encoded = jsonEncode(value);
    final owner = db.getOwnerUid();
    db.execute(
      'INSERT INTO settings (id, clinic_id, value, updated_at, _mod, _hlc, _dirty, _origin, owner_uid) '
      "VALUES (?, ?, ?, datetime('now'), ?, ?, 1, ?, ?) "
      'ON CONFLICT(id) DO UPDATE SET value = ?, clinic_id = ?, '
      "updated_at = datetime('now'), "
      // v30 — إعادة كتابة صف كان محذوفاً تُحييه بساعة جديدة.
      '_deleted = 0, '
      '_mod = ?, _hlc = ?, _dirty = 1, _origin = ?, owner_uid = ?',
      [
        key, clinicId, encoded, jsNow(), hlc, origin, owner, //
        encoded, clinicId, jsNow(), hlc, origin, owner,
      ],
    );
    if(key.startsWith('tp:')) recordAudit(db,action:'plan.edit',entity:'settings');
    _bumpSettingsStamp(db);
    return true;
  }

  /// v30 — نوايا صريحة لتعديل الإعدادات: كل نداء يمس صفاً واحداً فقط.
  /// (الحذف بشاهد قبر ⇒ حتمي بلا بعث، والإضافة صفٌّ مستقل ⇒ لا تتعارض
  /// إضافتان من جهازين أبداً.)
  bool configSetLeaf(List<String> path, Object? value) =>
      set('$kCfgLeafPrefix${joinCfgPath(path)}', {'v': value});

  bool configRemoveLeaf(List<String> path) =>
      softDelete('$kCfgLeafPrefix${joinCfgPath(path)}');

  bool configAddItem(List<String> listPath, Object? item, {num? order}) {
    final list = assembledConfig();
    Object? cur = list;
    for (final seg in listPath) {
      cur = cur is Map ? cur[seg] : null;
    }
    final n = cur is List ? cur.length : 0;
    return set(
      '$kCfgItemPrefix${joinCfgPath(listPath)}:${encSeg(itemSlug(item))}',
      {'v': item, 'o': order ?? n},
    );
  }

  bool configRemoveItem(List<String> listPath, Object? item) => softDelete(
    '$kCfgItemPrefix${joinCfgPath(listPath)}:${encSeg(itemSlug(item))}',
  );

  /// v29 — كل صفوف الإعدادات التي يبدأ مفتاحها ببادئة (الحيّة فقط).
  /// أساس مخزن «كل مرحلة صف مستقل»: البادئة تجمع مراحل مريض واحد.
  Map<String, Object?> valuesWithPrefix(String prefix) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM settings WHERE id LIKE ? AND _deleted = 0${oc.sql}',
      ['$prefix%', ...oc.params],
    );
    final out = <String, Object?>{};
    for (final r in rows) {
      final id = '${r['id']}';
      out[id] = _decode(r['value']);
    }
    return out;
  }

  /// هل المفتاح موجود **حتى لو كان محذوفاً** (شاهد قبر)؟ يمنع استيراد
  /// مرحلة حُذفت سابقاً فتعود للحياة.
  bool existsIncludingDeleted(String key) {
    final oc = db.ownerClause();
    final row = db.queryFirst('SELECT id FROM settings WHERE id = ?${oc.sql}', [
      key,
      ...oc.params,
    ]);
    return row != null;
  }

  /// v29 — حذف ناعم يتزامن: شاهد قبر بساعة جديدة (الحذف يصل كل الأجهزة
  /// حتماً ولا يُبعث، بعكس «غياب عنصر من كتلة» الذي لا يمكن تمييزه).
  bool softDelete(String key, {String? hlc, String? origin}) {
    db.guardMemberWrite?.call('settings', {'id': key, '_deleted': 1});
    // م372 — الحذفُ كتابةٌ (`_dirty = 1`) فيُصدّ كنظيره في `set`.
    if (subscriptionReadOnly(db)) throw const SubscriptionReadOnlyException();
    hlc ??= db.hlc.tick(db.deviceId);
    origin ??= db.deviceId;
    final oc = db.ownerClause();
    final row = db.queryFirst('SELECT id FROM settings WHERE id = ?${oc.sql}', [
      key,
      ...oc.params,
    ]);
    if (row == null) {
      // لا صف محلي: نكتب شاهد القبر مباشرة كي ينتشر الحذف.
      final owner = db.getOwnerUid();
      db.execute(
        'INSERT INTO settings (id, clinic_id, value, updated_at, _mod, _hlc, '
        '_dirty, _deleted, _origin, owner_uid) '
        "VALUES (?, '', NULL, datetime('now'), ?, ?, 1, 1, ?, ?) "
        'ON CONFLICT(id) DO UPDATE SET _deleted = 1, _dirty = 1, '
        "updated_at = datetime('now'), _mod = ?, _hlc = ?, _origin = ?",
        [key, jsNow(), hlc, origin, owner, jsNow(), hlc, origin],
      );
      _bumpSettingsStamp(db);
      return true;
    }
    db.execute(
      'UPDATE settings SET _deleted = 1, _dirty = 1, '
      "updated_at = datetime('now'), _mod = ?, _hlc = ?, _origin = ? "
      'WHERE id = ?',
      [jsNow(), hlc, origin, key],
    );
    if(key.startsWith('tp:')) recordAudit(db,action:'plan.delete',entity:'settings');
    _bumpSettingsStamp(db);
    return true;
  }

  /// Seed a setting ONLY when it does not already exist, as a NON-dirty
  /// baseline stamped with the sentinel HLC that loses to ANY real value.
  bool setBaseline(String key, Object? value, {String clinicId = ''}) {
    final encoded = jsonEncode(value);
    final owner = db.getOwnerUid();
    // INSERT ... DO NOTHING: never clobber an existing row (real or pulled).
    db.execute(
      'INSERT INTO settings (id, clinic_id, value, updated_at, _mod, _hlc, _dirty, _origin, owner_uid) '
      "VALUES (?, ?, ?, datetime('now'), ?, ?, 0, ?, ?) "
      'ON CONFLICT(id) DO NOTHING',
      [key, clinicId, encoded, jsNow(), seedHlc, 'seed', owner],
    );
    _bumpSettingsStamp(db);
    return true;
  }

  static Object? _decode(Object? v) {
    if (v is! String) return v;
    try {
      return jsonDecode(v);
    } catch (_) {
      return v;
    }
  }
}
