/// اختبارات م266 (خارطةُ الطريق د — مسارُ القراءة) — نسخةٌ واحدةٌ لا اثنتان.
///
/// ## التشريحُ المقيس عند 100 ألف صف
///
/// | المرحلة | الزمن |
/// |---|---|
/// | `SELECT *` الخام من SQLite | 882 مث |
/// | `SELECT` الأعمدةِ الساخنةِ وحدَها | 450 مث |
/// | تحليلُ مدوّنة `data` (105 حرفاً/صف) | 182 مث |
/// | **`getAll()` كاملاً** | **1,357 مث** |
///
/// أي أن **475 مث** — أكثرَ من ثلث الكلفة — ليست استعلاماً ولا تحليلاً،
/// بل **عملُ دارت فوقهما**. وجذرُها أن `LocalDb.query` يُخصّص خريطةً لكلِّ
/// صفٍّ، ثم `parseRowData` يُخصّص **ثانيةً** فوقها: مئتا ألفِ خريطةٍ
/// لقراءةِ مئةِ ألفِ صف.
///
/// والنسخةُ الثانيةُ **دفاعيّةٌ بلا خصم**: الخريطةُ طازجةٌ من `query` ولم
/// يرَها أحدٌ بعد. فـ`parseRowDataInPlace` يعمل عليها في مكانها،
/// و`parseRowData` يبقى كما هو للمُستدعين الذين قد يمرّرون خريطةً مشتركة.
///
/// ## ما يحرسه هذا الاختبار
///   • **النتيجةُ متطابقةٌ حرفاً بحرف** بين المسارين — على صفٍّ فيه مدوّنةٌ
///     تدهس عموداً، وعلى صفٍّ بلا مدوّنة، وعلى مدوّنةٍ فاسدة.
///   • **`parseRowData` ما زال ينسخ**: تمريرُ خريطةٍ مشتركةٍ لا يُعدّلها.
///   • ولا رقمَ ماليٌّ يتغيّر: مجاميعُ جدولٍ حقيقيٍّ متطابقةٌ قبلَ وبعد.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  group('م266/أ — المسارانِ يُنتجان الشيءَ نفسَه بالضبط', () {
    test('🔴 مدوّنةٌ تدهس عموداً: نفسُ الأسبقية في الاثنين', () {
      // العقدُ الأصليّ: حقولُ المدوّنة **تدهس** حقولَ الأعمدة عند التصادم.
      // انقلابُ الأسبقية هنا يغيّر قيمةً معروضةً بلا أيِّ رسالة.
      final row = {
        'id': 'r1',
        'amount': 100,
        'patient_name': 'من العمود',
        '_deleted': 0,
        'data': jsonEncode({'amount': 250, 'phone': '0911', 'name': 'من المدوّنة'}),
      };
      final a = parseRowData(Map<String, Object?>.from(row))!;
      final b = parseRowDataInPlace(Map<String, Object?>.from(row));
      expect(jsonEncode(a), jsonEncode(b));
      expect(a['amount'], 250, reason: 'المدوّنةُ تدهس العمود — عقدٌ قائم');
      expect(a['name'], 'من المدوّنة');
      expect(a.containsKey('_deleted'), isFalse);
      expect(b.containsKey('_deleted'), isFalse);
    });

    test('صفٌّ بلا مدوّنة، ومدوّنةٌ فاسدة، ومدوّنةٌ ليست كائناً', () {
      for (final data in [null, '', 'ليس JSON', '[1,2,3]', '"نص"']) {
        final row = {'id': 'x', 'amount': 7, '_deleted': 0, 'data': data};
        final a = parseRowData(Map<String, Object?>.from(row))!;
        final b = parseRowDataInPlace(Map<String, Object?>.from(row));
        expect(jsonEncode(a), jsonEncode(b), reason: 'اختلافٌ عند data=$data');
        expect(a['amount'], 7, reason: 'مدوّنةٌ فاسدةٌ يجب ألا تُضيع الصف');
      }
    });

    test('🔴 و`parseRowData` ما زال ينسخ (لا يُعدّل خريطةَ المُستدعي)', () {
      final shared = {'id': 'r', 'data': jsonEncode({'k': 1}), '_deleted': 0};
      final copy = Map<String, Object?>.from(shared);
      parseRowData(shared);
      expect(jsonEncode(shared), jsonEncode(copy),
          reason: 'لو صار ينسخُ في مكانه لتغيّرت خرائطُ مُستدعين لا يتوقّعون '
              'ذلك — وهو عطلٌ صامتٌ يظهر بعيداً عن موضعه');
    });
  });

  group('م266/ب — لا يتغيّر رقمٌ ماليٌّ بقرش', () {
    late Directory tmp;
    late ProviderContainer c;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m266_');
      c = ProviderContainer(
          overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
      final repos = c.read(reposProvider);
      final rows = <Map<String, Object?>>[];
      for (var i = 0; i < 400; i++) {
        rows.add({
          'id': 'r$i',
          'name': 'مريض ${i % 40}',
          'patient_name': 'مريض ${i % 40}',
          'clinic': 'ع1',
          'phone': '09${100000000 + (i % 40)}',
          'service': 'حشو',
          'amount': 100 + (i % 373),
          'payment': i.isEven ? 'كاش' : 'تحويل',
          'date': '2026-08-${((i % 28) + 1).toString().padLeft(2, '0')}',
          'teeth': [11, 12],
          'notes': 'ملاحظةُ الزيارة $i',
        });
      }
      repos.records.bulkUpsert(rows);
    });

    tearDown(() {
      c.dispose();
      tmp.deleteSync(recursive: true);
    });

    test('المجموعُ والعددُ وكلُّ حقلٍ في كلِّ صف — مطابقٌ للمسار الناسخ', () {
      final repos = c.read(reposProvider);
      final fast = repos.records.getAll();

      // المسارُ القديم حرفياً: نفسُ الاستعلام ثم `parseRowData` الناسخ.
      final raw = repos.records.db
          .query('SELECT * FROM records WHERE _deleted = 0 ORDER BY rowid');
      final slow = [for (final r in raw) parseRowData(r)!];

      expect(fast.length, slow.length);
      expect(fast.length, 400);
      final byId = {for (final r in slow) '${r['id']}': r};
      for (final f in fast) {
        final s = byId['${f['id']}']!;
        expect(jsonEncode(f), jsonEncode(s), reason: 'الصفُّ ${f['id']}');
      }

      num sum(List<Map<String, Object?>> l) =>
          l.fold<num>(0, (a, r) => a + (r['amount'] as num));
      expect(sum(fast), sum(slow));
      expect(sum(fast) > 0, isTrue, reason: 'إثباتٌ على أرقامٍ حقيقية');
    });
  });

  group('م266/ج — حارسٌ بنيويّ: النسخةُ الثانيةُ لا تعود', () {
    test('🔴 لا مستودعَ يستعمل الناسخَ على مخرجاتِ استعلامٍ طازجة', () {
      final hits = <String>[];
      for (final f in Directory('lib/data/repositories')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        if (liveCode(f.path).contains('parseRowData(r)!')) hits.add(f.path);
      }
      expect(hits, isEmpty,
          reason: 'تخصيصٌ ثانٍ لكلِّ صفٍّ عاد: $hits');
    });

    test('والناسخُ الدفاعيُّ باقٍ للمُستدعين الآخرين', () {
      final live = liveCode('lib/data/db/local_db.dart');
      expect(live.contains('Row? parseRowData(Row? row)'), isTrue,
          reason: 'حذفُه يجبر كلَّ مُستدعٍ على النسخ يدوياً — والنسيانُ '
              'يعني تعديلاً في مكانه على خريطةٍ مشتركة');
      expect(live.contains('Row parseRowDataInPlace(Row row)'), isTrue);
    });
  });
}
