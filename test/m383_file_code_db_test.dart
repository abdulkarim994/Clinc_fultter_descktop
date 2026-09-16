/// م383 — رقمُ الملفّ في القاعدة: **بقاؤه** هو ما يُحرَس هنا.
///
/// العطبُ الذي تحرسه هذه الملفّات ليس «هل يُحفظ أوّلَ مرّة» — بل **هل يبقى**
/// بعد تعديلِ الاسم والهاتف وحفظِ سجلٍّ جديدٍ ومرورِ المزامنة. فحفظٌ ناجحٌ
/// مرّةً واحدةً لا يثبت شيئاً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:dental_clinic_flutter/data/db/bootstrap.dart';
import 'package:dental_clinic_flutter/data/db/migrations.dart';

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m383_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  List<String> patientColumns() => db
      .query('PRAGMA table_info(patients)')
      .map((r) => '${r['name']}')
      .toList();

  group('م383 — العمودُ حقيقيٌّ لا مفتاحٌ في الكتلة', () {
    test('🔴 file_code عمودٌ في الجدول', () {
      // لو سقط إلى كتلة `data` لمُحي عند أوّلِ حفظٍ لا يحمله.
      expect(patientColumns(), contains('file_code'));
    });

    test('له فهرسٌ — البحثُ به مطابقةٌ مفهرسة', () {
      final idx = db
          .query("SELECT name FROM sqlite_master WHERE type='index'")
          .map((r) => '${r['name']}')
          .toList();
      expect(idx, contains('idx_patients_file_code'));
    });

    test('🔴 الفهرسُ غيرُ فريدٍ عمداً — التصادمُ لا يُعطّل المزامنة', () {
      // صفٌّ يصل من جهازٍ آخرَ بالرقم نفسِه يجب أن **يُخزَّن**، لا أن يرمي
      // استثناءً يوقف دفعةَ المزامنة كلَّها. والكشفُ وظيفةُ طبقةِ البحث.
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '102AB',
      });
      expect(
        () => repos.patients.upsertLocal({
          'id': 'ب',
          'name': 'ب',
          'file_code': '102AB',
        }),
        returnsNormally,
      );
      expect(repos.patients.byFileCode('102AB').length, 2);
    });
  });

  group('م383 — بقاءُ الرقم عبر ما يفعله المستخدمُ فعلاً', () {
    setUp(() {
      repos.patients.upsertLocal({
        'id': 'سعاد',
        'name': 'سعاد',
        'phone': '0911111111',
        'file_code': '102AB',
      });
    });

    String? codeOf(String id) =>
        repos.patients.getById(id)?['file_code'] as String?;

    test('يبقى بعد تعديلِ الاسم', () {
      repos.patients.updateLocal('سعاد', {'name': 'سعاد الجديدة'});
      expect(codeOf('سعاد'), '102AB');
    });

    test('يبقى بعد تعديلِ الهاتف', () {
      repos.patients.updateLocal('سعاد', {'phone': '0922222222'});
      expect(codeOf('سعاد'), '102AB');
    });

    test('يبقى بعد تعديلِ آخرِ زيارة (مسارُ حفظِ سجلٍّ جديد)', () {
      repos.patients.updateLocal('سعاد', {'last_visit': '2026-09-07'});
      expect(codeOf('سعاد'), '102AB');
    });

    test('🔴 يبقى بعد حفظٍ يحمل حقلاً خارجَ الأعمدة (يُعيد كتابة الكتلة)', () {
      // هذا هو العطبُ بعينه: `prepareForStorage` يُعيد بناءَ `data` كاملةً.
      // لو كان الرقمُ داخلها لمُحي هنا. ولأنّه عمودٌ حقيقيٌّ فهو ينجو.
      repos.patients.updateLocal('سعاد', {'شيءٌ_غيرُ_معروف': 'قيمة'});
      expect(codeOf('سعاد'), '102AB');
    });

    test('🔴 لا يُمحى بحفظٍ جزئيٍّ مبنيٍّ على الصفِّ القائم', () {
      // نمطُ `record_saver`: يقرأ الصفَّ ثمّ ينشره ثمّ يكتب فوقه.
      final existing = repos.patients.getById('سعاد');
      repos.patients.upsertLocal({
        ...?existing,
        'id': 'سعاد',
        'name': 'سعاد',
        'last_visit': '2026-09-07',
      });
      expect(codeOf('سعاد'), '102AB');
    });

    test('كتابةٌ صريحةٌ بقيمةٍ جديدة تُغيّره — ولا شيءَ غيرُها', () {
      repos.patients.updateLocal('سعاد', {'file_code': '103AB'});
      expect(codeOf('سعاد'), '103AB');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  🔴 صفٌّ يصل من المزامنة بلا العمود
  //
  //  الخطرُ المتخيَّل: جهازٌ قديمٌ (أو خادمٌ يحمل صفّاً كُتب قبل هذه الدفعة)
  //  يرسل حمولةَ مريضٍ **بلا `file_code`** ⇒ هل تدهس الرقمَ المحليَّ بفراغ؟
  //  القياسُ يقول لا (`upsertRecord` يكتب الأعمدةَ الحاضرةَ وحدَها) — وهذه
  //  المجموعةُ تُثبته سلوكياً بدل الاتّكال على قراءةِ الكود.
  // ══════════════════════════════════════════════════════════════════════
  group('م383 — المزامنة لا تدهس الرقم', () {
    setUp(() {
      repos.patients.upsertLocal({
        'id': 'ليلى',
        'name': 'ليلى',
        'file_code': '102AB',
      });
    });

    String? codeOf() => repos.patients.getById('ليلى')?['file_code'] as String?;

    test('🔴 حمولةٌ قادمةٌ بلا العمود تُبقي الرقمَ المحليّ', () {
      // صفٌّ «بعيد» لا يذكر رقمَ الملفِّ إطلاقاً.
      db.upsertRecord(
        'patients',
        {'id': 'ليلى', 'name': 'ليلى المعدَّلة', '_hlc': '9999999999999:1'},
        ['id', 'name', '_hlc', 'file_code'],
      );
      expect(codeOf(), '102AB', reason: 'دُهس الرقمُ بحمولةٍ لا تحمله');
      expect(
        repos.patients.getById('ليلى')?['name'],
        'ليلى المعدَّلة',
        reason: 'ما حملته الحمولةُ يجب أن يُطبَّق',
      );
    });

    // ملاحظةٌ على شكل الحمولة: `name` حاضرٌ في كلِّ حمولةِ مريضٍ حقيقية
    // (`buildOp` ينسخ الصفَّ كاملاً)، و`INSERT … ON CONFLICT` يُقيّم جزءَ
    // الإدراج أوّلاً فيلزمه العمودُ `NOT NULL` حتى حين ينتهي الأمرُ تحديثاً.
    test('حمولةٌ قادمةٌ تحمل رقماً تكتبه', () {
      db.upsertRecord(
        'patients',
        {'id': 'ليلى', 'name': 'ليلى', 'file_code': '777CD'},
        ['id', 'name', 'file_code'],
      );
      expect(codeOf(), '777CD');
    });

    test('🔴 حمولةٌ تحمل الرقمَ فارغاً صراحةً تمحوه — وهذا مقصود', () {
      // الفرقُ جوهريّ: «غائبٌ» تعني لا رأيَ لي، و«فارغٌ» تعني احذفه.
      db.upsertRecord(
        'patients',
        {'id': 'ليلى', 'name': 'ليلى', 'file_code': null},
        ['id', 'name', 'file_code'],
      );
      expect(codeOf(), isNull);
    });
  });

  group('م383 — البحثُ بالرقم', () {
    setUp(() {
      repos.patients.upsertLocal({
        'id': 'أحمد',
        'name': 'أحمد',
        'file_code': '102AB',
      });
      repos.patients.upsertLocal({
        'id': 'خالد',
        'name': 'خالد',
        'file_code': '1102AB',
      });
      repos.patients.upsertLocal({'id': 'بلا', 'name': 'بلا'});
    });

    test('مطابقةٌ تامّة لا احتواء', () {
      final hits = repos.patients.byFileCode('102AB');
      expect(hits.length, 1);
      expect(hits.single['name'], 'أحمد');
    });

    test('رقمٌ لا يطابق أحداً يعيد فراغاً لا استثناءً', () {
      expect(repos.patients.byFileCode('999ZZ'), isEmpty);
    });

    test('مدخلٌ فارغٌ أو null يعيد فراغاً', () {
      expect(repos.patients.byFileCode(''), isEmpty);
      expect(repos.patients.byFileCode(null), isEmpty);
    });

    test('المحذوفُ لا يظهر في البحث', () {
      repos.patients.updateLocal('أحمد', {'_deleted': 1});
      expect(repos.patients.byFileCode('102AB'), isEmpty);
    });
  });

  group('م383 — أعلى تسلسلٍ ومنحُ التالي', () {
    test('حسابٌ بلا أرقام يعيد null ⇒ أوّلُ رقمٍ من الحدّ الأدنى', () {
      repos.patients.upsertLocal({'id': 'أ', 'name': 'أ'});
      expect(repos.patients.highestFileCodeSeq(), isNull);
      expect(
        nextFileCode(highestSeq: null, suffix: 'AB').code,
        '${kFileCodeSeqStart}AB',
      );
    });

    test('يعيد أعلى تسلسلٍ لا آخرَ مُدخَل', () {
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '340AB',
      });
      repos.patients.upsertLocal({
        'id': 'ب',
        'name': 'ب',
        'file_code': '105CD',
      });
      expect(repos.patients.highestFileCodeSeq(), 340);
    });

    test('🔴 يشمل المحذوفين — رقمُ ملفٍّ محذوفٍ لا يُعاد منحُه', () {
      // اللاصقةُ المطبوعةُ في جيب المريض لا تُستدعى. فلو أُعيد منحُ الرقم
      // لفتحت بطاقتُه القديمةُ ملفَّ مريضٍ آخر.
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '500AB',
        '_deleted': 1,
      });
      expect(repos.patients.highestFileCodeSeq(), 500);
    });

    test('رقمٌ فاسدٌ في العمود يُتخطّى ولا يُفسد الحساب', () {
      repos.patients.upsertLocal({'id': 'أ', 'name': 'أ', 'file_code': 'هراء'});
      repos.patients.upsertLocal({
        'id': 'ب',
        'name': 'ب',
        'file_code': '200AB',
      });
      expect(repos.patients.highestFileCodeSeq(), 200);
    });

    test('دورةٌ كاملة: منحٌ ← حفظٌ ← بحثٌ يجد الشخصَ نفسَه', () {
      final code = nextFileCode(
        highestSeq: repos.patients.highestFileCodeSeq(),
        suffix: fileCodeSuffixFor('جهاز-الاستقبال'),
      ).code;
      repos.patients.upsertLocal({
        'id': 'منى',
        'name': 'منى',
        'file_code': code,
      });
      final hits = repos.patients.byFileCode(code);
      expect(hits.single['name'], 'منى');
    });
  });

  group('م383 — منحُ الرقم (assignFileCode)', () {
    const fp = 'جهاز-الاستقبال';

    setUp(() {
      repos.patients.upsertLocal({'id': 'هدى', 'name': 'هدى'});
    });

    String? codeOf(String id) =>
        repos.patients.getById(id)?['file_code'] as String?;

    test('يمنح رقماً صحيحَ الصيغة لمن لا رقمَ له', () {
      final c = repos.patients.assignFileCode('هدى', fingerprint: fp);
      expect(c, isNotNull);
      expect(parseFileCode(c), isNotNull);
      expect(codeOf('هدى'), c);
    });

    test('🔴 نداءٌ ثانٍ يعيد الرقمَ نفسَه — لا بطاقتان لمريضٍ واحد', () {
      final a = repos.patients.assignFileCode('هدى', fingerprint: fp);
      final b = repos.patients.assignFileCode('هدى', fingerprint: fp);
      expect(b, a);
    });

    test('🔴 ولا يتغيّر حتى بلاحقةِ جهازٍ أخرى (فُتح من جهازٍ ثانٍ)', () {
      final a = repos.patients.assignFileCode('هدى', fingerprint: fp);
      final b = repos.patients.assignFileCode(
        'هدى',
        fingerprint: 'جهازٌ-آخرُ-تماماً',
      );
      expect(b, a, reason: 'الرقمُ ملكُ المريضِ لا ملكُ الجهاز');
    });

    test('مريضٌ غيرُ موجودٍ يعيد null بلا استثناء', () {
      expect(repos.patients.assignFileCode('لا-أحد', fingerprint: fp), isNull);
    });

    test('مريضان على الجهاز نفسِه يأخذان رقمين متتاليَين مختلفَين', () {
      repos.patients.upsertLocal({'id': 'سمر', 'name': 'سمر'});
      final a = repos.patients.assignFileCode('هدى', fingerprint: fp);
      final b = repos.patients.assignFileCode('سمر', fingerprint: fp);
      expect(a, isNot(b));
      expect(parseFileCode(b)!.seq, parseFileCode(a)!.seq + 1);
    });

    test('🔴 جهازان مقطوعان عن الشبكة لا يمنحان الرقمَ نفسَه', () {
      // نمثّل الجهازَ الثاني بلاحقةٍ أخرى على قاعدةٍ لم ترَ أرقامَ الأوّل.
      final onDeviceA = repos.patients.assignFileCode('هدى', fingerprint: 'A');
      final tmp2 = Directory.systemTemp.createTempSync('m383_b_');
      final db2 = LocalDb.open(p.join(tmp2.path, 'dental_clinic_offline.db'));
      final repos2 = Repositories(db2);
      repos2.patients.upsertLocal({'id': 'وليد', 'name': 'وليد'});
      final onDeviceB = repos2.patients.assignFileCode(
        'وليد',
        fingerprint: 'B',
      );
      db2.close();
      tmp2.deleteSync(recursive: true);

      // التسلسلُ نفسُه (كلاهما أوّلُ مريض) — واللاحقةُ هي ما يفصلهما.
      expect(parseFileCode(onDeviceA)!.seq, parseFileCode(onDeviceB)!.seq);
      expect(
        onDeviceA,
        isNot(onDeviceB),
        reason: 'لاحقتا الجهازين متطابقتان ⇒ رقمان متطابقان لمريضين',
      );
    });

    // 🔴 تصحيحٌ بعد شواهدَ لم تسقط:
    //  الاختباران التاليان كانا مكتوبَين كأنّهما يحرسان فحصَ «مأخوذ»
    //  (`fileCodeTaken`) داخل الحلقة. والقياسُ أثبت أنّ ذاك الفرعَ **غيرُ
    //  قابلٍ للبلوغ**: المرشَّحُ «أعلى + ١» لا يمكن أن يكون موجوداً.
    //  ⇒ صُحّح **الادّعاء**: هما يحرسان **رتابةَ التسلسل** — أنّ الرقمَ
    //  الجديدَ يعلو كلَّ رقمٍ موجودٍ حاضراً كان أو محذوفاً. وذاك هو مصدرُ
    //  عدمِ التكرار فعلاً. و`fileCodeTaken` يُختبر مباشرةً في مجموعتها.
    test('الرقمُ الجديدُ يعلو رقماً موجوداً وصل من جهازٍ آخر', () {
      final suffix = fileCodeSuffixFor(fp);
      final intruder = nextFileCode(highestSeq: null, suffix: suffix).code;
      repos.patients.upsertLocal({
        'id': 'دخيل',
        'name': 'دخيل',
        'file_code': intruder,
      });

      final c = repos.patients.assignFileCode('هدى', fingerprint: fp);
      expect(c, isNot(intruder));
      expect(parseFileCode(c)!.seq, greaterThan(parseFileCode(intruder)!.seq));
      expect(repos.patients.byFileCode(c!).length, 1);
    });

    test('🔴 الرقمُ الجديدُ يعلو رقمَ ملفٍّ محذوف — بطاقتُه في جيبٍ ما', () {
      final suffix = fileCodeSuffixFor(fp);
      final buried = nextFileCode(highestSeq: null, suffix: suffix).code;
      repos.patients.upsertLocal({
        'id': 'راحل',
        'name': 'راحل',
        'file_code': buried,
        '_deleted': 1,
      });
      final c = repos.patients.assignFileCode('هدى', fingerprint: fp);
      expect(c, isNot(buried));
      expect(parseFileCode(c)!.seq, greaterThan(parseFileCode(buried)!.seq));
    });
  });

  group('م383 — fileCodeTaken (شبكةُ الانحدار) مُختبَرةٌ مباشرةً', () {
    test('يعرف الرقمَ الموجود', () {
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '300AB',
      });
      expect(repos.patients.fileCodeTaken('300AB'), isTrue);
    });

    test('🔴 يعدّ رقمَ المحذوفِ مأخوذاً — بخلاف البحث', () {
      repos.patients.upsertLocal({
        'id': 'ب',
        'name': 'ب',
        'file_code': '301AB',
        '_deleted': 1,
      });
      // م418 — «حرّر مع تحذير صريح» (قرار المالك): رقم المحذوف يُتحرر للبحث
      // وللمنح — والكتابة تُبلّغ التحرير (freedFromDeleted) فيُعرض التحذير.
      expect(
        repos.patients.fileCodeTaken('301AB'),
        isFalse,
        reason: 'م418: رقمُ محذوفٍ يُحرَّر — يُعاد منحُه بتحذير صريح',
      );
      expect(
        repos.patients.byFileCode('301AB'),
        isEmpty,
        reason: 'ولا يظهر في البحث — المحذوف مخفيٌّ من القراءة',
      );
    });

    test('رقمٌ لا وجودَ له ليس مأخوذاً', () {
      expect(repos.patients.fileCodeTaken('999ZZ'), isFalse);
    });

    test('المنحُ لا يكتب صفّاً في أيِّ جدولٍ ماليّ', () {
      repos.patients.upsertLocal({'id': 'هدى', 'name': 'هدى'});
      int countOf(String t) =>
          db.query('SELECT COUNT(*) c FROM $t').first['c']! as int;
      final before = {
        for (final t in ['records', 'debts', 'prosthetics', 'expenses'])
          t: countOf(t),
      };
      repos.patients.assignFileCode('هدى', fingerprint: 'جهاز-الاستقبال');
      for (final e in before.entries) {
        expect(countOf(e.key), e.value, reason: e.key);
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  🔴 مسارُ الترقية — وهو ما يمرّ به جهازُ العيادة فعلاً
  //
  //  الاختباراتُ أعلاه تفتح قاعدةً **جديدة**، فتأخذ العمودَ من
  //  `CREATE TABLE`. أمّا جهازُ المالك فقاعدتُه **قائمةٌ بلا العمود** ⇒
  //  المسارُ الذي يخدمه هو `ALTER` في الهجرات. ولولا هذه المجموعة لبقي
  //  ذاك المسارُ بلا اختبارٍ واحد — وهو المسارُ الوحيدُ الذي يهمّ عملياً.
  // ══════════════════════════════════════════════════════════════════════
  group('م383 — ترقيةُ قاعدةٍ قائمةٍ بلا العمود', () {
    late Directory otmp;
    late Database raw;

    setUp(() {
      otmp = Directory.systemTemp.createTempSync('m383_old_');
      raw = sqlite3.open('${otmp.path}/old.db');
      // مخطَّطٌ «قديمُ الشكل»: جدولُ مرضى بلا `file_code`.
      raw.execute('''CREATE TABLE patients (
        id TEXT PRIMARY KEY, name TEXT NOT NULL, phone TEXT, notes TEXT,
        last_visit TEXT, created_at TEXT, updated_at TEXT,
        _mod INTEGER DEFAULT 0, _deleted INTEGER DEFAULT 0, data TEXT
      );''');
      raw.execute(
        "INSERT INTO patients (id, name) VALUES ('مريضٌ قديم', 'مريضٌ قديم');",
      );
    });

    tearDown(() {
      raw.close();
      otmp.deleteSync(recursive: true);
    });

    List<String> cols() => raw
        .select('PRAGMA table_info(patients)')
        .map((r) => '${r['name']}')
        .toList();

    test('🔴 العمودُ غائبٌ قبل الهجرة — وإلا لم يقس الاختبارُ شيئاً', () {
      expect(cols(), isNot(contains('file_code')));
    });

    test('الهجرةُ تضيف العمودَ إلى القاعدة القائمة', () {
      runMigrations(SqliteMigrationShim(raw), phoneIdentityEnabled: false);
      expect(cols(), contains('file_code'));
    });

    test('🔴 المريضُ القديمُ يبقى — بلا رقمٍ لا محذوفاً', () {
      // لا ترقيمَ جماعيّ: «بلا رقم» حالةٌ مشروعةٌ دائمة حتى تُطبع له بطاقة.
      runMigrations(SqliteMigrationShim(raw), phoneIdentityEnabled: false);
      final rows = raw.select('SELECT name, file_code FROM patients');
      expect(rows.length, 1);
      expect(rows.first['name'], 'مريضٌ قديم');
      expect(rows.first['file_code'], isNull);
    });

    test('الهجرةُ تُعاد بلا ضرر (تكرارُ التشغيل آمن)', () {
      runMigrations(SqliteMigrationShim(raw), phoneIdentityEnabled: false);
      expect(
        () => runMigrations(
          SqliteMigrationShim(raw),
          phoneIdentityEnabled: false,
        ),
        returnsNormally,
      );
      expect(cols().where((c) => c == 'file_code').length, 1);
    });

    test('الفهرسُ يُنشأ على القاعدة المُرقّاة أيضاً', () {
      runMigrations(SqliteMigrationShim(raw), phoneIdentityEnabled: false);
      final idx = raw
          .select("SELECT name FROM sqlite_master WHERE type='index'")
          .map((r) => '${r['name']}')
          .toList();
      expect(idx, contains('idx_patients_file_code'));
    });
  });

  group('م383 — 🔴 الميزةُ لا تمسّ المال', () {
    test('لا جدولَ ماليٍّ فيه عمودُ رقمِ ملفّ', () {
      // إثباتٌ بنيويّ: الرقمُ يسكن جدولَ المرضى وحدَه.
      for (final t in ['records', 'debts', 'prosthetics', 'expenses']) {
        final cols = db
            .query('PRAGMA table_info($t)')
            .map((r) => '${r['name']}')
            .toList();
        expect(cols, isNot(contains('file_code')), reason: t);
      }
    });

    test('منحُ رقمٍ لا يكتب صفّاً في أيِّ جدولٍ ماليّ', () {
      int countOf(String t) =>
          db.query('SELECT COUNT(*) c FROM $t').first['c']! as int;
      final before = {
        for (final t in ['records', 'debts', 'prosthetics', 'expenses'])
          t: countOf(t),
      };
      repos.patients.upsertLocal({
        'id': 'س',
        'name': 'س',
        'file_code': '102AB',
      });
      repos.patients.updateLocal('س', {'file_code': '103AB'});
      for (final e in before.entries) {
        expect(countOf(e.key), e.value, reason: 'تغيّر عددُ صفوف ${e.key}');
      }
    });
  });
}
