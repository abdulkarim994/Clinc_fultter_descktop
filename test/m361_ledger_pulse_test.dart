/// م361 — 🔴 **هالةُ «دخل اليوم» نابضةٌ خفيفةٌ وواضحة**
///
/// بلاغُ المالك (2026-09-05): «هالةُ إدخال اليوم اجعلها نابضةً خفيفة، فهي
/// الآن غيرُ مبيَّنةٍ كثيراً».
///
/// ## القياسُ قبل التغيير (2302)
/// هالةُ م359 **ساكنةٌ بقيمةٍ واحدة**: خطٌّ ذهبيٌّ 1.2px وظلٌّ `blurRadius: 3`
/// بشفافيةٍ .55 — لا حركةَ فيها ولا سَعة، فلا تلفت النظر على شاشة الهاتف.
///
/// ## ما يحرسه هذا الملف
/// §أ الدالّتان النقيّتان: `null` بلا تسليح · الشدّةُ ترفع شفافيةَ الخطِّ
///    وسَعةَ الظلِّ · و**سماكةُ الخطِّ ثابتة** (لو نبضت لاهتزّ المحتوى).
/// §ب الهاتف: بعد نقرتَين تتغيّر الهالةُ بين إطارَين (نبضٌ حيّ) ثمّ
///    **تستقرُّ على أوضح حالاتها** — والاستقرارُ نفسُه محروس: `pumpAndSettle`
///    لا يستقرُّ أبداً مع رسمٍ أبديٍّ (سقوطُ كلِّ اختبارٍ يفتح البطاقةَ مسلَّحة).
/// §ج الودجةُ المشتركة (توأمُ المكتب): تنبض مسلَّحةً وتسكن تماماً بلا تسليح.
/// §د حرّاسُ مصدر: البطاقتان على `LedgerArmedGlow` ولا واحدةَ منهما تُمرّر
///    هالةً ساكنة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/features/records/daily_income_screen.dart';
import 'package:dental_clinic_flutter/features/records/ledger_day.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('م361/أ — الدالّتان النقيّتان', () {
    test('بلا تسليحٍ لا خطَّ ولا ظلّ', () {
      expect(ledgerArmedBorder(false), isNull);
      expect(ledgerArmedShadow(false), isNull);
      expect(ledgerArmedBorder(false, 1), isNull);
      expect(ledgerArmedShadow(false, 1), isNull);
    });

    test('🔴 الشدّةُ ترفع شفافيةَ الخطِّ وسَعةَ الظلِّ — والفرقُ محسوس', () {
      final dim = ledgerArmedShadow(true, 0)!.single;
      final bright = ledgerArmedShadow(true, 1)!.single;
      expect(bright.blurRadius, greaterThan(dim.blurRadius));
      expect(bright.blurRadius - dim.blurRadius, greaterThanOrEqualTo(6),
          reason: '🔴 فرقٌ أقلُّ من هذا لا يُرى — وهو عينُ بلاغ المالك');
      expect(bright.color.a, greaterThan(dim.color.a));
      expect(bright.spreadRadius, greaterThanOrEqualTo(dim.spreadRadius));

      final bDim = ledgerArmedBorder(true, 0)!.top;
      final bBright = ledgerArmedBorder(true, 1)!.top;
      expect(bBright.color.a, greaterThan(bDim.color.a));
      expect(bBright.color.a, closeTo(1, .001),
          reason: 'أوضحُ حالاتها خطٌّ ذهبيٌّ صريح');
    });

    test('🔴 سماكةُ الخطِّ ثابتةٌ مع الشدّة — وإلا اهتزّ محتوى البطاقة', () {
      // سماكةُ الحدِّ تدخل قياسَ الحاوية: نبضُها يعني إعادةَ تخطيطٍ
      // (وارتجافَ النصِّ) في كلِّ إطار. الشفافيةُ والظلُّ وحدَهما ينبضان.
      final widths = <double>{
        for (final t in [0.0, .25, .5, .75, 1.0])
          ledgerArmedBorder(true, t)!.top.width,
      };
      expect(widths.length, 1, reason: '🔴 السماكةُ تغيّرت مع الشدّة');
    });

    test('النبضُ منتهٍ بقصدٍ (لا رسمَ أبدياً) وأنفاسُه معقولة', () {
      expect(kLedgerPulseBreaths, greaterThanOrEqualTo(3));
      expect(kLedgerPulseBreaths, lessThanOrEqualTo(12),
          reason: 'نبضٌ طويلٌ جداً = رسمٌ بلا داعٍ ومهلةُ اختباراتٍ أطول');
      expect(kLedgerPulseHalf.inMilliseconds, greaterThanOrEqualTo(400),
          reason: 'أسرعُ من هذا وميضٌ مزعجٌ لا نَفَس');
    });
  });

  group('م361/ب — الهاتف: نبضٌ حيٌّ ثمّ استقرارٌ ظاهر', () {
    late ProviderContainer container;

    List<Override> ov() => [
      dbDirProvider.overrideWithValue(
        Directory.systemTemp.createTempSync('m361_').path,
      ),
      staffAdminSession(),
    ];

    BoxDecoration deco(WidgetTester t) =>
        t
                .widget<Container>(find.byKey(const Key('ledger-day-armed')))
                .decoration!
            as BoxDecoration;

    double blur(WidgetTester t) => deco(t).boxShadow!.single.blurRadius;

    testWidgets('🔴 نقرتان ⇒ هالةٌ تتغيّر بين إطارَين ثمّ تستقرُّ على الأوضح', (
      t,
    ) async {
      container = ProviderContainer(overrides: ov());
      addTearDown(container.dispose);
      t.view.physicalSize = const Size(420, 1200);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(body: DailyIncomeScreen()),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      final card = find.byKey(const Key('ledger-day-card'));
      expect(find.byKey(const Key('ledger-day-armed')), findsNothing);
      expect(container.read(ledgerDayProvider), getCurrentDate());

      // نقرتان ⇒ تسليح. (بلا `pumpAndSettle` هنا: نريد الهالةَ في منتصف
      // نبضتها لا بعد استقرارها.)
      await t.tap(card);
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(card);
      await t.pump(const Duration(milliseconds: 16));
      expect(container.read(ledgerDayArmedProvider), isTrue);
      expect(find.byKey(const Key('ledger-day-armed')), findsOneWidget);

      final first = blur(t);
      await t.pump(const Duration(milliseconds: 380));
      final second = blur(t);
      expect(second, isNot(closeTo(first, .5)),
          reason: '🔴 الهالةُ لا تنبض — قيمةٌ واحدةٌ بين إطارَين (سلوكُ م359)');

      // 🔴 والاستقرارُ نفسُه محروس: `pumpAndSettle` مع رسمٍ أبديٍّ لا يعود
      // أبداً (مهلةُ عشر دقائق) فيسقط كلُّ اختبارٍ يفتح البطاقةَ مسلَّحة.
      await t.pumpAndSettle();
      final rest = blur(t);
      expect(rest, ledgerArmedShadow(true, 1)!.single.blurRadius,
          reason: '🔴 استقرّت خابيةً لا ظاهرة');
      expect(
        (deco(t).border! as Border).top.color.a,
        closeTo(1, .001),
        reason: 'الخطُّ الذهبيُّ صريحٌ في الاستقرار',
      );

      // م433 — نقرةٌ واحدةٌ **لا تُطفئ** (قرار المالك الصريح) — تبقى الهالة.
      await t.tap(card);
      await t.pumpAndSettle(const Duration(milliseconds: 400));
      expect(container.read(ledgerDayArmedProvider), isTrue,
          reason: '🔴 م433 — النقرةُ الواحدة أطفأت التوهّج — ممنوع');

      // نقرتان ⇒ إطفاءٌ بتلاشٍ ناعم: أثناء النزول تبقى الهالةُ مرسومةً
      // وتخبو (لا قفزة)، وبعد الاستقرار تختفي تماماً.
      await t.tap(card);
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(card);
      await t.pump(const Duration(milliseconds: 350)); // تجاوز مهلة النقرة
      expect(container.read(ledgerDayArmedProvider), isFalse,
          reason: '🔴 م433 — نقرتان لم تُطفئا التوهّج');
      await t.pump(const Duration(milliseconds: 200)); // منتصف التلاشي
      expect(find.byKey(const Key('ledger-day-armed')), findsOneWidget,
          reason: '🔴 م433 — الهالةُ قفزت للاختفاء بدل التلاشي الناعم');
      final fading = blur(t);
      expect(fading, lessThan(ledgerArmedShadow(true, 1)!.single.blurRadius),
          reason: 'الهالةُ تخبو أثناء الإطفاء');
      await t.pumpAndSettle();
      expect(find.byKey(const Key('ledger-day-armed')), findsNothing,
          reason: 'الهالةُ اختفت بعد اكتمال التلاشي');
      expect(t.takeException(), isNull);
    });
  });

  group('م361/ج — الودجةُ المشتركة (توأمُ المكتب)', () {
    testWidgets('تنبض مسلَّحةً، وتسكن تماماً بلا تسليح', (t) async {
      Widget host(bool armed) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: LedgerArmedGlow(
              armed: armed,
              builder: (context, border, shadow, child) => Container(
                key: const Key('m361-glow'),
                width: 250,
                height: 90,
                decoration: BoxDecoration(
                  color: Colors.green,
                  borderRadius: BorderRadius.circular(14),
                  border: border,
                  boxShadow: shadow,
                ),
                child: child,
              ),
              child: const Text('بطاقة'),
            ),
          ),
        ),
      );

      BoxDecoration deco(WidgetTester t) =>
          t.widget<Container>(find.byKey(const Key('m361-glow'))).decoration!
              as BoxDecoration;

      await t.pumpWidget(host(false));
      expect(deco(t).border, isNull, reason: 'بلا تسليحٍ لا هالة');
      expect(deco(t).boxShadow, isNull);
      // ساكنةٌ تماماً ⇒ تستقرُّ فوراً.
      await t.pumpAndSettle();
      expect(find.text('بطاقة'), findsOneWidget, reason: 'المحتوى يمرُّ كما هو');

      await t.pumpWidget(host(true));
      await t.pump(const Duration(milliseconds: 16));
      final a = deco(t).boxShadow!.single.blurRadius;
      await t.pump(const Duration(milliseconds: 380));
      final b = deco(t).boxShadow!.single.blurRadius;
      expect(b, isNot(closeTo(a, .5)), reason: '🔴 لا نبضَ في الودجة المشتركة');
      await t.pumpAndSettle();
      expect(
        deco(t).boxShadow!.single.blurRadius,
        ledgerArmedShadow(true, 1)!.single.blurRadius,
      );

      // الإطفاءُ يُسكِن كلَّ شيء (لا إطاراتٌ مجدولةٌ باقية).
      await t.pumpWidget(host(false));
      await t.pumpAndSettle();
      expect(deco(t).boxShadow, isNull);
      expect(t.takeException(), isNull);
    });
  });

  group('م361/د — حرّاسُ مصدر', () {
    test('🔴 البطاقتان على الودجة النابضة ولا واحدةَ تُمرّر هالةً ساكنة', () {
      for (final path in [
        'lib/features/records/daily_income_screen.dart',
        'lib/features/desktop/screens/home_desktop.dart',
      ]) {
        final src = _live(path);
        expect(src, contains('LedgerArmedGlow('), reason: 'م361 — $path');
        expect(src, contains('border: border'), reason: 'الهالةُ من الباني — $path');
        expect(src, contains('boxShadow: shadow'), reason: path);
        expect(
          src.contains('ledgerArmedBorder(armed)') ||
              src.contains('ledgerArmedShadow(armed)'),
          isFalse,
          reason: '🔴 $path ما زال يرسم هالةً ساكنةً بشدّةٍ واحدة',
        );
      }
    });
  });
}
