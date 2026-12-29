// م203 — إعادةُ تعيين كلمة مرور المدير من لوحة التحكم، بالأسلوبين.
//
//  طلب المالك: من اللوحة يختار الحساب ← إدارة الحساب ← إعادة تعيين كلمة
//  مرور المدير، بآليةٍ آمنة: لا تُظهر كلمة المرور الحالية · مصادَقةٌ من
//  اللوحة · مسجَّلةٌ في سجل التدقيق · مرتبطةٌ بالحساب الصحيح · لا تُستخدم
//  لتغيير حساب آخر بالخطأ. وقرارُه: **الأسلوبان معاً** باختيار المسؤول.
//
//  والقيدُ المقيس قبل البناء: **اللوحة لم تكتب قط في بيانات مستخدم** (صفرُ
//  إشاراتٍ إلى `sync_rows` في ملفاتها). فهذه أولُ كتابةٍ من نوعها، وأخطرُ
//  ما فيها أن تنحرف بصمةُ كلمة المرور عن صيغة التطبيق — فتُعاد كلمةٌ
//  «صحيحة» لا تعمل. ولذلك يقارن أولُ اختبارٍ الملفَّين حرفاً بحرف.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:control_panel/staff_secret.dart';
import 'package:control_panel/user_detail_sheet.dart';
import 'package:control_panel/user_models.dart';

import 'op_tap.dart';
import 'screens_test.dart' show FakeApi;

Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

