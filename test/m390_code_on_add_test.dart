/// ============================================================================
///  اختبارات م390 — رقمُ الملفِّ يُرى قبل الحفظ · ورسائلُ صادقة
/// ============================================================================
///
///  ثلاثةُ بلاغاتٍ من المالك بصور:
///   ① ملفّان جديدان **لا يُظهران سطرَ رقم الملفّ إطلاقاً** — والقياسُ على
///     الخادم أظهر أنّ لهما رقمَين فعلاً؛ الشاشةُ لا تراهما.
///   ② الشاشةُ تكتب «ملفات بلا رقم: 1010» ثمّ «كل الملفات لها أرقام».
///   ③ زرُّ منحِ الرقم يقول «تعذّر الحفظ — تحقق من مساحة الجهاز» وهو سببٌ
///     خاطئٌ بلا مخرج.
///  ومطلبٌ جديد: مربّعُ رقمِ ملفٍّ في الإضافة والزيارة السريعة، تلقائيٌّ
///  قابلٌ للتعديل، يُرى **قبل** الإضافة.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_duplicates.dart'
    show sweepMessage;
import 'package:dental_clinic_flutter/features/patients/file_code_field.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m390_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  void expire() => db.execute(
        'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
        "VALUES ('license.cache', ?, datetime('now'))",
        [
          jsonEncode({
            'enforce': true,
            'status': 'expired',
            'expires_at': DateTime.now()
                .subtract(const Duration(days: 2))
                .toIso8601String(),
            'features': const <String, Object?>{},
          })
        ],
      );

  // ══════════════════════════════════════════════════════════════════════
  group('م390/أ — 🔴 صفُّ المريض يُقرأ بهويّته لا باسمه وحدَه', () {
    test('🔴 صفٌّ بمفتاحِ هاتفٍ يُعثر عليه — وبالاسمِ وحدَه لا يُعثر', () {
      // ══════════════════════════════════════════════════════════════════
      //  هذا هو البلاغُ حرفياً: ملفّان جديدان بلا سطرِ رقمٍ إطلاقاً. والقياسُ
      //  على الخادم: الصفّان **لهما رقمان**، ومفتاحُهما `p:<هاتف>:<اسم>`.
      //  فالشاشةُ كانت تقرأ `getById(name)` ⇒ `null` ⇒ لا سطرَ ولا خيار.
      // ══════════════════════════════════════════════════════════════════
      db.execute(
          'INSERT INTO patients(id, name, phone, file_code, _deleted) '
          "VALUES ('p:0911234:حسام','حسام','0911234','150AB',0)");

      // الطريقةُ القديمة (بالاسم وحدَه) — تُثبَّت هنا لأنها **سببُ البلاغ**.
      expect(repos.patients.getById('حسام'), isNull,
          reason: 'لو صار غيرَ فارغٍ فقد تغيّرت بنيةُ المفاتيح — راجع');

      final row = patientRowFor(repos, name: 'حسام', phone: '0911234');
      expect(row, isNotNull, reason: '🔴 الشاشةُ لا ترى صفَّ المريض');
      expect(row?['file_code'], '150AB');
      expect(existingFileCodeFor(repos, name: 'حسام', phone: '0911234'),
          '150AB');
    });

    test('🔴 ويعمل والعلَمُ **مشتغلٌ** كما في بناء المالك', () {
      // البيئةُ تُطفئ هويّةَ الهاتف و`build_cloud.sh` يُشغّلها ⇒ الحالتان
      //  تُختبَران، وإلا مرَّ عطبٌ لا يظهر إلا على جهازه.
      syncFlags.phoneIdentity = true;
      addTearDown(syncFlags.resetForTest);
      db.execute(
          'INSERT INTO patients(id, name, phone, file_code, _deleted) '
          "VALUES ('p:0911234:حسام','حسام','0911234','152EF',0)");
      expect(existingFileCodeFor(repos, name: 'حسام', phone: '0911234'),
          '152EF');
    });

    test('ويعمل كذلك للصفوفِ المفتاحُها الاسمُ وحدَه', () {
      repos.patients
          .upsertLocal({'id': 'سالم', 'name': 'سالم', 'file_code': '151CD'});
      expect(existingFileCodeFor(repos, name: 'سالم'), '151CD');
      expect(existingFileCodeFor(repos, name: 'سالم', phone: ''), '151CD');
    });

    test('ولا يخترع صفّاً لمن لا صفَّ له', () {
      expect(patientRowFor(repos, name: 'لا-أحد', phone: '099'), isNull);
      expect(existingFileCodeFor(repos, name: 'لا-أحد'), isNull);
      expect(patientRowFor(repos, name: '   '), isNull);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م390/ب — المرشَّحُ يُعرض ولا يُكتب', () {
    test('🔴 عرضُ المرشَّحِ لا يحجزه في القاعدة', () {
      // لو حُجز عند فتحِ النموذج لتقطّعت الأرقامُ كلَّما أُغلق بلا حفظ.
      final before = repos.patients.getAll().length;
      final c1 = nextFreeFileCode(repos, fingerprint: 'dev-1');
      final c2 = nextFreeFileCode(repos, fingerprint: 'dev-1');
      expect(c1, isNotEmpty);
      expect(c2, c1, reason: '🔴 المرشَّحُ تغيّر ⇒ رقمٌ حُجز بمجرّد العرض');
      expect(repos.patients.getAll().length, before);
      expect(repos.patients.fileCodeTaken(c1), isFalse);
    });

    test('ويقفز فوق المأخوذ', () {
      repos.patients
          .upsertLocal({'id': 'أ', 'name': 'أ', 'file_code': '100AB'});
      final c = nextFreeFileCode(repos, fingerprint: 'dev-1');
      expect(c, isNot('100AB'));
      expect(repos.patients.fileCodeTaken(c), isFalse);
    });

    test('🔴 ومَن له رقمٌ يُعرض رقمُه هو لا مرشَّحٌ جديد', () {
      // وإلا رأى المالكُ رقماً غيرَ رقمِ بطاقةِ مريضِه فظنَّ أنه سيتغيّر.
      repos.patients.upsertLocal(
          {'id': 'سالم', 'name': 'سالم', 'file_code': '150AB'});
      expect(
        suggestedFileCode(repos, name: 'سالم', fingerprint: 'dev-1'),
        '150AB',
      );
    });

    test('ولمن لا رقمَ له يُعرض المرشَّح', () {
      repos.patients.upsertLocal({'id': 'هدى', 'name': 'هدى'});
      final s = suggestedFileCode(repos, name: 'هدى', fingerprint: 'dev-1');
      expect(parseFileCode(s), isNotNull);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م390/ج — التثبيتُ بعد الحفظ', () {
    test('يُثبّت المرشَّحَ على الصفِّ الذي أنشأه الحفظ', () {
      repos.patients.upsertLocal({'id': 'هدى', 'name': 'هدى'});
      final out = applyFileCodeAfterSave(repos,
          name: 'هدى', typed: '150AB', edited: false, fingerprint: 'dev-1');
      expect(out.code, '150AB');
      expect(out.message, isEmpty);
      expect(repos.patients.getById('هدى')?['file_code'], '150AB');
    });

    test('🔴 ويصل الصفَّ المفتاحُ بهاتفٍ لا الاسمِ وحدَه', () {
      db.execute('INSERT INTO patients(id, name, phone, _deleted) '
          "VALUES ('p:0911234:حسام','حسام','0911234',0)");
      final out = applyFileCodeAfterSave(repos,
          name: 'حسام',
          phone: '0911234',
          typed: '160AB',
          edited: false,
          fingerprint: 'dev-1');
      expect(out.code, '160AB');
      expect(repos.patients.getById('p:0911234:حسام')?['file_code'], '160AB');
    });

    test('🔴 مرشَّحٌ سبقه غيرُه: يُستبدل **بلا سؤال** لكن يُعلَن الرقمُ الفعليّ',
        () {
      // ══════════════════════════════════════════════════════════════════
      //  🔴 **تصحيحُ قرارٍ منّي كشفه هذا الاختبارُ نفسُه.** كتبتُه أوّلاً
      //  يشترط رسالةً **فارغةً** بحجّةِ «لا يُزعج بما لم يطلبه». والحجّةُ
      //  ناقصة: المستخدمُ **رأى الرقمَ في الحقلِ قبل الحفظ**، فلو تغيّر
      //  بلا كلمةٍ لطبع بطاقةً برقمٍ لا يفتح الملفّ — وهو بعينه العطبُ
      //  الذي تحرسه هذه الحزمةُ كلُّها.
      //  ⇒ الاستبدالُ يقع بلا سؤال (فهو لم يطلب رقماً بعينه)، **والنتيجةُ
      //   تُعلَن** لأنه رآها.
      // ══════════════════════════════════════════════════════════════════
      repos.patients
          .upsertLocal({'id': 'أ', 'name': 'أ', 'file_code': '150AB'});
      repos.patients.upsertLocal({'id': 'ب', 'name': 'ب'});
      final out = applyFileCodeAfterSave(repos,
          name: 'ب', typed: '150AB', edited: false, fingerprint: 'dev-1');
      expect(out.code, isNot('150AB'));
      expect(out.message, contains(out.code),
          reason: '🔴 تغيّر الرقمُ الذي رآه ولم يُخبَر ⇒ بطاقةٌ خاطئة');
      expect(out.message, startsWith('حُفظت الزيارة'));
      expect(repos.patients.getById('ب')?['file_code'], out.code);
      expect(repos.patients.getById('أ')?['file_code'], '150AB');
    });

    test('🔴 لكنّ رقماً **كتبه بيده** ومأخوذاً يُخبَر به ولا يُبدَّل صمتاً', () {
      repos.patients
          .upsertLocal({'id': 'أ', 'name': 'أ', 'file_code': '150AB'});
      repos.patients.upsertLocal({'id': 'ب', 'name': 'ب'});
      final out = applyFileCodeAfterSave(repos,
          name: 'ب', typed: '150AB', edited: true, fingerprint: 'dev-1');
      expect(out.message, contains('مأخوذ'));
      expect(out.message, contains('ابحث'), reason: 'رفضٌ بلا مخرج');
      expect('${repos.patients.getById('ب')?['file_code'] ?? ''}', '',
          reason: '🔴 كُتب رقمٌ مأخوذٌ ⇒ رقمٌ يفتح ملفَّين');
    });

    test('🔴 والزيارةُ تُحفظ دائماً — الرسالةُ تبدأ بذلك لا بالفشل', () {
      // قاعدةٌ عمليّة: لا يُوقَف حفظُ زيارةٍ لأجل رقمِ ملفّ.
      repos.patients
          .upsertLocal({'id': 'أ', 'name': 'أ', 'file_code': '150AB'});
      repos.patients.upsertLocal({'id': 'ب', 'name': 'ب'});
      final out = applyFileCodeAfterSave(repos,
          name: 'ب', typed: '150AB', edited: true, fingerprint: 'dev-1');
      expect(out.message, startsWith('حُفظت الزيارة'));
    });

    test('صيغةٌ خاطئةٌ كتبها بيده تُخبَر، وغيرُ المعدَّلةِ تُتجاهل', () {
      repos.patients.upsertLocal({'id': 'ب', 'name': 'ب'});
      expect(
        applyFileCodeAfterSave(repos,
                name: 'ب', typed: 'abc', edited: true, fingerprint: 'dev-1')
            .message,
        contains('102AB'),
      );
      expect(
        applyFileCodeAfterSave(repos,
                name: 'ب', typed: '', edited: false, fingerprint: 'dev-1')
            .message,
        isEmpty,
      );
    });

    test('ورقمُه الحاليُّ نفسُه = لا عملَ ولا رسالة', () {
      repos.patients
          .upsertLocal({'id': 'ب', 'name': 'ب', 'file_code': '150AB'});
      final out = applyFileCodeAfterSave(repos,
          name: 'ب', typed: '150ab', edited: false, fingerprint: 'dev-1');
      expect(out.code, '150AB');
      expect(out.message, isEmpty);
    });

    test('🔴 وضعُ القراءة: تُحفظ الزيارةُ ويُقال السببُ ومخرجُه', () {
      repos.patients.upsertLocal({'id': 'ب', 'name': 'ب'});
      expire();
      final out = applyFileCodeAfterSave(repos,
          name: 'ب', typed: '150AB', edited: true, fingerprint: 'dev-1');
      expect(out.message, contains('جدّد'));
      expect('${repos.patients.getById('ب')?['file_code'] ?? ''}', '');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م390/د — 🔴 لا رسالةَ تناقض ما على الشاشة', () {
    test('🔴 «مُنع» لا يُقال «لا شيء ينتظر» — بلاغُ الصورة', () {
      // ══════════════════════════════════════════════════════════════════
      //  الصورةُ: «ملفات بلا رقم: 1010» وتحتها «كل الملفات لها أرقام — لا
      //  شيء ينتظر». والسببُ أنّ الحصيلةَ كانت رقماً واحداً، والصفرُ يقع في
      //  ثلاثِ حالاتٍ مختلفةٍ تماماً.
      // ══════════════════════════════════════════════════════════════════
      const FileCodeSweep blocked =
          (granted: 0, blocked: 1010, readOnly: false);
      final msg = sweepMessage(blocked, remaining: 1010);
      expect(msg, isNot(contains('لا شيء ينتظر')),
          reason: '🔴 الشاشةُ تناقض عدّادَها');
      expect(msg, contains('1010'));
      expect(msg, contains('فعّلها'), reason: 'حجبٌ بلا مخرج');
    });

    test('ووضعُ القراءة يُقال باسمه', () {
      const FileCodeSweep ro = (granted: 0, blocked: 5, readOnly: true);
      final msg = sweepMessage(ro, remaining: 5);
      expect(msg, contains('جدّد'));
      expect(msg, contains('القراءة'));
      expect(msg, isNot(contains('لا شيء ينتظر')));
    });

    test('ونجاحٌ جزئيٌّ يُقال بشقَّيه', () {
      const FileCodeSweep part =
          (granted: 40, blocked: 60, readOnly: false);
      final msg = sweepMessage(part, remaining: 60);
      expect(msg, contains('40'));
      expect(msg, contains('60'));
    });

    test('ونجاحٌ تامٌّ يُقال «تمّ»', () {
      const FileCodeSweep all = (granted: 40, blocked: 0, readOnly: false);
      expect(sweepMessage(all, remaining: 0), contains('40'));
    });

    test('🔴 وصفرٌ **مع بقاءِ ملفّات** لا يُقال «تمّ» أبداً', () {
      const FileCodeSweep none = (granted: 0, blocked: 0, readOnly: false);
      expect(sweepMessage(none, remaining: 7), isNot(contains('لا شيء ينتظر')));
      expect(sweepMessage(none, remaining: 7), contains('7'));
      // ولا شيءَ ينتظر فعلاً ⇒ تُقال الحقيقة.
      expect(sweepMessage(none, remaining: 0), contains('لا شيء ينتظر'));
    });

    test('🔴 وعيادةٌ غيرُ مفعّلةٍ تُعدّ **عصيّةً** لا «لا شيء ينتظر»', () {
      // ══════════════════════════════════════════════════════════════════
      //  وهذه حالةُ المالك بعينها: خطتُه تسمح بعيادةٍ واحدةٍ مفعّلة، وملفاتُ
      //  العيادة الأخرى لا تُقبل الكتابةُ عليها. فلو لم تُعدّ لعاد التناقضُ
      //  نفسُه: «ملفات بلا رقم: N» فوق «كل الملفات لها أرقام».
      //  (كشفه شاهدٌ سالبٌ لم يسقط: اختباري كان يمرّ بمسارِ وضعِ القراءة
      //   لا بمسارِ الصفِّ العصيّ — وهما فرعان مختلفان.)
      // ══════════════════════════════════════════════════════════════════
      // ملفّان في العيادة غير المفعّلة — **يُبذران قبل تضييق الخطة**.
      //
      // ⚠️ وجدولُ المرضى بلا عمود `clinic` (قِيس: الإدراجُ المباشرُ يسقط
      //  بـ«no column named clinic») — فالعيادةُ تسكن حمولةَ JSON. ⇒ البذرُ
      //  عبر منفذ الكتابة لا بـSQL خامّ، وإلا اختُبرت حالةٌ لا تقع أصلاً.
      // ⚠️ **والترتيبُ لازم**: بذرٌ بعد تضييقِ الخطة يسقط في البذرِ نفسِه
      //  (الحارسُ يصدّه) فلا يصل الاختبارُ إلى ما يقيسه.
      repos.patients.upsertLocal({'id': 'س', 'name': 'س', 'clinic': 'ع2'});
      repos.patients.upsertLocal({'id': 'ص', 'name': 'ص', 'clinic': 'ع2'});

      repos.settings.set('app.config', {
        'clinics': ['ع1', 'ع2'],
      });
      db.execute(
        'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
        "VALUES ('license.cache', ?, datetime('now'))",
        [
          jsonEncode({
            'enforce': true,
            'status': 'active',
            'expires_at':
                DateTime.now().add(const Duration(days: 30)).toIso8601String(),
            'features': {
              'max_clinics': 1,
              'active_clinics': ['ع1'],
            },
          })
        ],
      );


      final out = repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      expect(out.readOnly, isFalse, reason: 'الاشتراكُ نشط');
      expect(out.granted, 0);
      expect(out.blocked, 2,
          reason: '🔴 العصيُّ لا يُعدّ ⇒ صفرُ ممنوحٍ يُقرأ «تمّ»');

      final msg = sweepMessage(out, remaining: 2);
      expect(msg, isNot(contains('لا شيء ينتظر')));
      expect(msg, contains('فعّلها'), reason: 'حجبٌ بلا مخرج');
    });

    test('الاكتساحُ نفسُه يُعلن وضعَ القراءة لا يبتلعه', () {
      for (var i = 0; i < 3; i++) {
        repos.patients.upsertLocal({'id': 'م$i', 'name': 'م$i'});
      }
      expire();
      final out = repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      expect(out.granted, 0);
      expect(out.readOnly, isTrue,
          reason: '🔴 المنعُ يُقرأ «لا شيء ينتظر» فتكذب الشاشة');
      expect(out.blocked, greaterThan(0));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م390/هـ — حرّاسُ المصدر', () {
    const profile = 'lib/features/patients/patient_profile_screen.dart';
    const add = 'lib/features/records/add_record_screen.dart';
    const qv = 'lib/features/patients/quick_visit_sheet.dart';
    const panel = 'lib/features/patients/file_code_duplicates.dart';

    test('🔴 شاشةُ الملفِّ تقرأ الصفَّ بالهويّة لا بالاسم', () {
      final s = liveCode(profile);
      expect(s, contains('patientRowFor(repos, name: name'),
          reason: '🔴 عودةُ القراءةِ بالاسم ⇒ يختفي سطرُ الرقم مرّةً أخرى');
      expect(s.contains('final patient = repos.patients.getById(name);'),
          isFalse);
    });

    test('🔴 ورسالةُ «مساحة الجهاز» الكاذبةُ نُزعت', () {
      final s = liveCode(profile);
      expect(s.contains('تعذّر حفظ رقم الملف — تحقق من مساحة الجهاز'), isFalse,
          reason: '🔴 سببٌ خاطئٌ بلا مخرج — بلّغ عنه المالكُ بصورة');
      expect(s, contains('ClinicReadonlyException'));
      expect(s, contains('SubscriptionReadOnlyException'));
    });

    test('🔴 والمربّعُ مركَّبٌ في **المنصّتين** من نموذج الإضافة', () {
      final s = liveCode(add);
      // 🔴 **ثلاثةُ مواضعَ بعد م392** ولكلٍّ مسلكُه: ترويسةُ الورقة
      //  المضغوطة (الهاتف) · التخطيطُ غيرُ المضغوط · وصفُّ الهويّة على
      //  المكتب. ونقصانُ أيٍّ منها يعني مسلكاً فقد الميزةَ بصمت.
      final n = 'FileCodeBox('.allMatches(s).length;
      expect(n, 3,
          reason: '🔴 مسلكٌ فقد مربّعَ الرقم — تحقّقُ م240 (وُجد $n)');
      expect(s, contains("Key('rec-file-code')"));
    });

    test('🔴 وفي الزيارة السريعة أيضاً', () {
      final s = liveCode(qv);
      expect(s, contains('FileCodeBox('));
      expect(s, contains("Key('qv-file-code')"));
    });

    test('🔴 والتثبيتُ **بعد** الحفظ لا قبله — في المسلكين', () {
      for (final f in [add, qv]) {
        final s = liveCode(f);
        final save = s.indexOf('saveNewRecord(');
        final apply = s.indexOf('applyFileCodeAfterSave(');
        expect(save, greaterThan(-1), reason: f);
        expect(apply, greaterThan(-1), reason: '🔴 لا تثبيتَ في $f');
        expect(save, lessThan(apply),
            reason: '🔴 يُثبَّت الرقمُ قبل حفظِ الزيارة ⇒ رقمٌ لزيارةٍ لم تُحفظ');
      }
    });

    test('🔴 ولا يُعرض المربّعُ عند **تعديل** سجلٍّ قائم', () {
      // تعديلُ زيارةٍ ليس إنشاءَ ملفّ — وعرضُه هناك يوهم بترقيمٍ جديد.
      final s = liveCode(add);
      expect(s, contains('if (widget.editEntry == null) ...['));
    });

    test('واللوحةُ تبني رسالتَها على الحصيلة لا على رقمٍ واحد', () {
      expect(liveCode(panel), contains('sweepMessage(out, remaining:'));
    });
  });
}
