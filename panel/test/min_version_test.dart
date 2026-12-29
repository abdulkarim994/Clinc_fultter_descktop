/// اختبارات م274 (خارطةُ الطريق و-3 — جانبُ اللوحة) — حدُّ الحجب.
///
/// ## لماذا هذا الحقلُ يُعامَل معاملةً خاصّة
///
/// بقيةُ حقول «تحديث التطبيق» تُظهر **لافتةً تُغلَق بنقرة**. أمّا
/// `min_version` فيمنع الاستعمال: من نسختُه أقدمُ **لا يفتح التطبيق**.
/// فخطأٌ في رقمٍ هنا يُقفل عياداتٍ تعمل — وهذا أسوأُ من أيِّ عطل.
///
/// ولذلك ثلاثةُ فوارق، وكلُّها محروسةٌ هنا:
///   ١) **بطاقةٌ مستقلّةٌ** لا حقلٌ مدفونٌ بين حقول الإشعار.
///   ٢) **زرُّ حفظٍ خاصّ** — «حفظ إعداد التحديث» لا يمسّه، والعكسُ صحيح.
///   ٣) **تأكيدٌ صريحٌ يذكر العاقبة**، وللإلغاء تأكيدُه أيضاً.
///
/// ## والعقدُ مع الخادم: دمجٌ تصحيحيّ
///
/// `admin_set_config` يدمج (`value || excluded.value`)، فإرسالُ
/// `min_version` وحدَه **لا يمسّ** بقيةَ الحقول — وهذا ما يجعل زرَّين
/// منفصلين آمناً. والاختبارُ يُثبت ذلك على المزيَّف الذي يحاكي الدمجَ
/// نفسَه، لا على النيّة.
library;

import 'package:control_panel/config_models.dart';
import 'package:control_panel/settings_screen.dart';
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
  await t.pump(const Duration(milliseconds: 200));
}

