/// م383 — البحثُ برقمِ الملفّ: ما يُحرَس هنا هو **ألّا يُفتح ملفٌّ خاطئ**.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_lookup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m383_lk_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  void seed(String name, String? code) => repos.patients
      .upsertLocal({'id': name, 'name': name, 'file_code': ?code});

  FileCodeLookupResult look(String? q) => lookupFileCode(repos.patients, q);

  group('م383 — تمييزُ ما ليس رقماً', () {
    test('اسمٌ عربيٌّ يُترك لبحث الأسماء', () {
      seed('سعاد', '102AB');
      expect(look('سعاد').kind, FileCodeLookupKind.notACode);
    });

    test('رقمٌ بلا لاحقة ليس رقمَ ملفّ', () {
      expect(look('102').kind, FileCodeLookupKind.notACode);
    });

    test('الفارغُ والفراغُ وnull', () {
      for (final q in [null, '', '   ']) {
        expect(look(q).kind, FileCodeLookupKind.notACode, reason: '$q');
      }
    });

    test('🔴 «ليس رقماً» تختلف عن «لا يوجد» — والفرقُ يُغيّر الرسالة', () {
      expect(fileCodeLookupMessage(look('سعاد')),
          isNot(fileCodeLookupMessage(look('999ZZ'))));
    });
  });

  group('م383 — المطابقةُ التامّة', () {
    setUp(() {
      seed('أحمد', '102AB');
      seed('خالد', '1102AB');
      seed('منى', null);
    });

    test('يجد المريضَ الصحيح', () {
      final r = look('102AB');
      expect(r.kind, FileCodeLookupKind.one);
      expect(r.soleName, 'أحمد');
      expect(r.code, '102AB');
    });

    test('🔴 لا يقارب: 102AB لا يفتح 1102AB', () {
      expect(look('102AB').soleName, 'أحمد');
      expect(look('1102AB').soleName, 'خالد');
    });

    test('يقبل المكتوبَ بأشكاله (لوحةٌ عربيةٌ · شرطات · حروفٌ صغيرة)', () {
      for (final q in ['102ab', ' 102-AB ', '١٠٢AB', 'DENT:102AB']) {
        expect(look(q).soleName, 'أحمد', reason: q);
      }
    });

    test('رقمٌ لا يطابق أحداً', () {
      final r = look('999ZZ');
      expect(r.kind, FileCodeLookupKind.none);
      expect(r.code, '999ZZ');
      expect(r.names, isEmpty);
    });

    test('المحذوفُ لا يُفتح', () {
      repos.patients.updateLocal('أحمد', {'_deleted': 1});
      expect(look('102AB').kind, FileCodeLookupKind.none);
    });
  });

  group('م383 — 🔴 التعارضُ يُعرض ولا يُحسم', () {
    setUp(() {
      seed('فاطمة', '200AB');
      seed('نورة', '200AB');
    });

    test('رقمٌ لمريضين يعطي many لا one', () {
      final r = look('200AB');
      expect(r.kind, FileCodeLookupKind.many);
      expect(r.rows.length, 2);
    });

    test('🔴 soleName يعيد null عند التعارض — لا يمكن فتحُ «الأوّل» بالخطأ', () {
      expect(look('200AB').soleName, isNull);
    });

    test('كلا الاسمين معروضان للاختيار', () {
      expect(look('200AB').names, containsAll(['فاطمة', 'نورة']));
    });

    test('الرسالةُ تُنبّه ولا تدّعي ملفاً بعينه', () {
      final m = fileCodeLookupMessage(look('200AB'));
      expect(m, contains('أكثر من مريض'));
      expect(m, isNot(contains('فاطمة')));
      expect(m, isNot(contains('نورة')));
    });
  });

  group('م383 — كلُّ رسالةٍ تعطي مخرجاً', () {
    setUp(() {
      seed('أحمد', '102AB');
      seed('أ', '200AB');
      seed('ب', '200AB');
    });

    test('🔴 لا رسالةَ فارغةٍ في أيِّ حالة', () {
      for (final q in ['سعاد', '999ZZ', '102AB', '200AB']) {
        final m = fileCodeLookupMessage(look(q));
        expect(m.trim(), isNotEmpty, reason: q);
        expect(m.length, greaterThan(10), reason: q);
      }
    });

    test('🔴 «لا يوجد» تعطي مخرجاً — لا تقول «غير موجود» فقط', () {
      // 🔴 **تصحيحُ ادّعاءٍ في م384، لا إضعافُ اختبار.**
      //
      //  كان هذا الفحصُ يشترط أن تذكر رسالةُ `none` **المزامنةَ** — وكان
      //  صحيحاً وقتَه: البحثُ محليٌّ بحتٌ، فـ«لا مطابقَ محلياً» احتمالٌ لا
      //  جزم، والتحفُّظُ («لعلّه على جهازٍ آخرَ لم يُزامن») واجبٌ فيه.
      //
      //  وم384 يسأل الخادمَ فعلاً (هجرة 0097). فصارت `none` تعني **سُئل
      //  الحسابُ كلُّه وأجاب أنّه لا يعرفه** — والتحفُّظُ انتقل إلى حالتَيه
      //  الصحيحتَين: `onServer` (موجودٌ ولم يصل) و`unreachable` (لم نستطع
      //  السؤال). فبقاءُ ذكرِ المزامنة في `none` صار **تحفُّظاً في غير
      //  موضعه** يُشكّك المستخدمَ في جوابٍ قاطع.
      //
      //  والشرطُ الجوهريُّ باقٍ ومُشدَّد: لكلِّ حالةٍ **مخرجٌ**، والتحفُّظُ
      //  موجودٌ حيث يصدق.
      final m = fileCodeLookupMessage(look('999ZZ'));
      expect(m, contains('أنشئ'), reason: 'المخرجُ الفعليُّ باقٍ');
      expect(m, contains('السحابة'),
          reason: '🔴 الجزمُ يجب أن يُخبر أنّ الحسابَ كلَّه سُئل لا الجهازَ');

      // والتحفُّظُ حيث يصدق — لا في الجواب القاطع.
      for (final k in const [
        FileCodeLookupKind.onServer,
        FileCodeLookupKind.unreachable,
      ]) {
        expect(
          fileCodeLookupMessage(
              FileCodeLookupResult(k, code: '999ZZ', serverNames: const ['س'])),
          contains(k == FileCodeLookupKind.onServer ? 'المزامنة' : 'الاتصال'),
          reason: 'الحالة $k بلا تحفُّظٍ ولا مخرج',
        );
      }
    });

    test('«ليس رقماً» تعلّم الصيغةَ الصحيحة', () {
      expect(fileCodeLookupMessage(look('سعاد')), contains('102AB'));
    });

    test('التعارضُ يعطي المخرجَ: اختر بنفسك', () {
      expect(fileCodeLookupMessage(look('200AB')), contains('اختر'));
    });
  });
}
