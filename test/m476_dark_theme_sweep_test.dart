/// م476 — مسحُ الثيم الداكن: تباينُ النصوص الفعلي على نوافذ الطباعة والحوارات.
///
/// يفتح الواجهاتِ الحقيقيةَ بالثيم الداكن (`BrandColors.darkMode = true`)،
/// ثم يقيس تباينَ كلِّ نصٍّ مرئيٍّ مقابل خلفيّته المرسومة فعلياً (WCAG AA = 4.5).
/// الهدفُ قياسُ العيوب بالأرقام لا بالانطباع.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_card_sheet.dart';
import 'package:dental_clinic_flutter/features/print/pdf_preview_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Color _fg(WidgetTester t, Finder text) {
  final rich = find.descendant(of: text, matching: find.byType(RichText));
  final p = t.renderObject<RenderParagraph>(rich.first);
  return p.text.style?.color ?? const Color(0xFF000000);
}

Color _bg(Element e) {
  final layers = <Color>[];
  e.visitAncestorElements((a) {
    final w = a.widget;
    Color? c;
    if (w is DecoratedBox && w.decoration is BoxDecoration) {
      c = (w.decoration as BoxDecoration).color;
    } else if (w is ColoredBox) {
      c = w.color;
    } else if (w is Material && w.type != MaterialType.transparency) {
      c = w.color ?? Theme.of(a).canvasColor;
    }
    if (c != null) layers.add(c);
    return c?.a != 1;
  });
  if (layers.isEmpty) return const Color(0xFF000000);
  return layers.reversed.fold(
    Colors.transparent,
    (b, f) => Color.alphaBlend(f, b),
  );
}

double _ratio(Color fg, Color bg) {
  final a = Color.alphaBlend(fg, bg).computeLuminance();
  final b = bg.computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}

/// يعيد قائمةَ النصوص الفاشلة (تباين < 4.5) مع الحروف والنسبة.
List<String> _failures(WidgetTester t, Finder root) {
  final out = <String>[];
  final texts = find.descendant(of: root, matching: find.byType(Text));
  for (var i = 0; i < texts.evaluate().length; i++) {
    final w = t.widget<Text>(texts.at(i));
    final data = (w.data ?? '').trim();
    if (data.isEmpty) continue;
    final fg = _fg(t, texts.at(i));
    final bg = _bg(t.element(texts.at(i)));
    final r = _ratio(fg, bg);
    if (r < 4.5) {
      out.add('${r.toStringAsFixed(2)}  "$data"  fg=${fg.toString()} bg=${bg.toString()}');
    }
  }
  return out;
}


/// أسطحٌ مرسومةٌ فاتحةٌ مُعتِمةٌ داخل الجذر (خلفيّاتٌ لا نصوص) — عيبُ الثيم
/// الذي لا يلتقطه قياسُ النصوص: لوحةٌ بيضاء أو بيج في وضع داكن.
List<String> _lightSurfaces(WidgetTester t, Finder root) {
  final out = <String>[];
  void check(Color? c, String src) {
    if (c == null || c.a < 1) return;
    if (c.computeLuminance() > 0.6) out.add('${c.toString()}  @$src');
  }
  final boxes = find.descendant(of: root, matching: find.byType(DecoratedBox));
  for (var i = 0; i < boxes.evaluate().length; i++) {
    final w = t.widget<DecoratedBox>(boxes.at(i));
    if (w.decoration is BoxDecoration) {
      check((w.decoration as BoxDecoration).color, 'DecoratedBox');
    }
  }
  final colored = find.descendant(of: root, matching: find.byType(ColoredBox));
  for (var i = 0; i < colored.evaluate().length; i++) {
    check(t.widget<ColoredBox>(colored.at(i)).color, 'ColoredBox');
  }
  final cont = find.descendant(of: root, matching: find.byType(Container));
  for (var i = 0; i < cont.evaluate().length; i++) {
    final w = t.widget<Container>(cont.at(i));
    check(w.color, 'Container.color');
    final d = w.decoration;
    if (d is BoxDecoration) check(d.color, 'Container.decoration');
  }
  return out;
}

void main() {
  setUp(() => BrandColors.darkMode = true);
  tearDown(() => BrandColors.darkMode = false);

  testWidgets('نافذة معاينة الطباعة بالثيم الداكن', (tester) async {
    final theme = buildAppTheme(dark: true);
    await tester.pumpWidget(MaterialApp(
      theme: theme,
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => showDesktopPdfPreview(
                ctx,
                Uint8List(0),
                'تقرير.pdf',
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 300));

    final root = find.byKey(const Key('pdf-preview-dialog'));
    expect(root, findsOneWidget, reason: 'النافذة لم تُفتح');
    final checked = find.descendant(of: root, matching: find.byType(Text));
    // ignore: avoid_print
    print('PDF_PREVIEW_TEXTS=${checked.evaluate().length}');
    expect(checked.evaluate().length, greaterThan(0),
        reason: 'لا نصوص تُقاس — المسحُ بلا معنى');
    final light = _lightSurfaces(tester, root);
    // ignore: avoid_print
    print('PDF_PREVIEW_LIGHT_SURFACES=${light.length}');
    expect(light, isEmpty, reason: 'نافذة الطباعة الداكنة لا تحوي أسطحاً فاتحة');
    for (final s in light.toSet()) {
      // ignore: avoid_print
      print('  L $s');
    }
    final failures = _failures(tester, root);
    // ignore: avoid_print
    print('PDF_PREVIEW_DARK_FAILURES=${failures.length}');
    for (final f in failures) {
      // ignore: avoid_print
      print('  $f');
    }
  });

  testWidgets('بطاقة ملف المريض بالثيم الداكن', (tester) async {
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      theme: buildAppTheme(dark: true),
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => showFileCodeCard(ctx, '101PJ'),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    )));
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 400));
    final root = find.byType(Dialog).evaluate().isNotEmpty
        ? find.byType(Dialog)
        : find.byType(BottomSheet);
    final texts = find.descendant(of: root, matching: find.byType(Text));
    // ignore: avoid_print
    print('FILECODE_TEXTS=${texts.evaluate().length}');
    final light = _lightSurfaces(tester, root);
    // ignore: avoid_print
    print('FILECODE_LIGHT_SURFACES=${light.length}');
    for (final s in light.toSet()) {
      // ignore: avoid_print
      print('  L $s');
    }
    final failures = _failures(tester, root);
    // ignore: avoid_print
    print('FILECODE_DARK_FAILURES=${failures.length}');
    for (final f in failures) {
      // ignore: avoid_print
      print('  $f');
    }
  });
}
