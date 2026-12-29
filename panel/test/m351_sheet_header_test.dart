/// م351 — 🔴 **رأسُ ورقة المستخدم: تسلسلٌ بصريٌّ بدل 13 معلومةً «فايتة ببعضها»**
///
/// بلاغُ المالك: «الشاشة المنبثقة … تنسيقها المعلومات أوّل الشاشة مزعج وصعب
/// شوي — فايتة ببعضها. بدي الترتيب دقيق جداً وحديث».
///
/// الجذر: `Wrap` واحدٌ بحجمٍ واحدٍ بلا تجميع. الآن أربعُ طبقات:
/// شريطُ الحالة · المؤشرات · الاستهلاكُ مقابل الحدّ · الجهازُ والاتصال.
///
/// ما يحرسه: وجودُ الطبقات الأربع بمفاتيحها، وأنّ الحدودَ تُقرأ «س من ص»
/// (لا رقماً بلا سقف)، وأنّ التجاوزَ يُعلَّم أحمرَ — وهو ما لم يكن يُرى.
library;

import 'package:control_panel/brand.dart';
import 'package:control_panel/users_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'screens_test.dart' show FakeApi;

Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 250));
}

Future<FakeApi> _openSheet(WidgetTester t) async {
  final api = FakeApi();
  await t.pumpWidget(_app(UsersScreen(api: api)));
  await _settle(t);
  await t.tap(find.byKey(const Key('user-card-u1')));
  await _settle(t);
  expect(find.byKey(const Key('user-sheet')), findsOneWidget);
  return api;
}

String _textIn(WidgetTester t, Key k) => find
    .descendant(of: find.byKey(k), matching: find.byType(Text))
    .evaluate()
    .map((e) => (e.widget as Text).data ?? '')
    .join(' | ');

void main() {
  testWidgets('🔴 الطبقاتُ الأربع بمفاتيحها — لا Wrap واحداً', (t) async {
    await _openSheet(t);
    for (final k in const [
      'info-status-strip',
      'info-kpis',
      'usage-devices',
      'usage-storage',
      'info-connection',
    ]) {
      expect(
        find.byKey(Key(k)),
        findsOneWidget,
        reason: '🔴 الطبقةُ «$k» غائبة',
      );
    }
    expect(_textIn(t, const Key('info-status')), contains('نشط'));
    expect(_textIn(t, const Key('info-plan')), contains('basic'));
    expect(_textIn(t, const Key('info-expiry')), contains('2099-12-31'));
  });

  testWidgets(
    '🔴 الحدودُ تُقرأ «س من ص»: الأجهزة 1 من 2 والتخزين من حصّة الخطة',
    (t) async {
      await _openSheet(t);
      expect(
        _textIn(t, const Key('usage-devices')),
        contains('1 من 2'),
        reason: '🔴 رقمٌ بلا سقفٍ لا يعني شيئاً — كان «أجهزة مرخّصة: 1»',
      );
      final storage = _textIn(t, const Key('usage-storage'));
      expect(
        storage,
        contains('من'),
        reason: 'حدُّ الخطة (storage_mb) يُقرأ سقفاً',
      );
      expect(storage, contains('1.0 م.ب'));
      expect(
        storage,
        contains('غ.ب'),
        reason: '1024 م.ب من الخطة = 1 غ.ب سقفاً',
      );
    },
  );

  testWidgets(
    '🔴 التجاوزُ يُعلَّم: عيادتان وخطةٌ بعيادةٍ واحدة ⇒ أحمر و«فوق حدّ الخطة»',
    (t) async {
      await _openSheet(t);
      final kpi = _textIn(t, const Key('kpi-clinics'));
      expect(kpi, contains('2 من 1'));
      expect(
        kpi,
        contains('فوق حدّ الخطة'),
        reason: '🔴 المتجاوزُ كان يمرّ بلا علامة',
      );
      final red = find
          .descendant(
            of: find.byKey(const Key('kpi-clinics')),
            matching: find.byType(Text),
          )
          .evaluate()
          .map((e) => e.widget as Text)
          .where((w) => w.style?.color == Brand.red);
      expect(red, isNotEmpty, reason: 'اللونُ الأحمر يُقرأ قبل النصّ');
    },
  );

  testWidgets(
    'الجهازُ والاتصالُ جدولٌ محاذى (منصة · دخول · ظهور · IP · تسجيل)',
    (t) async {
      await _openSheet(t);
      final conn = _textIn(t, const Key('info-connection'));
      for (final s in const [
        'المنصة',
        'android · 1.0.133',
        'آخر دخول',
        'آخر ظهور',
        'آخر IP',
        '10.0.0.1',
        'التسجيل',
      ]) {
        expect(conn, contains(s), reason: '«$s» غائبٌ من جدول الاتصال');
      }
      expect(t.takeException(), isNull);
    },
  );
}
