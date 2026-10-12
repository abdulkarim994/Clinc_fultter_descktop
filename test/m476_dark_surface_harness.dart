/// م476 — حاضنةُ فحص الثيم الداكن: تُقيس أيَّ ودجت بالوضع الداكن الحقيقي.
///
/// تُعيد تقريرين: (1) أسطحٌ مرسومةٌ فاتحةٌ داخل الجذر، (2) نصوصٌ تحت 4.5:1.
/// القياسُ على الرسم الفعلي (لا نصّ المصدر)، فيلتقط الألوانَ المكتوبةَ
/// والموروثةَ معاً.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Color bgOf(Element e) => _bgOf(e);

Color _bgOf(Element e) {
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

double ratio(Color fg, Color bg) {
  final a = Color.alphaBlend(fg, bg).computeLuminance();
  final b = bg.computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}

/// أسطحٌ مرسومةٌ فاتحةٌ (لوحةٌ بيضاء/بيج) داخل [root] في الوضع الداكن.
List<String> lightSurfaces(WidgetTester t, Finder root) {
  final out = <String>{};
  void add(Color? c, String src) {
    if (c == null || c.a < 1) return;
    if (c.computeLuminance() > 0.6) out.add('$src ${c.toString()}');
  }
  for (final f in [
    find.descendant(of: root, matching: find.byType(DecoratedBox)),
    find.descendant(of: root, matching: find.byType(ColoredBox)),
    find.descendant(of: root, matching: find.byType(Container)),
  ]) {
    for (var i = 0; i < f.evaluate().length; i++) {
      final w = f.at(i).evaluate().first.widget;
      if (w is DecoratedBox && w.decoration is BoxDecoration) {
        add((w.decoration as BoxDecoration).color, 'DecoratedBox');
      } else if (w is ColoredBox) {
        add(w.color, 'ColoredBox');
      } else if (w is Container) {
        add(w.color, 'Container');
        final d = w.decoration;
        if (d is BoxDecoration) add(d.color, 'Container.decoration');
      }
    }
  }
  return out.toList();
}

/// نصوصٌ تحت الحدّ مع خلفياتها المرسومة فعلاً.
List<String> lowContrastText(WidgetTester t, Finder root, {double min = 4.5}) {
  final out = <String>[];
  final texts = find.descendant(of: root, matching: find.byType(Text));
  for (var i = 0; i < texts.evaluate().length; i++) {
    final w = t.widget<Text>(texts.at(i));
    final data = (w.data ?? '').trim();
    if (data.isEmpty) continue;
    final rich = find.descendant(
        of: texts.at(i), matching: find.byType(RichText));
    if (rich.evaluate().isEmpty) continue;
    final p = t.renderObject<RenderParagraph>(rich.first);
    final fg = p.text.style?.color;
    if (fg == null) continue;
    final bg = _bgOf(t.element(texts.at(i)));
    final r = ratio(fg, bg);
    if (r < min) out.add('${r.toStringAsFixed(2)} "$data"');
  }
  return out;
}
