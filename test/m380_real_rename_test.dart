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
    show editPatientCascade, editPatientCascadeDetailed, showDebtOrigin;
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
  group('م380/هـ — 🔴 الدَّينُ المسدَّدُ يظهر، وبلا ازدواجِ عدّ', () {
    // بلاغُ «إيمان»: الترويسةُ 4,250 والسجلاتُ المعروضةُ 3,000 ⇒ 1,250
    // محسوبةٌ ولا تُرى. وقرارُ المالك: الخيار «أ» — تظهر في الزيارات.

    test('🔴 دَينٌ مسدَّدٌ بلا صفِّ دفعةٍ ⇒ **يُعرض**', () {
      final origin = {
        'id': 'rec1',
        'name': 'إيمان',
        'amount': 1250,
        'isDebt': 1,
        'debtId': 'd1',
      };
      final debts = [
        {'id': 'd1', 'recordId': 'rec1', 'status': 'paid'},
      ];
      expect(showDebtOrigin(origin, debts, [origin]), isTrue,
          reason: '🔴 هذا هو الـ1,250 المفقودة: كانت تختفي من الزيارات '
              '(أصلُ دَين) ومن قسم الديون (مسدَّدة) بينما تحسبها الترويسة.');
    });

    test('🔴 ودَينٌ **له صفُّ دفعةٍ** ⇒ يبقى مخفياً (منعُ ازدواجِ العدّ)', () {
      // 🔴 أخطرُ ما يحرسه هذا الملفّ: دَينُ تركيبةٍ له «دفعة 1» و«دفعة 2»
      //   معروضتان؛ فلو عُرض أصلُه أيضاً لصار مجموعُ ما يراه المالكُ
      //   **أكبرَ من الترويسة** — وذلك أسوأُ من الاختفاء، لأنّه يجعله
      //   يشكّ في أرقامه كلِّها.
      final origin = {
        'id': 'pr1',
        'name': 'إيمان',
        'total': 3000,
        'isDebt': 1,
        'debtId': 'd2',
      };
      final pay1 = {
        'id': 'p1', 'name': 'إيمان', 'amount': 1000,
        'isDebtPayment': 1, 'debtId': 'd2',
      };
      final pay2 = {
        'id': 'p2', 'name': 'إيمان', 'amount': 2000,
        'isDebtPayment': 1, 'debtId': 'd2',
      };
      final debts = [
        {'id': 'd2', 'prostheticId': 'pr1', 'status': 'paid'},
      ];
      expect(showDebtOrigin(origin, debts, [origin, pay1, pay2]), isFalse,
          reason: '🔴 الدفعتان تُعرضان — فعرضُ الأصلِ معهما يُضاعف 3,000');
      expect(showDebtOrigin(pay1, debts, [origin, pay1, pay2]), isTrue,
          reason: 'والدفعاتُ نفسُها تُعرض كما كانت');
    });

    test('وصفٌّ عاديٌّ (ليس أصلَ دَين) يُعرض كما كان — لا انحدار', () {
      final plain = {'id': 'r9', 'name': 'إيمان', 'amount': 500};
      expect(showDebtOrigin(plain, const [], [plain]), isTrue);
    });

    test('🔴 ودَينٌ **قائمٌ** بلا دفعاتٍ يُعرض أيضاً — فلا يختفي مالٌ', () {
      // الاختفاءُ لم يكن مقصوراً على المسدَّد: أيُّ أصلِ دَينٍ بلا صفِّ
      // دفعةٍ كان يغيب عن الزيارات. والقائمُ يظهر في قسم الديون فلا يُفقد
      // تماماً — لكن ظهورَه في الزيارات يجعل المجموعَ المرئيَّ = الترويسة.
      final origin = {
        'id': 'rec2', 'name': 'إيمان', 'amount': 700,
        'isDebt': 1, 'debtId': 'd3',
      };
      final debts = [
        {'id': 'd3', 'recordId': 'rec2', 'status': 'open'},
      ];
      expect(showDebtOrigin(origin, debts, [origin]), isTrue);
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
      final src = live('lib/features/patients/patients_logic.dart');
      for (final t in [
        'repos.records.upsertLocal',
        'repos.prosthetics.upsertLocal',
        'repos.debts.upsertLocal',
        'repos.appointments.upsertLocal',
        'repos.xrays.upsertLocal',
        'repos.queue.upsertLocal',
      ]) {
        expect(src, contains(t),
            reason: '🔴 جدولٌ خارجَ المسح = بياناتٌ تُيتَّم في كلِّ تسمية: $t');
      }
    });

    test('🔴 وخطةُ العلاج والبطاقةُ الطبيةُ تُهاجران (ذكرهما المالك)', () {
      final src = live('lib/features/patients/patients_logic.dart');
      expect(src, contains('treatmentPlans'));
      expect(src, contains('patientMedical'));
      expect(src, contains('TreatmentPlanStore'));
    });

    test('🔴 والهاتفُ يُخبر بالعدد ويشرح الصفر', () {
      final src = live('lib/features/patients/patient_profile_screen.dart');
      expect(src, contains(r'(${res.rows} صفاً)'),
          reason: '🔴 «تم» بلا عددٍ أخفى عن المالك أنّ صفراً نُقل');
      expect(src, contains('لم يُنقل أيُّ سجلّ'),
          reason: '🔴 وصفرٌ بلا شرحٍ = إخفاقٌ صامت. القاعدةُ: كلُّ إخفاقٍ '
              'يقول ما العمل.');
    });
  });
}
