/// اختبارات م414 — صدق الإعدادات: حالة أرقام الملفات.
///
/// الجذور المقيسة على المصدر:
///  ١) «بلا رقم» كان `trim().isEmpty` — يبتلع الرقمَ غير الصالح والقديم.
///  ٢) فشل القراءة يُبتلع فيبقى العدد صفراً ⇒ «كل الملفات لها أرقام» كاذبة.
///  ٣) القياس مرّة واحدة عند الفتح — لا loading/error/data صريحة.
///
/// كل شاهد سالب يُثبت الجذر بالتجربة قبل الإصلاح، ثم يُقلَب أخضر به.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_duplicates.dart'
    show FileCodesSection;
import 'package:dental_clinic_flutter/features/patients/file_code_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  group('م414/أ — نموذج حالة رقم الملف الموحّد', () {
    test('يصنّف NULL وفارغاً ومسافات «فارغة» — لا رقمَ صالحاً بينها', () {
      for (final raw in [null, '', '   ', '\t']) {
        expect(
          classifyFileCode(raw),
          FileCodeState.empty,
          reason: '«$raw» فراغٌ صرفٌ لا رقم',
        );
      }
    });

    test('الرقم الصالح «صالح» — بصيغه المقبولة كلها', () {
      for (final raw in ['102AB', '100cd', 'DENT:١٥٠-ab', ' 150AB ']) {
        expect(
          classifyFileCode(raw),
          FileCodeState.valid,
          reason: '«$raw» رقمٌ صالح',
        );
      }
    });

    test('🔴 الرقم غير الصالح غير الفارغ «قديم/ملتبس» — لا يُحسب فارغاً', () {
      // الجذر: trim().isEmpty كان يعامل «invalid» كملف مرقّم فيصمت عنه.
      for (final raw in ['invalid', '12', 'AB', '0']) {
        expect(
          classifyFileCode(raw),
          FileCodeState.legacy,
          reason: '«$raw» غير فارغ لكنه ليس رقم ملف صالحاً — يُعرض للمراجعة',
        );
      }
    });
  });

  group('م414/ب — صدق العدّ: لا «الكل مرقّم» كاذبة', () {
    test('الحصيلة تفرّق الفارغ عن القديم عن الصالح', () {
      final tally = tallyFileCodes([
        {'file_code': null},
        {'file_code': ''},
        {'file_code': '102AB'},
        {'file_code': 'invalid'},
        {'file_code': '  '},
      ]);
      expect(tally.valid, 1);
      expect(tally.empty, 3, reason: 'NULL وفارغ ومسافات كلها فراغ');
      expect(tally.legacy, 1, reason: 'invalid غير فارغ — يُعرض للمراجعة');
    });

    test('🔴 فشل القراءة ليس «صفر ناقص» — حالة خطأ صريحة', () {
      // الجذر: catch(_) أبقى الصفر ⇒ «كل الملفات لها أرقام» بعد فشل القراءة.
      final r = fileCodeReport(failWith: true);
      expect(
        r.kind,
        FileCodeReportKind.error,
        reason: 'تعذّر القراءة حالةٌ معلنة لا صفرٌ كاذب',
      );
      expect(r.tally, isNull, reason: 'لا أرقام عند تعذّر القراءة');
    });

    test('القراءة الناجحة تعيد data صريحة حتى لو كلها مرقّمة', () {
      final r = fileCodeReport(
        rows: [
          {'file_code': '102AB'},
        ],
      );
      expect(r.kind, FileCodeReportKind.data);
      expect(r.tally!.valid, 1);
      expect(r.tally!.empty, 0);
    });
  });
  group('م414/ج — الواجهة تعرض loading ثم data صريحتين', () {
    testWidgets('القسم يعرض العدد الحقيقي بعد القياس، لا صفراً كاذباً', (
      tester,
    ) async {
      final tmp = Directory.systemTemp.createTempSync('m414ui_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final c = ProviderContainer(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
      );
      addTearDown(c.dispose);
      // ملفان: واحد مرقّم وواحد بلا رقم.
      c.read(reposProvider).patients.upsertLocal({
        'id': 'p:911111111:أحمد',
        'patient_id': 'p:911111111:أحمد',
        'name': 'أحمد',
        'phone': '0911111111',
        'file_code': '102AB',
      });
      c.read(reposProvider).patients.upsertLocal({
        'id': 'p:922222222:سالم',
        'patient_id': 'p:922222222:سالم',
        'name': 'سالم',
        'phone': '0922222222',
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: FileCodesSection()),
            ),
          ),
        ),
      );
      await tester.pump(); // إطار أول: loading أو بداية القياس
      await tester.pump(const Duration(milliseconds: 400)); // بعد القياس
      // data: العدد الحقيقي يظهر — ملف واحد بلا رقم، لا «الكل مرقّم» كاذبة.
      expect(
        find.byKey(const Key('fc-error')),
        findsNothing,
        reason: 'قراءة ناجحة لا تعلن خطأ',
      );
      expect(
        find.text('ملفات بلا رقم: 1'),
        findsOneWidget,
        reason: 'العدد الحقيقي يظهر بعد القياس — لا صفر كاذب',
      );
    });
  });
}
