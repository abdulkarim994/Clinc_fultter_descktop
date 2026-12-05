/// اختبارات م380 — **إعادةُ التسمية حقيقية**: نفسُ الملفّ، والاسمُ يتغيّر
/// في كلِّ مكان.
///
///  ## أمرُ المالك حرفياً (2026-09-06)
///
///  «أنا بدي إعادة التسمية تكون حقيقية بحيث يبقى نفس الملف بس يتغير الاسم
///  بكل مكان (السجلات · الديون · الحجز · الأشعة · خطة العلاج)».
///
///  ## ثلاثةُ جذورٍ مقيسة — كلٌّ منها كافٍ وحدَه لإفشال التسمية
///
///  🔴 **(ج) الأعمق — العمودُ لا يتبع الحقل.** `name` يعيش في حمولة `data`،
///  والعمودُ `patient_name` منفصلٌ ومفهرَس. و`base_repository` كان يملؤه
///  **مرّةً واحدةً فقط** («لا نمسّ قيمةً حاضرة»). مقيسٌ بالتجربة قبل
///  الإصلاح:
///
///      upsertLocal({...row, 'name': 'الجديد'})
///        ⇒ حقل name = «الجديد» · عمود patient_name = «القديم»
///        ⇒ getByPatient('الجديد') = 0 · getByPatient('القديم') = 1
///
///  فالخزينةُ (تقرأ `r['name']`) ترى الجديدَ، وسجلاتُ المريض (تستعلم
///  `WHERE patient_name = ?`) ترى القديم. **نصفُ إعادةِ تسمية.**
///
///  🔴 **(أ) صفٌّ بلا هاتفٍ كان يُعدّ صفَّ سميّ.** فلترُ الهوية (م181) يقارن
///  `identity == 'p:$ph'`، فصفٌّ بلا هاتفٍ يفشل أمام ملفٍّ له هاتف ⇒ يُترك.
///  وهذا ما أوقع بلاغَ «العلاء»: سجلُّ «مراجعة» بلا هاتف ⇒ `touched = 0`.
///
///  🔴 **(ب) الأشعّةُ والحجزُ بالدور لم يكونا في المسح إطلاقاً.**
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show editPatientCascade, editPatientCascadeDetailed;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
  });
  tearDown(() => db.db.close());

  const cl = 'كاريزما';

  // ══════════════════════════════════════════════════════════════════════
  group('م380/ج — 🔴 الجذرُ الأعمق: عمودُ البحث يتبع الاسم', () {
    test('🔴 بعد التسمية يجد الاستعلامُ الاسمَ الجديد لا القديم', () {
      repos.records.upsertLocal(
          {'id': 'r1', 'name': 'قديم', 'clinic': cl, 'amount': 100});
      expect((repos.records.getByPatient('قديم') as List), hasLength(1));

      editPatientCascade(repos,
          origName: 'قديم', newName: 'جديد', clinic: cl);

      expect((repos.records.getByPatient('جديد') as List), hasLength(1),
          reason: '🔴 هذا بعينه ما كان يفشل: الحقلُ يتغيّر والعمودُ لا، '
              'فتظهر سجلاتُ المريض فارغةً بينما الخزينةُ تعرضه.');
      expect((repos.records.getByPatient('قديم') as List), isEmpty,
          reason: 'ولا يبقى منسوباً للقديم أيضاً — وإلا ظهر مرّتين');
    });

    test('🔴 وكتابةٌ جزئيةٌ بلا اسمٍ لا تمسّ العمود (لا انحدار)', () {
      // الحارسُ القديم كان يمنع الدهسَ؛ نستبدله بشرطٍ أدقَّ لا بإلغائه:
      // «اسمٌ صريحٌ غيرُ فارغ» — فالتحديثاتُ الجزئيةُ تبقى كما كانت.
      repos.records.upsertLocal(
          {'id': 'r2', 'name': 'سالم', 'clinic': cl, 'amount': 50});
      final row = Map<String, Object?>.from(repos.records.getById('r2')!)
        ..remove('name')
        ..['amount'] = 75;
      repos.records.upsertLocal(row);
      expect((repos.records.getByPatient('سالم') as List), hasLength(1),
          reason: '🔴 كتابةٌ بلا اسمٍ يجب ألّا تُفرّغ العمودَ ولا تغيّره');
    });

    test('وجداولُ غيرِ المرضى لا تُمسّ (المصروفاتُ لها `name` بمعنىً آخر)', () {
      // حارسُ `knownColumns.contains('patient_name')` هو ما يجعل الإصلاح
      // آمناً: «اسمُ المصروف» ليس اسمَ مريض.
      repos.expenses
          .upsertLocal({'id': 'e1', 'name': 'كهرباء', 'amount': 30});
      expect(repos.expenses.getById('e1')?['name'], 'كهرباء');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م380/أ — الهويّة: لا نخمّن على بيانات مريض، ولا نُخفي المتروك', () {
    // 🔴 **تصحيحُ تشخيصٍ أوّليٍّ لي — يُسجَّل لئلا يتكرّر.**
    //
    //   ظننتُ أنّ فلترَ الهويّة هو سببُ بلاغ «العلاء»، وكِدتُ أوسّعه ليضمّ
    //   الصفوفَ بلا هاتف. ثمّ أسقط القياسُ الحجّةَ: `_identityNow()` لا
    //   تُعيد هويّةً إلا عند **هاتفَين مختلفَين** (`distinctIdentityPhones`
    //   تستبعد الفارغ). فالحالةُ الوحيدةُ التي يعمل فيها الفلترُ هي انقسامُ
    //   سميَّين — وضمُّ صفٍّ بلا هاتفٍ لأحدهما **تخمينٌ يخلط مريضَين**.
    //   والسببُ الحقيقيُّ للبلاغ هو الجذرُ (ج) وحدَه.

    test('هاتفٌ واحدٌ + صفوفٌ بلا هاتف ⇒ الهويّةُ فارغةٌ ⇒ الكلُّ ينتقل', () {
      repos.records.upsertLocal({
        'id': 'r1', 'name': 'العلاء', 'clinic': cl,
        'phone': '0911', 'amount': 200,
      });
      repos.records.upsertLocal(
          {'id': 'r2', 'name': 'العلاء', 'clinic': cl, 'amount': 0});

      // هذه هي الحالةُ الواقعيّة: ملفٌّ بهاتفٍ واحدٍ لا يُنتج هويّةً.
      // 🔴 `rows` لا `touched`: الأخيرُ يشمل وحدةَ ترحيلِ خطةِ العلاج
      //   أيضاً (سلوكٌ قائم) — وقد سقط ادّعائي الأوّلُ بذلك حرفياً.
      final res = editPatientCascadeDetailed(repos,
          origName: 'العلاء', newName: 'العلاء الاحمددي', clinic: cl);

      expect(res.rows, 2, reason: 'الصفّان معاً — بلا تخمين');
      expect((repos.records.getByPatient('العلاء الاحمددي') as List),
          hasLength(2));
    });

    test('🔴 سميٌّ بهاتفٍ مختلفٍ لا يُمسّ أبداً (حمايةُ م181)', () {
      repos.records.upsertLocal({
        'id': 'a', 'name': 'محمد', 'clinic': cl,
        'phone': '911', 'amount': 100,
      });
      repos.records.upsertLocal({
        'id': 'b', 'name': 'محمد', 'clinic': cl,
        'phone': '922', 'amount': 300, // سميٌّ حقيقيّ
      });

      editPatientCascadeDetailed(repos,
          origName: 'محمد', newName: 'محمد الأول',
          clinic: cl, identity: 'p:911');

      expect(repos.records.getById('a')?['name'], 'محمد الأول');
      expect(repos.records.getById('b')?['name'], 'محمد',
          reason: '🔴 خلطُ مريضَين أخطرُ من عدم النقل — بلا استثناء.');
    });

    test('🔴 والصفُّ بلا هاتفٍ وسط انقسامٍ: يُترك **ويُبلَّغ** لا يُخفى', () {
      repos.records.upsertLocal({
        'id': 'a', 'name': 'سالم', 'clinic': cl,
        'phone': '911', 'amount': 100,
      });
      repos.records.upsertLocal({
        'id': 'b', 'name': 'سالم', 'clinic': cl,
        'phone': '922', 'amount': 200,
      });
      repos.records.upsertLocal({
        'id': 'c', 'name': 'سالم', 'clinic': cl, 'amount': 50, // بلا هاتف
      });

      final res = editPatientCascadeDetailed(repos,
          origName: 'سالم', newName: 'سالم الأول',
          clinic: cl, identity: 'p:911');

      expect(res.rows, 1, reason: 'صفُّ الهويّة وحدَه');
      expect(res.skippedNoPhone, 1,
          reason: '🔴 جوهرُ القرار: لا نضمُّه تخميناً **ولا نصمت عنه** — '
              'يُعدّ ويُبلَّغ فيقرّر المالكُ بنفسه.');
      expect(repos.records.getById('c')?['name'], 'سالم',
          reason: 'ولم يُمسّ فعلاً');
    });

    test('🔴 وتطبيعٌ عربيٌّ: مسافةٌ طرفيةٌ أو «أ/ا» لا تُيتّم الصفّ', () {
      repos.records.upsertLocal(
          {'id': 'x', 'name': 'احمد ', 'clinic': cl, 'amount': 10});
      final res = editPatientCascadeDetailed(repos,
          origName: 'أحمد', newName: 'أحمد علي', clinic: cl);
      expect(res.rows, 1,
          reason: '🔴 القراءةُ تطبّع والمسحُ كان يقارن حرفياً — ففاتته '
              'صفوفٌ تراها الشاشةُ نفسُها.');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م380/ب — 🔴 الأشعّةُ والحجزُ بالدور ينتقلان (طلبُ المالك صراحةً)', () {
    test('🔴 صفُّ أشعّةٍ ينتقل للاسم الجديد', () {
      repos.xrays.upsertLocal({
        'id': 'xr1',
        'name': 'سعاد',
        'file_key': 'xr1',
        'upload_status': 'uploaded',
      });
      editPatientCascade(repos, origName: 'سعاد', newName: 'سعاد كامل');
      expect((repos.xrays.getByPatient('سعاد كامل') as List), hasLength(1),
          reason: '🔴 الأشعّةُ لم تكن في المسح **إطلاقاً** — فكلُّ مريضٍ '
              'أُعيدت تسميتُه فقد صورَه بصمت.');
    });

    test('🔴 وعنوانُ الصورةِ **لا يُدهس** باسم المريض', () {
      // 🔴 هذا الحارسُ وُلد من خطأٍ أدخلتُه فعلاً: جعلتُ عمودَ
      //   `patient_name` يتبع حقلَ `name` في **منفذ الكتابة المشترك**،
      //   فدهس عنوانُ الصورة («ب») اسمَ المريض («سالم») — وأسقطه
      //   `m355_xray_rows_source` فوراً. فأرجعتُ المنفذَ المشترك ونقلتُ
      //   المسؤوليةَ إلى المسح حيث يُعرف معنى كلِّ جدول.
      //
      //   ولمّا أسقطتُ الإصلاحَ عمداً لم يسقط أيُّ اختبار ⇒ **الادّعاءُ
      //   كان بلا حارس**. فهذا هو الحارس.
      repos.xrays.upsertLocal({
        'id': 'xr9',
        'patient_name': 'سالم',
        'name': 'صورة أمامية', // عنوانُ الصورة — لا يخصّ الاسم
        'file_key': 'xr9',
        'upload_status': 'uploaded',
      });
      editPatientCascade(repos, origName: 'سالم', newName: 'سالم كامل');
      final x = repos.xrays.getById('xr9')!;
      expect(x['patient_name'], 'سالم كامل',
          reason: 'المريضُ ينتقل');
      expect(x['name'], 'صورة أمامية',
          reason: '🔴 وعنوانُ الصورة يبقى — دهسُه يُفقد المالكَ تسمياتِ '
              'صورِه كلِّها بلا رجعة.');
    });

    test('🔴 وصفُّ حجزٍ بالدور ينتقل كذلك', () {
      repos.queue.upsertLocal({
        'id': 'q1',
        'name': 'هالة',
        'clinic': cl,
        'date': '2026-09-06',
        'status': 'waiting',
      });
      editPatientCascade(repos,
          origName: 'هالة', newName: 'هالة يوسف', clinic: cl);
      final rows = (repos.queue.getAll() as List)
          .where((r) => '${(r as Map)['name']}' == 'هالة يوسف')
          .length;
      expect(rows, 1,
          reason: '🔴 «الحجز» ذكره المالكُ بالاسم — ولم يكن في المسح.');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م382 — 🔴 السجلاتُ: الدفعاتُ فقط · وإصلاحُ ما انكسر سابقاً', () {
    // 🔴 **خطأٌ منّي شُحن إلى الإنتاج ثمّ أُرجع بأمر المالك.**
    //
    //   في م380/هـ أظهرتُ «أصلَ الدَّين» في قائمة الزيارات ظنّاً أنّه
    //   يُغلق فجوةَ الـ1,250. وأظهرت الحزمةُ 2308 عندَ المالك أنّني:
    //     • أظهرتُ **الصفَّ الخطأ**: دَينَ تركيبةٍ بـ3,000 **ومعه دفعتاه**
    //       (1,000 و2,000) ⇒ **ازدواجُ العدّ الذي زعمتُ أنّي أحرسه**.
    //     • ولم أُظهر الـ1,250 المطلوبة.
    //
    //   **وجذرُ عطبي**: قرأتُ `row['debtId']` — وهو **فارغٌ في أصل
    //   الدَّين**؛ فالربطُ من جهة الدَّين (`d['prostheticId'] == e['id']`)
    //   لا من جهة الصفّ. ومرّرتُ `debts` إلى دالّتي **ولم أستعملها**.
    //   ⇒ درسٌ: **بارامترٌ مُمرَّرٌ ولا يُستعمل = علامةُ خطرٍ**، لا زينة.
    //
    //   **وقرارُ المالك**: «بالسجلات تظهر الدفعاتُ فقط».

    String live(String p) => File(p)
        .readAsLinesSync()
        .where((l) {
          final t = l.trimLeft();
          return !t.startsWith('//') && !t.startsWith('///');
        })
        .join('\n');

    test('القائمةُ الحقيقيةُ تستهلك الصفحات لا تاريخاً كاملاً', () {
      final screen = live('lib/features/patients/patient_profile_screen.dart');
      final list = live('lib/features/patients/patient_visits_list.dart');
      final start = screen.indexOf('PatientVisitsList(');
      expect(start, greaterThanOrEqualTo(0), reason: 'مستهلك الصفحة في الملف');
      final end = screen.indexOf('SliverPadding(', start);
      expect(end, greaterThan(start), reason: 'حدود استدعاء القائمة الفعلية');
      final wiring = screen.substring(start, end);
      expect(wiring, contains('items: visitPageSession?.items'));
      expect(wiring, contains('onMore: _loadMoreProfileVisits'));
      expect(wiring, contains('_recordRowCard('));
      expect(wiring, isNot(contains('allEntries')));
      expect(screen.contains('showDebtOrigin'), isFalse,
          reason: 'قرار المالك يمنع عودة قاعدة عرض أصل الدين الملغاة');
      final reads = live('lib/features/patients/patient_profile_reads.dart');
      final readerStart = reads.indexOf('PatientVisitPage readVisitPage(');
      expect(readerStart, greaterThanOrEqualTo(0));
      final readerEnd = reads.indexOf('readVisitContexts(', readerStart);
      expect(readerEnd, greaterThan(readerStart));
      expect(
        reads.substring(readerStart, readerEnd),
        contains('repos.patientReads.readVisitPage(scope, cursor: cursor)'),
      );
      expect(list, contains('SliverChildBuilderDelegate'));
      expect(list, contains('ValueKey<PatientVisitKey>(visitKey)'));
    });

    test('readVisitPage يستبعد أصول الديون ويبقي الدفعات بما فيها دين التركيبة', () {
      const ownerUid = 'm380-visit-owner';
      const patientId = 'm380-visit-patient';
      const patientName = 'مريض صفحة الزيارة';
      db.setOwnerUid(ownerUid);
      repos.patients.upsertLocal({
        'id': patientId,
        'patient_id': patientId,
        'name': patientName,
      });

      repos.records.upsertLocal({
        'id': 'ordinary-record',
        'patient_id': patientId,
        'name': patientName,
        'clinic': cl,
        'date': '2026-09-05',
        'amount': 50,
        'service': 'زيارة عادية',
      });
      repos.records.upsertLocal({
        'id': 'record-debt-origin',
        'patient_id': patientId,
        'name': patientName,
        'clinic': cl,
        'date': '2026-09-06',
        'amount': 300,
        'payment': 'دين',
        'isDebt': true,
      });
      repos.debts.upsertLocal({
        'id': 'record-parent-debt',
        'patient_id': patientId,
        'name': patientName,
        'clinic': cl,
        'recordId': 'record-debt-origin',
        'total': 300,
        'remaining': 200,
      });
      repos.records.upsertLocal({
        'id': 'record-payment',
        'patient_id': patientId,
        'name': patientName,
        'clinic': cl,
        'date': '2026-09-07',
        'amount': 100,
        'payment': 'كاش',
        'isDebtPayment': true,
        'debtId': 'record-parent-debt',
      });

      repos.prosthetics.upsertLocal({
        'id': 'prosthetic-debt-origin',
        'patient_id': patientId,
        'name': patientName,
        'clinic': cl,
        'clinic_id': cl,
        'date': '2026-09-08',
        'total': 600,
        'service': 'تركيبة أصل دين',
        'isDebt': true,
      });
      repos.debts.upsertLocal({
        'id': 'prosthetic-parent-debt',
        'patient_id': patientId,
        'name': patientName,
        'clinic': cl,
        'prostheticId': 'prosthetic-debt-origin',
        'total': 600,
        'remaining': 400,
      });
      repos.records.upsertLocal({
        'id': 'prosthetic-payment',
        'patient_id': patientId,
        'name': patientName,
        'clinic': cl,
        'date': '2026-09-09',
        'amount': 200,
        'payment': 'كاش',
        'isDebtPayment': true,
        'debtId': 'prosthetic-parent-debt',
      });
      repos.prosthetics.upsertLocal({
        'id': 'ordinary-prosthetic',
        'patient_id': patientId,
        'name': patientName,
        'clinic': cl,
        'clinic_id': cl,
        'date': '2026-09-10',
        'total': 250,
        'service': 'تركيبة عادية',
      });

      final scope = PatientReadScope(
        databaseIdentity: repos.patientReads.databaseIdentity,
        ownerUid: ownerUid,
        patientId: patientId,
        name: patientName,
        clinic: cl,
        identity: '',
        revision: repos.patientReads.revision,
      );
      final page = repos.patientReads.readVisitPage(scope);

      expect(
        page.items.map((row) => '${row['_kind']}:${row['id']}').toSet(),
        {
          'r:ordinary-record',
          'r:record-payment',
          'r:prosthetic-payment',
          'p:ordinary-prosthetic',
        },
      );
      expect(page.items, hasLength(4));
      expect(page.hasMore, isFalse);
    });

    test('🔴 وإصلاحُ عمود الاسم: صفٌّ كُسر قبل 2308 يصير مرئياً', () {
      // نُحاكي الحالةَ الحقيقيّة: حمولةٌ بالاسم الجديد وعمودٌ بالقديم —
      // وهو ما تُنتجه إعادةُ تسميةٍ وقعت قبل م380.
      repos.records.upsertLocal(
          {'id': 'old1', 'name': 'إيمان مجيحيد', 'clinic': cl, 'amount': 1250});
      // نُفسد العمودَ يدوياً كما كان الواقعُ قبل الإصلاح:
      db.execute(
          "UPDATE records SET patient_name = 'إيمان عبدالحميد' WHERE id = 'old1'");
      expect((repos.records.getByPatient('إيمان مجيحيد') as List), isEmpty,
          reason: 'هذه هي الحالةُ المكسورةُ — والملخّصُ يراها والسجلاتُ لا');

      // الإصلاح: العمودُ يتبع الحمولةَ (منطقُ هجرة م382 نفسُه).
      db.execute("""UPDATE records
         SET patient_name = TRIM(json_extract(data,'\$.name'))
         WHERE data IS NOT NULL
           AND TRIM(COALESCE(json_extract(data,'\$.name'),'')) <> ''
           AND TRIM(COALESCE(patient_name,''))
               <> TRIM(json_extract(data,'\$.name'));""");

      expect((repos.records.getByPatient('إيمان مجيحيد') as List), hasLength(1),
          reason: '🔴 بعد الإصلاح تظهر الـ1,250 في سجلات المريضة');
      expect(repos.records.getById('old1')?['amount'], 1250,
          reason: '🔴 والمبلغُ لم يُمسّ — الإصلاحُ عمودُ بحثٍ لا حساب');
    });

    test('🔴 والهجرةُ موجودةٌ بعَلَمٍ يمنع تكرارَها', () {
      final m = live('lib/data/db/migrations.dart');
      expect(m, contains('MigrationFlags.phase382'));
      expect(m, contains('queue_patients'),
          reason: 'الجداولُ الستّةُ كلُّها — ونسيانُ واحدٍ يترك صفوفَه مكسورة');
      final sc = live('lib/data/db/schema_sql.dart');
      expect(sc, contains('phase382_patient_name_column_repaired'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م380/د — حارسُ مصدرٍ: التغطيةُ والإخبارُ بالعدد', () {
    String live(String p) => File(p)
        .readAsLinesSync()
        .where((l) {
          final t = l.trimLeft();
          return !t.startsWith('//') && !t.startsWith('///');
        })
        .join('\n');

    test('🔴 المسحُ يغطّي الجداولَ الستّةَ كلَّها', () {
      final wrapper = live('lib/features/patients/patients_logic.dart');
      expect(wrapper, contains('renamePatientIdentity('));
      final src = live('lib/features/patients/patient_identity_guard.dart');
      expect(src, contains('for (final t in identityLinkedTables)'));
      expect(src, contains('identityRepo(repos, t).upsertLocal('));
      for (final t in [
        "'records' => repos.records",
        "'prosthetics' => repos.prosthetics",
        "'debts' => repos.debts",
        "'appointments' => repos.appointments",
        "'xrays' => repos.xrays",
        "'queue' => repos.queue",
      ]) {
        expect(src, contains(t),
            reason: '🔴 جدولٌ خارجَ المسح = بياناتٌ تُيتَّم في كلِّ تسمية: $t');
      }
    });

    test('🔴 وخطةُ العلاج والبطاقةُ الطبيةُ تُهاجران (ذكرهما المالك)', () {
      final wrapper = live('lib/features/patients/patients_logic.dart');
      expect(wrapper, contains('renamePatientIdentity('));
      final src = live('lib/features/patients/patient_identity_guard.dart');
      expect(src, contains('treatmentPlans'));
      expect(src, contains('patientMedical'));
      expect(src, contains("valuesWithPrefix('tp:')"));
      expect(src, contains('repos.settings.set(e.value, planRows[e.key])'));
      expect(src, contains('repos.settings.softDelete(e.key)'));
    });

    test('phone reports actual child count; rejection exits before success/navigation', () {
      final src = live('lib/features/patients/patient_profile_screen.dart');
      final start = src.indexOf('late final CascadeResult res;');
      expect(start, greaterThanOrEqualTo(0));
      final end = src.indexOf('Future<void> _deletePatient()', start);
      expect(end, greaterThan(start));
      final handler = src.substring(start, end);
      final rejected = RegExp(r'if \(res\.blocked\)\s*\{([^}]*\$\{res\.message\}[^}]*)\}')
          .firstMatch(handler);
      expect(rejected, isNotNull,
          reason: 'Blocked result must surface its reason, not report success');
      expect(rejected!.group(1), contains('_snackMsg('));
      expect(rejected.group(1), contains('return;'));
      for (final action in ['patientsRevProvider', 'configRevProvider',
        'pushReplacement(', r'(${res.rows} صفاً)']) {
        expect(handler.indexOf(action), greaterThan(rejected.end),
            reason: '$action must only run after the rejection guard');
      }
      expect(handler, contains('res.skippedNoPhone > 0'));
      expect(handler, contains(r'${res.skippedNoPhone}'));
      expect(handler, isNot(contains(r'(${res.touched} صفاً)')),
          reason: 'Configuration writes are not child rows');
    });

    test('missing exact source rejects with zero rows and zero writes', () {
      repos.patients.upsertLocal({'id': 'kept', 'name': 'kept',
        'phone': '0911', 'file_code': '150AB'});
      repos.records.upsertLocal({'id': 'r-kept', 'patient_id': 'kept',
        'name': 'kept', 'phone': '0911', 'amount': 100, 'clinic': cl});
      final beforePatients = repos.patients.getAll();
      final beforeRecords = repos.records.getAll();
      final writes = db.queryFirst('SELECT total_changes() AS n')!['n'];
      final res = editPatientCascadeDetailed(repos,
          origName: 'kept', newName: 'changed', sourcePatientId: 'missing',
          sourcePhone: '0911');
      expect(res.blocked, isTrue);
      expect(res.message.trim(), isNotEmpty);
      expect(res.rows, 0);
      expect(res.touched, 0);
      expect(repos.patients.getAll(), beforePatients);
      expect(repos.records.getAll(), beforeRecords);
      expect(db.queryFirst('SELECT total_changes() AS n')!['n'], writes);
    });

    test('empty registry file can rename truthfully with zero child rows', () {
      repos.patients.upsertLocal({'id': 'empty', 'name': 'empty',
        'phone': '0911', 'file_code': '150AB'});
      final res = editPatientCascadeDetailed(repos,
          origName: 'empty', newName: 'renamed empty', sourcePatientId: 'empty',
          sourcePhone: '0911');
      expect(res.blocked, isFalse);
      expect(res.rows, 0,
          reason: 'A renamed patient card does not invent a child record');
      expect(repos.patients.getById(res.destinationPatientId)?['name'],
          'renamed empty');
      expect(repos.patients.getById(res.destinationPatientId)?['file_code'],
          '150AB');
      expect(repos.records.getAll(), isEmpty);
    });
  });
}
