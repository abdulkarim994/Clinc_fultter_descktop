/// يتحرك المؤشر بلا نسبة عند غياب إجمالي قابل للقياس.
/// يمكنه عرض نسبة عندما يملك المستدعي تقدماً فعلياً، وتُعزل إعادة رسمه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/auth/boot_spinner.dart'
    show BootSpinner;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String _liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// نمرّر القيمةَ عبر متغيّرٍ ستاتيكيّ يُضبط قبل الضخّ.
double? _probeValue;

class _SpinnerProbe extends StatelessWidget {
  const _SpinnerProbe();

  @override
  Widget build(BuildContext context) => BootSpinner(
        value: _probeValue,
        color: Colors.amber,
        backgroundColor: Colors.amber.withValues(alpha: .22),
      );
}

void main() {
  group('م472-إقلاع/ب — الدوّارُ يعرض النسبةَ أو لا يعرض', () {
    testWidgets('المحدَّدُ يعرض النسبةَ في الوسط', (tester) async {
      _probeValue = 0.40;
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: _SpinnerProbe())),
      );
      expect(find.byKey(const Key('boot-spinner-percent')), findsOneWidget);
      expect(find.text('40٪'), findsOneWidget);
    });

    testWidgets('🔴 الشاهدُ السالب: غيرُ المحدَّد بلا نسبة', (tester) async {
      _probeValue = null;
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: _SpinnerProbe())),
      );
      expect(find.byKey(const Key('boot-spinner-percent')), findsNothing);
    });

    testWidgets('🔴 والصفرُ أيضاً بلا «0٪» — تبدو كعطل', (tester) async {
      _probeValue = 0;
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: _SpinnerProbe())),
      );
      expect(find.byKey(const Key('boot-spinner-percent')), findsNothing);
      expect(find.text('0٪'), findsNothing);
    });

    testWidgets('الدوّارُ في RepaintBoundary خاصٍّ به', (tester) async {
      _probeValue = 0.55;
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: _SpinnerProbe())),
      );
      final spinner = find.byType(BootSpinner);
      expect(spinner, findsOneWidget);
      expect(
        find.descendant(
          of: spinner,
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
        reason: 'بلا RepaintBoundary يعود لاغُ إعادة رسم النقش مع كلِّ إطار',
      );
    });
  });

  group('م472-إقلاع/ج — حرّاسٌ بنيويّون على البوابة', () {
    const gate = 'lib/features/auth/post_login_gate.dart';

    test('نقشُ الذهب داخل RepaintBoundary — إصلاحُ اللاغ', () {
      final live = _liveCode(gate);
      final iPaint = live.indexOf('_GoldPatternPainter()');
      expect(iPaint, greaterThanOrEqualTo(0));
      // أقربُ RepaintBoundary قبل الرسام يجب أن يكون قريباً (تغليفٌ مباشر).
      final iBoundary = live.lastIndexOf('RepaintBoundary(', iPaint);
      expect(iBoundary, greaterThanOrEqualTo(0),
          reason: 'النقشُ بلا RepaintBoundary — كلُّ إطار دوران يُعيد رسمَه');
      expect(iPaint - iBoundary, lessThan(600),
          reason: 'الـRepaintBoundary بعيدٌ عن النقش — ليس تغليفاً مباشراً');
    });

    test('البوابةُ تُغذّي الدائرةَ بمرحلةٍ حقيقيةٍ لا مؤقّت', () {
      final live = _liveCode(gate);
      expect(live.contains('bootPhaseFraction(_bootPhase)'), isFalse);
      expect(live.contains('_setBoot(BootPhase.version)'), isTrue);
      expect(live.contains('_setBoot(BootPhase.license)'), isTrue);
      expect(live.contains('_setBoot(BootPhase.clinics)'), isTrue);
      expect(live.contains('_bootPhase = BootPhase.settings'), isTrue);
      expect(live.contains('_bootPhase = BootPhase.ready'), isTrue);
    });

    test('وعدّادُ السجلات المقيس ظاهرٌ تحت الدائرة', () {
      final live = _liveCode(gate);
      expect(live.contains("Key('gate-verify-rows')"), isTrue);
      expect(live.contains("Key('gate-spinner-rows')"), isTrue);
      expect(live.contains('syncActivityProvider'), isTrue,
          reason: 'العددُ يجب أن يُقرأ من المزود المقيس لا من عدّادٍ وهميّ');
    });

    test('والمسبارُ يبدأ توازياً مع الفحصين لا بعدهما تسلسلياً', () {
      final live = _liveCode(gate);
      expect(live.contains('_startAccountProbe()'), isTrue);
      final iProbe = live.indexOf('_startAccountProbe()');
      final iMin = live.indexOf('if (!await _checkMinVersion()) return;');
      expect(iProbe, greaterThanOrEqualTo(0));
      expect(iMin, greaterThanOrEqualTo(0));
      expect(iProbe, lessThan(iMin),
          reason: 'المسبارُ يجب أن يبدأ **قبل** فحص النسخة ليجري توازياً معه');
    });
  });
}
