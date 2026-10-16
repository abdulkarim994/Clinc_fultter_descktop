/// م343 — 🔴 **بطءُ تبويب الديون على المكتب** (بلاغُ المالك 2026-09-03)
///
/// ## القياسُ قبل التغيير (`test/perf/m343_debts_desktop_probe.dart`)
///
/// على حجم الحساب المبلَّغ (`ibabd981` — 1,600 دَين، 20,147 صفاً، مقيسٌ
/// تجميعياً بلا صفوف):
///
/// | ما قِيس | مث |
/// |---|---|
/// | `debts.getAll()` | 21 |
/// | **`sortByDateNewest` على 1,600** | **112** |
/// | أوّلُ إطارٍ للشاشة (بعد طرح خطِّ الأساس 230) | ~375 |
/// | **حرفٌ واحدٌ في البحث** | **335** |
///
/// ⇒ الجذرُ مزدوج: (١) `byDateNewestFirst` يستدعي `DateTime.tryParse` **مرّتين
/// في كلِّ مقارنة** — ~35 ألفَ تحليلٍ للفرزة الواحدة؛ (٢) الشاشةُ **تُعيد
/// الفرزَ كلَّه مع كلِّ حرفٍ** يُكتب في البحث (`_filtered` يفرز في `build`).
///
/// ## الإصلاحُ — بلا تغييرِ ترتيبٍ ولا رقم
///
/// (١) `sortByDateNewest` يحسب مفتاحَ كلِّ صفٍّ **مرّةً** ثم يفرز (تزيينٌ
///     ثم فرزٌ ثم تجريد) — بالمعيار نفسِه حرفاً: التاريخُ تنازلياً، ثم
///     `_activityAt`، ثم المعرّفُ تنازلياً.
/// (٢) الشاشتان (المكتبُ والهاتف — قاعدةُ المنصّتين) تفرزان **مرّةً لكلِّ
///     قائمةِ ديونٍ جديدة** وتُرشّحان القائمةَ المفروزةَ مع كلِّ حرف؛
///     والترشيحُ يحفظ الترتيبَ النسبيَّ فالنتيجةُ هي هي.
library;

import 'dart:io';
import 'dart:math';

import 'package:dental_clinic_flutter/features/archive/month_stats.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

String _live(String p) => File(p).readAsLinesSync().where((l) {
  final t = l.trimLeft();
  return !t.startsWith('//') && !t.startsWith('///');
}).join('\n');

/// المُقارِنُ القديمُ حرفاً — مرجعُ التكافؤ. (نسخةٌ مستقلّةٌ كي لا تتغيّر مع
/// الكود المُصلَح.)
num _dateKey(JMap r) {
  final s = '${r['date'] ?? ''}';
  if (s.isEmpty) return 0;
  return DateTime.tryParse(s)?.millisecondsSinceEpoch ?? 0;
}

num _activity(JMap r) {
  final a = r['_activityAt'];
  final n = a is num ? a : (a is String ? num.tryParse(a) ?? 0 : 0);
  if (n.isFinite && n > 0) return n;
  return _dateKey(r);
}

int _legacy(JMap a, JMap b) {
  final ad = _dateKey(a), bd = _dateKey(b);
  if (ad != bd) return bd.compareTo(ad);
  final ak = _activity(a), bk = _activity(b);
  if (ak != bk) return bk.compareTo(ak);
  final ai = '${a['id'] ?? ''}', bi = '${b['id'] ?? ''}';
  return ai.compareTo(bi) < 0 ? 1 : (ai.compareTo(bi) > 0 ? -1 : 0);
}

List<JMap> _fixture(int n, int seed) {
  final rnd = Random(seed);
  final dates = <String>[
    '', '2026-09-01', '2026-09-01', '2026-08-15', '2025-01-01',
    'ليس تاريخاً', '2026-09-03', '2024-12-31', '2026-09-01',
  ];
  return [
    for (var i = 0; i < n; i++)
      {
        'id': 'd${rnd.nextInt(n * 3)}', // معرّفاتٌ قد تتكرّر — تعادلٌ كامل
        'date': dates[rnd.nextInt(dates.length)],
        if (rnd.nextBool()) '_activityAt': 1700000000000 + rnd.nextInt(9000),
        'remaining': rnd.nextInt(500),
      },
  ];
}