/// 🔴 قائمةُ الإعدادات `ListView` **كسولة**: البطاقاتُ خارج الشاشة ليست في
/// الشجرة أصلاً. فالتمريرُ إليها ليس ترفاً — بدونه يفشل كلُّ باحثٍ عنها،
/// وهو ما أسقط أوّلَ صياغةٍ لهذه الاختبارات.
Future<void> _toCard(WidgetTester t) async {
  await t.scrollUntilVisible(
    find.byKey(const Key('minversion-card')),
    300,
    scrollable: find
        .descendant(
          of: find.byKey(const Key('settings-list')),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await _settle(t);
}

void main() {
  group('م274/أ — النموذج', () {
    test('يقرأ `min_version`، وغيابُه يعني لا حجب', () {
      expect(SystemConfig.fromJson({}).appMinVersion, '');
      expect(
        SystemConfig.fromJson({
          'app_update': {'min_version': '1.0.2262'},
        }).appMinVersion,
        '1.0.2262',
      );
    });

    test('ولا يخلط الحقلَ بمفتاح الإشعار', () {
      final c = SystemConfig.fromJson({
        'app_update': {'enabled': false, 'min_version': '2.0.0'},
      });
      expect(c.appUpdateEnabled, isFalse);
      expect(
        c.appMinVersion,
        '2.0.0',
        reason: 'إطفاءُ اللافتة يجب ألا يُلغي الحجب — حقلان مستقلّان',
      );
    });
  });

  group('م274/ب — 🔴 البطاقةُ وتأكيدُها', () {
    testWidgets('تظهر «معطَّل» حين لا حدَّ، و«الحجب مفعَّل» حين وُجد', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _toCard(tester);
      expect(find.byKey(const Key('minversion-card')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('minversion-state'))).data,
        'معطَّل',
      );
    });

    testWidgets('و«الحجب مفعَّل» حين وُجد حدٌّ', (tester) async {
      // 🔴 لا يكفي تعديلُ المزيَّف وإعادةُ الضخّ: فلاتر تُعيد استعمالَ
      // الحالة فلا يُعاد `_load()`. فالحالةُ تُبنى من جديدٍ بواجهةٍ جديدة —
      // وهذا ما أسقط أوّلَ صياغةٍ لهذا الاختبار.
      final api = FakeApi()
        ..configJson['app_update'] = {'min_version': '9.9.9'};
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _toCard(tester);
      expect(
        tester.widget<Text>(find.byKey(const Key('minversion-state'))).data,
        'الحجب مفعَّل',
      );
    });

    testWidgets('🔴 لا يُحفظ شيءٌ قبل التأكيد', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _toCard(tester);

      await tester.enterText(
        find.byKey(const Key('minversion-field')),
        '1.0.2262',
      );
      await tester.tap(find.byKey(const Key('minversion-save')));
      await _settle(tester);
      expect(find.byKey(const Key('minversion-confirm')), findsOneWidget);

      // تراجعٌ ⇒ لا نداءَ إطلاقاً.
      await tester.tap(find.text('تراجع'));
      await _settle(tester);
      expect(
        api.calls.where((c) => c.contains('min_version')),
        isEmpty,
        reason: 'حُفظ حدُّ حجبٍ بلا تأكيد — نقرةٌ عابرةٌ تُقفل عيادات',
      );
    });

    testWidgets('🔴 والتأكيدُ يذكر الرقمَ والعاقبةَ صراحةً', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _toCard(tester);
      await tester.enterText(
        find.byKey(const Key('minversion-field')),
        '1.0.2262',
      );
      await tester.tap(find.byKey(const Key('minversion-save')));
      await _settle(tester);
      // النصُّ نفسُه في وصف البطاقة أيضاً — فالبحثُ **داخل الحوار** وحدَه.
      final inDialog = find.descendant(
        of: find.byKey(const Key('minversion-confirm')),
        matching: find.textContaining('لن يستطيع فتح التطبيق'),
      );
      expect(
        inDialog,
        findsOneWidget,
        reason: 'تأكيدٌ لا يذكر العاقبةَ ليس تأكيداً',
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('minversion-confirm')),
          matching: find.textContaining('1.0.2262'),
        ),
        findsOneWidget,
        reason: 'تأكيدٌ لا يذكر الرقمَ يُفعّل حجباً لم يقرأه أحد',
      );
    });

    testWidgets('وبعد التأكيد يُرسَل الحقلُ وحدَه', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _toCard(tester);
      await tester.enterText(
        find.byKey(const Key('minversion-field')),
        '1.0.2262',
      );
      await tester.tap(find.byKey(const Key('minversion-save')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('minversion-confirm-ok')));
      await _settle(tester);

      expect(
        api.calls,
        contains('setConfig:app_update:min_version=1.0.2262'),
        reason: 'أُرسل مع حقولٍ أخرى ⇒ زرُّ الحجب يدهس إعدادَ الإشعار',
      );
    });

    testWidgets('🔴 والإفراغُ يُلغي الحجبَ — بتأكيدٍ أيضاً', (tester) async {
      final api = FakeApi()..configJson['app_update'] = {'min_version': '5.0'};
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _toCard(tester);
      await tester.enterText(find.byKey(const Key('minversion-field')), '');
      await tester.tap(find.byKey(const Key('minversion-save')));
      await _settle(tester);
      expect(
        find.text('إلغاء الحجب؟'),
        findsOneWidget,
        reason: 'رفعُ حاجزِ أمانٍ قرارٌ أيضاً — يُؤكَّد كتفعيله',
      );
      await tester.tap(find.byKey(const Key('minversion-confirm-ok')));
      await _settle(tester);
      expect(api.calls, contains('setConfig:app_update:min_version='));
    });
  });

  group('م274/ج — 🔴 الزرّان لا يدهس أحدُهما الآخر', () {
    testWidgets('حفظُ الإشعار لا يمسّ حدَّ الحجب', (tester) async {
      final api = FakeApi()
        ..configJson['app_update'] = {'min_version': '1.0.2200'};
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('appupdate-save')),
        300,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('settings-list')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await _settle(tester);

      await tester.enterText(
        find.byKey(const Key('appupdate-version')),
        '1.0.2300',
      );
      await tester.tap(find.byKey(const Key('appupdate-save')));
      await _settle(tester);

      final upd = (api.configJson['app_update'] as Map).cast<String, Object?>();
      expect(
        upd['min_version'],
        '1.0.2200',
        reason:
            'حفظُ لافتةٍ ألغى حجباً مفعَّلاً — عطلٌ صامتٌ يفتح البابَ '
            'لنسخٍ قديمةٍ بلا أن يعلم أحد',
      );
      expect(upd['version'], '1.0.2300');
    });

    testWidgets('وحفظُ الحجب لا يمسّ حقولَ الإشعار', (tester) async {
      final api = FakeApi()
        ..configJson['app_update'] = {
          'enabled': true,
          'version': '1.0.2300',
          'url': 'https://x',
          'notes': 'ملاحظات',
        };
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _toCard(tester);
      await tester.enterText(
        find.byKey(const Key('minversion-field')),
        '1.0.2262',
      );
      await tester.tap(find.byKey(const Key('minversion-save')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('minversion-confirm-ok')));
      await _settle(tester);

      final upd = (api.configJson['app_update'] as Map).cast<String, Object?>();
      expect(upd['enabled'], true);
      expect(upd['version'], '1.0.2300');
      expect(upd['url'], 'https://x');
      expect(upd['notes'], 'ملاحظات');
      expect(upd['min_version'], '1.0.2262');
    });
  });
}
