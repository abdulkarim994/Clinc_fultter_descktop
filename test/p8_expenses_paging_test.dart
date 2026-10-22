/// المرحلة 8 — المصروفات: صفحاتٌ بلا تكرارٍ، بحثٌ وقسمٌ داخل الفترة،
/// وإجمالياتٌ **متطابقةٌ بالقرش** مع المسار القديم (`sumMoney(getByMonth)`).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/money.dart' show sumMoney, toCents;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/expenses_repository.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _owner = 'p8-exp-owner';
const _month = '2026-08';
const _cats = ['cleaning', 'dental', 'other'];

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late ExpensesRepository ex;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('p8_exp_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'c' * 64);
    db.setOwnerUid(_owner);
    repos = Repositories(db);
    ex = repos.expenses;
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  void put(String id, String cat, String title, num amount, String date,
      {String note = '', int mod = 0}) {
    ex.upsert({
      'id': id,
      'category': cat,
      'title': title,
      'amount': amount,
      'date': date,
      'note': note,
      'payment': 'كاش',
    });
    db.execute('UPDATE expenses SET _mod = ? WHERE id = ?', [mod, id]);
  }

  /// 130 بنداً في آب بتواريخَ و`_mod` **متعادلة عمداً** (يختبر فاصلَ id).
  void seed() {
    for (var i = 0; i < 130; i++) {
      put(
        'e${i.toString().padLeft(3, '0')}',
        _cats[i % 3],
        'بند $i',
        5 + i * 0.25,
        '2026-08-${(1 + i % 28).toString().padLeft(2, '0')}',
        note: i % 7 == 0 ? 'ملاحظة خاصة' : '',
        mod: i % 3,
      );
    }
    put('sp-pct', 'other', 'خصم 50% نقداً', 12.5, '2026-08-03');
    put('sp-us', 'other', 'رقم_خاص', 7.25, '2026-08-04');
    put('sp-bs', 'other', r'مسار a\b', 3, '2026-08-05');
    // خارج الفترة / محذوف / حسابٌ آخر — لا تدخل أبداً.
    put('jul', 'other', 'تموز', 1000, '2026-07-31');
    put('sep', 'other', 'أيلول', 2000, '2026-09-01');
    put('del', 'other', 'محذوف', 3000, '2026-08-10');
    db.execute("UPDATE expenses SET _deleted = 1 WHERE id = 'del'");
    db.execute(
        "INSERT INTO expenses (id, category, title, amount, date, _deleted, "
        "owner_uid) VALUES ('foreign', 'other', 'غريب', 4000, '2026-08-11', 0, "
        "'someone-else')");
  }

  /// الترتيبُ المرجعيّ: date ↓ ثم _mod ↓ ثم id ↓ على getByMonth (المسار القديم).
  List<JMap> expected({String? category, String q = ''}) {
    final rows = [
      for (final r in ex.getByMonth(_month, category: category))
        if (q.isEmpty ||
            '${r['title'] ?? ''}'.contains(q) ||
            '${r['note'] ?? ''}'.contains(q))
          r,
    ];
    rows.sort((a, b) {
      final c = '${b['date']}'.compareTo('${a['date']}');
      if (c != 0) return c;
      final m = ((b['_mod'] as num?) ?? 0).compareTo((a['_mod'] as num?) ?? 0);
      if (m != 0) return m;
      return '${b['id']}'.compareTo('${a['id']}');
    });
    return rows;
  }

  List<String> walk({String? category, String q = '', int limit = 50}) {
    final ids = <String>[];
    ExpenseCursor? cur;
    for (var guard = 0; guard < 1000; guard++) {
      final pg = ex.pageByMonth(_month,
          category: category, query: q, limit: limit, after: cur);
      ids.addAll([for (final r in pg.items) '${r['id']}']);
      if (!pg.hasMore) return ids;
      cur = pg.next;
    }
    fail('لا ينتهي التصفّح');
  }

  group('الصفحات', () {
    test('بلا تكرارٍ ولا فقدٍ وبنفس الترتيب (صفحات 50)', () {
      seed();
      final ids = walk();
      final want = [for (final r in expected()) '${r['id']}'];
      expect(ids.length, ids.toSet().length, reason: 'تكرار');
      expect(ids, want);
      expect(ids.length, 133);
      expect(ids.contains('jul') || ids.contains('sep'), isFalse);
      expect(ids.contains('del') || ids.contains('foreign'), isFalse);
    });

    test('أحجامٌ صغيرةٌ تقطع وسط التعادل (7 و1)', () {
      seed();
      final want = [for (final r in expected()) '${r['id']}'];
      for (final lim in [7, 1, 133, 500]) {
        final ids = walk(limit: lim);
        expect(ids, want, reason: 'limit=$lim');
      }
    });

    test('الصفحةُ الأولى 50 بالضبط وhasMore صادق', () {
      seed();
      final pg = ex.pageByMonth(_month);
      expect(pg.items.length, 50);
      expect(pg.hasMore, isTrue);
      expect(pg.next, isNotNull);
    });

    test('🔴 مفتاحُ التصفّح: بندٌ جديدٌ في القمّة بين صفحتين لا يُكرّر ولا يُسقط', () {
      seed();
      final first = ex.pageByMonth(_month, limit: 50);
      // يصل بندٌ هو الأحدثُ قبل «عرض المزيد» (OFFSET كان سيُكرّر آخرَ بندٍ).
      put('zzz-new', 'other', 'وصل الآن', 1, '2026-08-28', mod: 99);
      final second = ex.pageByMonth(_month, limit: 50, after: first.next);
      final a = [for (final r in first.items) '${r['id']}'];
      final b = [for (final r in second.items) '${r['id']}'];
      expect(a.toSet().intersection(b.toSet()), isEmpty);
      expect(b.contains('zzz-new'), isFalse,
          reason: 'الجديدُ فوق المؤشّر — يظهر عند إعادة التحميل لا هنا');
    });
  });

  group('القسم والبحث داخل الفترة', () {
    test('فلتر القسم', () {
      seed();
      for (final c in _cats) {
        expect(walk(category: c),
            [for (final r in expected(category: c)) '${r['id']}'],
            reason: c);
      }
    });

    test('بحثٌ بالوصف والملاحظة (+ قسم)', () {
      seed();
      expect(walk(q: 'ملاحظة'),
          [for (final r in expected(q: 'ملاحظة')) '${r['id']}']);
      expect(walk(q: 'بند 12'),
          [for (final r in expected(q: 'بند 12')) '${r['id']}']);
      expect(walk(category: 'dental', q: 'ملاحظة'),
          [for (final r in expected(category: 'dental', q: 'ملاحظة')) '${r['id']}']);
      expect(walk(q: 'لا يوجد أبداً'), isEmpty);
    });

    test('🔴 هروبُ % و_ و\\ : تُبحث كرموزٍ لا كمحارف بدل', () {
      seed();
      expect(walk(q: '%'), ['sp-pct']);
      expect(walk(q: '_'), ['sp-us']);
      expect(walk(q: r'\'), ['sp-bs']);
      // لو لم يُهرَب `%` لطابق كلَّ البنود (133).
      expect(walk(q: '%').length, lessThan(133));
    });

    test('البحثُ لا يخرج عن الفترة', () {
      seed();
      expect(walk(q: 'تموز'), isEmpty);
      expect(walk(q: 'أيلول'), isEmpty);
    });
  });

  group('الإجماليات = المسار القديم بالقرش', () {
    test('monthTotal == sumMoney(getByMonth)', () {
      seed();
      final old = sumMoney(ex.getByMonth(_month), 'amount');
      expect(toCents(ex.monthTotal(_month)), toCents(old));
      expect(ex.monthTotal(_month), old);
    });

    test('أرقامٌ عربيةٌ في المبلغ تُحسب كما في المسار القديم', () {
      seed();
      final before = toCents(ex.monthTotal(_month));
      db.execute("UPDATE expenses SET amount = '٧٥' WHERE id = 'sp-us'");
      final old = sumMoney(ex.getByMonth(_month), 'amount');
      expect(toCents(ex.monthTotal(_month)), toCents(old));
      // 7.25 صار 75 ⇒ +67.75 (6775 قرشاً) — يثبت أنّ النصَّ العربيَّ حُسب لا أُهمل.
      expect(toCents(ex.monthTotal(_month)) - before, 6775);
    });

    test('ملخّصُ القسم = مجموعُ صفوفه بالقروش وعددُها', () {
      seed();
      for (final c in _cats) {
        final rows = ex.getByMonth(_month, category: c);
        final s = ex.periodSummary(_month, category: c);
        expect(s.count, rows.length, reason: c);
        expect(s.cents, toCents(sumMoney(rows, 'amount')), reason: c);
      }
    });

    test('ملخّصُ البحث = مجموعُ المطابِقات وحدها', () {
      seed();
      final rows = expected(q: 'ملاحظة');
      final s = ex.periodSummary(_month, query: 'ملاحظة');
      expect(s.count, rows.length);
      expect(s.cents, toCents(sumMoney(rows, 'amount')));
      expect(s.cents, lessThan(ex.periodSummary(_month).cents));
    });

    test('شهرٌ فارغٌ: صفرٌ وصفحةٌ فارغة', () {
      seed();
      expect(ex.monthTotal('2020-01'), 0);
      final pg = ex.pageByMonth('2020-01');
      expect(pg.items, isEmpty);
      expect(pg.hasMore, isFalse);
      expect(pg.next, isNull);
    });
  });

  group('الفهارس', () {
    test('idx_expenses_cat_date و idx_expenses_date موجودان', () {
      for (final n in ['idx_expenses_cat_date', 'idx_expenses_date']) {
        expect(
            db.query("SELECT name FROM sqlite_master WHERE name = ?", [n]),
            isNotEmpty,
            reason: n);
      }
    });
  });
}