void main() {
  group('م343/أ — التكافؤ: الترتيبُ الجديدُ هو القديمُ حرفاً', () {
    test('على 2,000 صفٍّ بتعادلاتٍ وتواريخَ فارغةٍ وفاسدة — نفسُ الترتيب', () {
      for (final seed in const [1, 7, 42]) {
        final rows = _fixture(2000, seed);
        final legacy = [...rows]..sort(_legacy);
        final fresh = sortByDateNewest(rows);
        // بالمفاتيح لا بالهوية: عند تعادلٍ **كاملٍ** (نفسُ التاريخ والنشاط
        // والمعرّف) يجوز للفرز غيرِ المستقرّ ترتيبٌ مختلفٌ للصفَّين — وهو
        // ما كان يقع مع القديم أيضاً، فليس انحداراً.
        String k(JMap r) => '${_dateKey(r)}|${_activity(r)}|${r['id']}';
        expect(fresh.map(k).toList(), legacy.map(k).toList(),
            reason: '🔴 ترتيبٌ مختلفٌ عن المرجع (بذرة $seed)');
        expect(fresh.length, rows.length);
      }
    });

    test('فحصٌ مضادّ: المرجعُ ليس تافهاً — يفصل التاريخَ عن المعرّف فعلاً', () {
      final rows = <JMap>[
        {'id': 'a', 'date': '2026-01-01'},
        {'id': 'b', 'date': '2026-09-01'},
        {'id': 'c', 'date': ''},
      ];
      final s = sortByDateNewest(rows).map((r) => r['id']).toList();
      expect(s, ['b', 'a', 'c'], reason: 'الأحدثُ أوّلاً والفارغُ آخراً');
    });
  });

  group('م343/ب — 🔴 الفرزُ لا يُعاد مع كلِّ حرف', () {
    for (final f in const [
      'lib/features/desktop/screens/debts_desktop.dart',
      'lib/features/finance/debts_section.dart',
    ]) {
      test('🔴 $f: _filtered لا يفرز — يُرشّح قائمةً مفروزةً مذكَّرة', () {
        final live = _live(f);
        final i = live.indexOf('_filtered(');
        expect(i, greaterThan(0), reason: 'دالّةُ _filtered غيرُ موجودة');
        final body = live.substring(i, live.indexOf('\n  }', i));
        expect(
          body.contains('sortByDateNewest('),
          isFalse,
          reason:
              '🔴 الفرزُ داخلَ _filtered ⇒ 1,600 دَينٍ تُفرز مع كلِّ حرفٍ '
              'يُكتب في البحث (قِيس: 112 مث للفرزة)',
        );
        expect(
          live.contains('_sortedDebts('),
          isTrue,
          reason: 'قائمةٌ مفروزةٌ تُحسب مرّةً لكلِّ قائمةِ ديونٍ جديدة',
        );
      });
    }
  });

  group('م343/ج — 🔴 المفتاحُ يُحسب مرّةً لكلِّ صفٍّ لا مرّتين لكلِّ مقارنة', () {
    test('🔴 sortByDateNewest تُزيّن ثم تفرز (لا DateTime.tryParse في المقارِن)',
        () {
      // م82 — انتقل المنطقُ المحضُ إلى `core/finance` (اتجاهُ الاعتماد).
      final live = _live('lib/core/finance/month_stats.dart');
      final i = live.indexOf('List<JMap> sortByDateNewest(');
      expect(i, greaterThan(0));
      final body = live.substring(i, live.indexOf('\n}', i));
      expect(
        body.contains('byDateNewestFirst)'),
        isFalse,
        reason:
            '🔴 الفرزُ بالمقارِن المباشر يحلّل التاريخَ نصّياً ~35 ألفَ مرّةٍ '
            'لـ1,600 صفّ — المفتاحُ يُحسب مرّةً لكلِّ صفّ',
      );
    });
  });
}