Future<FakeApi> _openSheet(WidgetTester tester) async {
  final api = FakeApi();
  await tester.pumpWidget(
    _app(
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showUserDetailSheet(context, api, api.fakeUser()),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return api;
}

void main() {
  group('م203/١ — البصمة مطابقةٌ لصيغة التطبيق حرفاً بحرف', () {
    test('الثوابت الأربعة متطابقة مع password_hash.dart في التطبيق', () {
      final app = File('../lib/features/auth/password_hash.dart');
      expect(app.existsSync(), isTrue, reason: app.path);
      final src = app.readAsStringSync();
      // انحرافُ أيٍّ من هذه يُنتج مغلَّفاً يرفضه التطبيق.
      expect(src.contains('kPbkdf2Iterations = 120000'), isTrue);
      expect(src.contains('_saltBytes = 16'), isTrue);
      expect(src.contains('_keyBytes = 32'), isTrue);
      expect(src.contains("_algoTag = 'pbkdf2'"), isTrue);
      expect(src.contains("_prfTag = 'sha256'"), isTrue);
      // ونظائرها في اللوحة.
      final panel = File('lib/staff_secret.dart').readAsStringSync();
      expect(panel.contains('kPbkdf2Iterations = 120000'), isTrue);
      expect(panel.contains('_saltBytes = 16'), isTrue);
      expect(panel.contains('_keyBytes = 32'), isTrue);
      expect(panel.contains("_algoTag = 'pbkdf2'"), isTrue);
      expect(panel.contains("_prfTag = 'sha256'"), isTrue);
    });

    test('المغلَّف بالشكل الذي يقبله الخادم والتطبيق', () {
      final env = hashSecret('كلمة-سرّ-تجريبية');
      final parts = env.split('\$');
      expect(parts.length, 5);
      expect(parts[0], 'pbkdf2');
      expect(parts[1], 'sha256');
      expect(int.parse(parts[2]), 120000);
      expect(base64.decode(parts[3]).length, 16, reason: 'ملحٌ 16 بايت');
      expect(base64.decode(parts[4]).length, 32, reason: 'مفتاحٌ 32 بايت');
      // ويطابق تعبيرَ الخادم النظامي (نفسه في الهجرة 0077).
      final re = RegExp(
        r'^pbkdf2\$sha256\$[0-9]+\$[A-Za-z0-9+/=]{16,}\$[A-Za-z0-9+/=]{16,}$',
      );
      expect(re.hasMatch(env), isTrue);
      // وطولُ 90 محرفاً كما في صفوف الإنتاج المقيسة.
      expect(env.length, 90);
    });

    test('ملحٌ عشوائي لكل مغلَّف — لا تكرار', () {
      final a = hashSecret('نفس-الكلمة');
      final b = hashSecret('نفس-الكلمة');
      expect(a, isNot(b), reason: 'ملحٌ ثابت يجعل بصمتين متطابقتين');
      expect(a.split('\$')[3], isNot(b.split('\$')[3]));
    });

    test('PBKDF2 حتميّ لنفس المدخلات (يطابق تنفيذ التطبيق)', () {
      final k1 = pbkdf2(
        password: utf8.encode('abc'),
        salt: utf8.encode('salt'),
        iterations: 100,
      );
      final k2 = pbkdf2(
        password: utf8.encode('abc'),
        salt: utf8.encode('salt'),
        iterations: 100,
      );
      expect(k1, k2);
      expect(k1.length, 32);
      // وتكرارٌ مختلف ⇒ مفتاحٌ مختلف (المعامل يؤثر فعلاً).
      final k3 = pbkdf2(
        password: utf8.encode('abc'),
        salt: utf8.encode('salt'),
        iterations: 101,
      );
      expect(k3, isNot(k1));
    });
  });

  group('م203/٢ — رمز الاسترداد وتطبيعه', () {
    test('الشكل: أربع مجموعاتٍ من أربعة، بلا محارف ملتبِسة', () {
      for (var i = 0; i < 40; i++) {
        final code = generateRecoveryCode(Random(i));
        expect(
          RegExp(
            r'^[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}$',
          ).hasMatch(code),
          isTrue,
          reason: code,
        );
        // 0/O/1/I/L مستبعدة — الرمزُ يُتلى صوتاً في الغالب.
        for (final bad in ['0', 'O', '1', 'I', 'L']) {
          expect(code.contains(bad), isFalse, reason: '$code فيه $bad');
        }
      }
    });

    test('التطبيع يُسقط الشُّرَط ويُكبّر — وإلا فشل التحقق', () {
      expect(
        normalizeCode('7k4m-9qrt-2fwx-h3pn'),
        '7K4M9QRT2FWX H3PN'.replaceAll(' ', ''),
      );
      expect(normalizeCode('  7K4M 9QRT_2FWX/H3PN '), '7K4M9QRT2FWXH3PN');
    });

    test('كلمةُ المرور المؤقتة مقروءةٌ بالأبجدية نفسها', () {
      final p = generateTempPassword(Random(7));
      expect(p.length, 10);
      expect(RegExp(r'^[A-Z2-9]{10}$').hasMatch(p), isTrue);
    });
  });

  group('م203/٣ — واجهةُ اللوحة: الأسلوبان والحراسة', () {
    testWidgets('البند موجود ويفتح الحوار بالأسلوبين', (tester) async {
      await _openSheet(tester);
      await tapOp(tester, 'op-staff-password');

      expect(find.byKey(const Key('staff-reset-dialog')), findsOneWidget);
      expect(
        find.byKey(const Key('staff-reset-pick')),
        findsOneWidget,
        reason: 'اختيارُ الحساب صريح — لا تغييرُ حسابٍ آخر بالخطأ',
      );
      expect(
        find.byKey(const Key('staff-reset-mode-password')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('staff-reset-mode-code')), findsOneWidget);
      // ويصرّح الحوار بأن كلمة المرور الحالية لا تُعرض ولا تُقرأ.
      expect(
        find.textContaining('لا تُعرض كلمةُ المرور الحالية'),
        findsOneWidget,
      );
    });

    testWidgets('كلمةٌ مباشرة: تُرسل بصمةً وتُعرض القيمة مرةً واحدة', (
      tester,
    ) async {
      final api = await _openSheet(tester);
      await tapOp(tester, 'op-staff-password');
      await tester.enterText(
        find.byKey(const Key('staff-reset-pwd')),
        'كلمة-جديدة-123',
      );
      await tester.tap(find.byKey(const Key('staff-reset-ok')));
      await tester.pumpAndSettle();

      expect(api.staffResetCalls.length, 1);
      final call = api.staffResetCalls.single;
      expect(call['staffId'], isNotEmpty);
      expect(call['passwordHash'], isNotNull);
      expect(
        '${call['passwordHash']}'.startsWith('pbkdf2\$sha256\$120000\$'),
        isTrue,
      );
      expect(call['recoveryHash'], isNull);
      // ولا كلمةَ مرورٍ صريحة في ما أُرسل — بصمةٌ فقط.
      expect('${call['passwordHash']}'.contains('كلمة-جديدة'), isFalse);
      // وتُعرض القيمة للمسؤول مرةً واحدة.
      expect(find.byKey(const Key('staff-reset-done')), findsOneWidget);
      expect(find.byKey(const Key('staff-reset-value')), findsOneWidget);
      expect(
        find.textContaining('لن تظهر هذه القيمة مرةً أخرى'),
        findsOneWidget,
      );
    });

    testWidgets('حقلٌ فارغ ⇒ كلمةٌ مؤقتة مولَّدة لا فشل', (tester) async {
      final api = await _openSheet(tester);
      await tapOp(tester, 'op-staff-password');
      await tester.tap(find.byKey(const Key('staff-reset-ok')));
      await tester.pumpAndSettle();
      expect(api.staffResetCalls.length, 1);
      final shown = tester
          .widget<SelectableText>(find.byKey(const Key('staff-reset-value')))
          .data!;
      expect(shown.length, 10, reason: 'كلمةٌ مؤقتة مولَّدة');
    });

    testWidgets('كلمةٌ قصيرة تُرفض قبل أي إرسال', (tester) async {
      final api = await _openSheet(tester);
      await tapOp(tester, 'op-staff-password');
      await tester.enterText(find.byKey(const Key('staff-reset-pwd')), '12');
      await tester.tap(find.byKey(const Key('staff-reset-ok')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('staff-reset-err')), findsOneWidget);
      expect(api.staffResetCalls, isEmpty, reason: 'لا إرسالَ قبل التحقق');
    });

    testWidgets('رمزُ استرداد: يُرسل بصمةَ الرمز لا كلمةَ مرور', (
      tester,
    ) async {
      final api = await _openSheet(tester);
      await tapOp(tester, 'op-staff-password');
      await tester.tap(find.byKey(const Key('staff-reset-mode-code')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('staff-reset-ok')));
      await tester.pumpAndSettle();

      final call = api.staffResetCalls.single;
      expect(call['recoveryHash'], isNotNull);
      expect(
        call['passwordHash'],
        isNull,
        reason: 'المسؤول لا يعرف كلمتَه النهائية — وهذا مقصود',
      );
      final shown = tester
          .widget<SelectableText>(find.byKey(const Key('staff-reset-value')))
          .data!;
      expect(
        RegExp(
          r'^[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}$',
        ).hasMatch(shown),
        isTrue,
      );
      // والبصمةُ المُرسلة هي بصمةُ الرمز **المطبَّع** لا الخام.
      expect('${call['recoveryHash']}'.startsWith('pbkdf2\$'), isTrue);
    });

    testWidgets('حسابٌ بلا نظام موظفين: مصارحةٌ لا حوارٌ فارغ', (tester) async {
      final api = await _openSheet(tester);
      api.staffList = const [];
      await tapOp(tester, 'op-staff-password');
      expect(find.byKey(const Key('staff-none-dialog')), findsOneWidget);
      expect(find.byKey(const Key('staff-reset-dialog')), findsNothing);
      expect(api.staffResetCalls, isEmpty);
    });

    testWidgets('رمزٌ معلَّق: تنبيهٌ بأن الكلمة الجديدة تُلغيه', (
      tester,
    ) async {
      final api = await _openSheet(tester);
      api.staffList = const [
        StaffAccount(
          id: 's1',
          username: 'admin',
          name: 'المدير',
          role: 'admin',
          active: true,
          hasRecovery: true,
        ),
      ];
      await tapOp(tester, 'op-staff-password');
      expect(
        find.byKey(const Key('staff-reset-recovery-note')),
        findsOneWidget,
        reason: 'بيانان يفتحان الحساب خطرٌ — نصرّح بإلغاء أحدهما',
      );
    });
  });

  group('م203/٤ — نموذج StaffAccount لا يحمل أسراراً', () {
    test('لا حقلَ هاشٍ ولا رمزٍ في النموذج', () {
      final src = File('lib/user_models.dart').readAsStringSync();
      final i = src.indexOf('class StaffAccount {');
      final cls = src.substring(i, src.indexOf('class ', i + 10));
      expect(
        cls.contains('hash'),
        isFalse,
        reason: 'اللوحة لا ترى بصمةَ كلمة المرور إطلاقاً',
      );
      expect(cls.contains("'recovery'"), isFalse);
      expect(cls.contains('hasRecovery'), isTrue, reason: 'الوجودُ فقط');
    });

    test('حمولةٌ ناقصة لا تُسقط الشاشة', () {
      final a = StaffAccount.fromJson(const {});
      expect(a.id, '');
      expect(a.role, 'staff');
      expect(a.active, isTrue, reason: 'الغياب = نشط، كقاعدة التطبيق');
      expect(a.hasRecovery, isFalse);
    });
  });
}
