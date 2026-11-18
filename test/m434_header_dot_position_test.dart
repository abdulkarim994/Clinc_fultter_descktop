/// م434 — موضعُ دائرة حالة الاتصال في ترويسة الهاتف: **جنب الاسم مباشرةً**
/// من جهته اليسرى (بلاغ المالك بعد م433: «الزر الأخضر بعيد كتير — خليه جنب
/// الاسم»). كانت `Expanded` تدفعها إلى حافة المجموعة الخارجية فتطير بعيداً
/// مع الأسماء القصيرة — فصار الاسمُ `Flexible` يتقلّص حول نصّه والدائرةُ
/// تليه مباشرةً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/shell/net_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/app/providers.dart' show NetPhase;

void main() {
  test('م434/أ — حارسُ مصدر: اسمُ الترويسة على Flexible لا Expanded', () {
    final src = File('lib/features/shell/app_shell.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');
    // كتلةُ مجموعة الاسم في الترويسة الكلاسيكية: نأخذ 1600 حرفاً قبل موضع
    // الدائرة — وهي كامل صفّ Row الذي يضمّ الاسم والدائرة.
    expect(src.contains('NetChip(phase: phase, dotOnly: true)'), isTrue);
    var i = src.indexOf('const _LiveNetChip(dotOnly: true)');
    if (i < 0) i = src.indexOf('NetChip(phase: phase, dotOnly: true)');
    expect(i, greaterThan(0), reason: 'كتلةُ اسم الترويسة غير موجودة');
    final block = src.substring(i - 1600 > 0 ? i - 1600 : 0, i + 60);
    expect(
      block.contains(
          RegExp(r'Expanded\(\s*\n\s*child:\s*Text\(\s*\n\s*centerName')),
      isFalse,
      reason: '🔴 Expanded حول الاسم يدفع الدائرةَ إلى الحافة — أعِد Flexible',
    );
    // م-تبديل: الاسمُ صار SyncNameSwap (يبدّل مكانه بنصّ التقدّم) داخل
    // Flexible — الشكلُ الحرفيُّ للتقلّص محفوظ، والاسمُ نفسُه يُمرَّر.
    expect(
      block.contains(RegExp(
          r'Flexible\((?:\s|//[^\n]*)*child:\s*SyncNameSwap\((?:\s|//[^\n]*)*name:\s*centerName')),
      isTrue,
      reason: '🔴 الاسمُ يجب أن يتقلّص بـFlexible كي تليه الدائرةُ مباشرةً',
    );
  });

  testWidgets('🔴 الدائرةُ جنب الاسم مباشرةً من جهته اليسرى (لا بعيدة عنه)',
      (t) async {
    // توأمُ بنية صف الترويسة في app_shell (الكلاسيكي): Row داخل Expanded —
    // [Flexible(اسم) + مسافة 6 + دائرة] والاتجاه RTL.
    const name = 'عبدالكريم';
    await t.pumpWidget(
      const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: SizedBox(
              width: 400,
              child: Row(
                children: [
                  Icon(Icons.menu_rounded), // الهامبرغر — بداية السطر (يمين)
                  SizedBox(width: 8),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            key: Key('hdr-name'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        SizedBox(width: 6),
                        NetChip(phase: NetPhase.online, dotOnly: true),
                      ],
                    ),
                  ),
                  Icon(Icons.sync_rounded), // المزامنة — نهاية السطر (يسار)
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump();

    final dot = find.byKey(const Key('net-chip-dot'));
    final nameFinder = find.byKey(const Key('hdr-name'));
    expect(dot, findsOneWidget, reason: 'الدائرةُ موجودة');
    expect(nameFinder, findsOneWidget);

    final dotX = t.getCenter(dot).dx;
    final nameRect = t.getRect(nameFinder);

    // في RTL: الاسم أولاً (يمين) ثمّ الدائرة على يساره مباشرةً.
    expect(dotX, lessThan(nameRect.left),
        reason: 'الدائرةُ يجب أن تكون يسارَ الاسم في RTL');
    final gap = nameRect.left - t.getRect(dot).right;
    expect(gap, closeTo(6, 1),
        reason: '🔴 الدائرةُ بعيدةٌ عن الاسم — يجب أن تليه بمسافة 6 فقط');
    expect(t.takeException(), isNull);
  });
}
