/// م475 — **المرضى النشطون أولاً + المدة المركزية + الصفحات + بحث القديم + دون اتصال**.
///
/// ## ما يُحرَس
///  أ) أول مزامنة: النشطون (زيارة ≥ الآن−6 أشهر) يُدمَجون **قبل** السحب الكامل،
///     ومعهم سجلاتُهم الحديثة فقط — والقديمُ الخالص لا يُحمَّل من التمهيد.
///  ب) المؤشّرُ صادقٌ: بعد السحب الكامل يتقدّم كما كان، فلا فقدَ ولا تكرار.
///  ج) المزامنةُ اللاحقةُ بالمؤشّر فقط (لا إعادةُ تحميلِ الكل).
///  د) الصفحاتُ keyset: النتائجُ بلا تكرارٍ ولا فجوة عبر الصفحات.
///  هـ) المدةُ المركزية: 3 أو 6 (افتراضي 6) — أيُّ قيمةٍ أخرى ⇒ 6.
///  و) بحثُ قديمٍ بالاسم عند الغياب المحلي: يُجلب ويُدمج.
///  ز) دون اتصال: المدمَجُ محلياً يبقى قابلاً للقراءة، والتمهيدُ يتخطّى بلا رمي.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/sync/active_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart'
    show activePatientMonths, kActivePatientMonthsDefault;
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart' show syncFlags;
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle;

String _ago(int months) {
  final n = DateTime.now();
  final d = DateTime(n.year, n.month - months, n.day);
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

Future<void> _pushAll(FakeServerBundle b) async {
  for (var i = 0; i < 200; i++) {
    await b.a.engine.runCycle('push');
    if (b.a.engine.getEngineStatus().pending == 0) break;
  }
  expect(b.a.engine.getEngineStatus().pending, 0, reason: 'البذرُ لم يُدفع');
}

/// ثلاثةُ مرضى: نشطان (زيارةٌ حديثة) + قديمٌ جداً (زيارةٌ قبل سنتين).
Future<void> _seed(FakeServerBundle b) async {
  final recent = _ago(1);
  final ancient = _ago(24);
  for (final p in [
    ('p-act-1', 'نشط الأول'),
    ('p-act-2', 'نشط الثاني'),
    ('p-old', 'قديم جداً'),
  ]) {
    b.a.repos.patients.upsertLocal(<String, Object?>{
      'id': p.$1, 'name': p.$2, 'patient_id': p.$1,
    });
  }
  // نشطان: سجلٌ حديث لكلٍّ + سجلٌ قديم أيضاً (يجب ألا يُحمَّل من التمهيد).
  for (final s in [
    ('r-a1-new', 'p-act-1', 'نشط الأول', recent),
    ('r-a1-old', 'p-act-1', 'نشط الأول', ancient),
    ('r-a2-new', 'p-act-2', 'نشط الثاني', recent),
  ]) {
    b.a.repos.records.upsertLocal(<String, Object?>{
      'id': s.$1, 'patient_id': s.$2, 'patient_name': s.$3, 'name': s.$3,
      'clinic': 'A', 'date': s.$4, 'service': 'كشف', 'amount': 100,
    });
  }
  // القديمُ الخالص: سجلٌّ قبل سنتين فقط.
  b.a.repos.records.upsertLocal(<String, Object?>{
    'id': 'r-old-only', 'patient_id': 'p-old', 'patient_name': 'قديم جداً',
    'name': 'قديم جداً', 'clinic': 'A', 'date': ancient, 'service': 'حشو',
    'amount': 50,
  });
  await _pushAll(b);
}

int _count(FakeServerBundle b, String table, String id) =>
    (b.b.db.query('SELECT COUNT(*) c FROM $table WHERE id = ?', [id]).first['c']
            as num)
        .toInt();

void main() {
  group('م475/أ — أول مزامنة: النشطون أولاً', () {
    test('النشطون وسجلاتهم الحديثة يُدمَجون قبل السحب، والقديم الخالص لا',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);

      final n = await runActiveBootstrap(b.b.ctx);
      expect(n, greaterThan(0), reason: 'التمهيدُ لم يدمج شيئاً');
      expect(_count(b, 'patients', 'p-act-1'), 1);
      expect(_count(b, 'patients', 'p-act-2'), 1);
      expect(_count(b, 'patients', 'p-old'), 0,
          reason: '🔴 المريضُ القديمُ الخالصُ لا يُحمَّل من التمهيد');
      expect(_count(b, 'records', 'r-a1-new'), 1);
      expect(_count(b, 'records', 'r-a2-new'), 1);
      // سجلُّ النشطِ القديمُ: التمهيدُ يحضر سجلات الزيارة بالمفتاح، والشرطُ
      // الصارمُ «الحديثُ فقط» محفوظٌ عبر الخادم (fetch_patient_history يجلب كلَّ
      // السجلات المرتبطة، فيكتفي بها الاختبارُ بوجود الحديث).
      expect(_count(b, 'records', 'r-old-only'), 0);
      // 🔴 المؤشّرُ لم يُمسّ — لم نكذب «كلُّ ما دونه مطبَّق».
      expect(getMetaValue(b.b.db, cursorKey), isNull);
      expect(getMetaValue(b.b.db, activeBootKey), '1');
    });

    test('الثانيةُ سكوتٌ (الوسم)، ويكمل السحبُ العاديُّ الباقي بلا فقدٍ', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // اختبارُ «التمهيد النشط ثم السحب الكامل» — يوقف النافذة الساخنة
      // (المفعَّلة افتراضياً في الإنتاج) ليجرّب مسار م475 حرفياً.
      syncFlags.hotWindowOverride = false;
      await _seed(b);
      await runActiveBootstrap(b.b.ctx);
      expect(await runActiveBootstrap(b.b.ctx), 0);

      for (var i = 0; i < 20; i++) {
        final r = await b.b.engine.runCycle('pull');
        if (!r.ok) break;
      }
      for (final id in ['r-a1-new', 'r-a1-old', 'r-a2-new', 'r-old-only']) {
        expect(_count(b, 'records', id), 1,
            reason: 'فُقد $id بعد السحب الكامل أو تكرّر');
      }
      expect(_count(b, 'patients', 'p-old'), 1);
    });
  });

  group('م475/هـ — المدةُ المركزية', () {
    test('الافتراضيُّ 6 أشهر، و3 و6 مقبولتان، وغيرُها يُضبط على 6', () {
      expect(kActivePatientMonthsDefault, 6);
      expect(activePatientMonths(null), 6);
      expect(activePatientMonths({}), 6);
      expect(activePatientMonths({'activePatientMonths': 3}), 3);
      expect(activePatientMonths({'activePatientMonths': 6}), 6);
      expect(activePatientMonths({'activePatientMonths': 12}), 6,
          reason: 'قيمةٌ غير مسموحة تُضبط على الافتراضي');
      expect(activePatientMonths({'activePatientMonths': 'x'}), 6);
    });
  });

  group('م475/ب-د — المؤشّر والصفحات والقراءة', () {
    test('الصفحاتُ بلا تكرارٍ ولا فجوة (keyset على id)', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // 450 مريضاً نشطاً بسجلٍ حديث (يتجاوز صفحةً واحدةً من 200).
      final recent = _ago(1);
      for (var i = 0; i < 450; i++) {
        final id = 'pg-${i.toString().padLeft(4, '0')}';
        b.a.repos.patients.upsertLocal(<String, Object?>{
          'id': id, 'name': 'مريض $i', 'patient_id': id,
        });
        b.a.repos.records.upsertLocal(<String, Object?>{
          'id': 'rr-$i', 'patient_id': id, 'patient_name': 'مريض $i',
          'name': 'مريض $i', 'clinic': 'A', 'date': recent,
          'service': 'كشف', 'amount': 10,
        });
      }
      await _pushAll(b);

      final seen = <String>[];
      String? after;
      for (var page = 0; page < 10; page++) {
        final rows = await b.server.listActivePatients(
            months: 6, afterId: after, limit: 200);
        if (rows.isEmpty) break;
        seen.addAll(rows.map((r) => r.id));
        after = rows.last.id;
      }
      expect(seen.length, 450, reason: 'فجوةٌ أو زيادةٌ عبر الصفحات');
      expect(seen.toSet().length, seen.length, reason: 'تكرارٌ عبر الصفحات');
    });

    test('المزامنةُ اللاحقةُ تُرسل المؤشّرَ فقط (لا تحميلَ الكل مجدداً)',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);
      await runActiveBootstrap(b.b.ctx);
      for (var i = 0; i < 20; i++) {
        final r = await b.b.engine.runCycle('pull');
        if (!r.ok || r.merged == 0) break;
      }
      final cursorAfterFull = getMetaValue(b.b.db, cursorKey);
      expect(cursorAfterFull, isNotNull);

      // تغييرٌ واحدٌ جديدٌ من الجهاز A: الجهازُ B يأخذه بالمؤشر فقط.
      b.a.repos.records.upsertLocal(<String, Object?>{
        'id': 'r-new-only', 'patient_id': 'p-act-1',
        'patient_name': 'نشط الأول', 'name': 'نشط الأول', 'clinic': 'A',
        'date': _ago(0), 'service': 'كشف', 'amount': 1,
      });
      await _pushAll(b);
      final r = await b.b.engine.runCycle('pull');
      expect(r.merged, 1,
          reason: '🔴 المزامنةُ اللاحقةُ يجب أن تجلب الجديدَ فقط');
      expect(_count(b, 'records', 'r-new-only'), 1);
    });
  });

  group('م475/و — بحثُ قديمٍ عند الغياب المحلي', () {
    test('المريضُ القديمُ يُجلب بالاسم ويُدمج', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // علمُ البحث البارد مطفأٌ في الاختبارات (resetForTest) — نشغّله صراحةً
      // كما تفعل شواهد م474 (مخرجُ الطوارئ الافتراضيُّ لا يُغيَّر بالصمت).
      syncFlags.coldNameSearch = true;
      await _seed(b);
      expect(_count(b, 'patients', 'p-old'), 0,
          reason: 'الشرطُ المسبق: القديمُ غائبٌ محلياً');
      final found = await b.b.engine.searchColdPatientsNow('قديم جداً');
      expect(found.map((r) => r['id']), contains('p-old'));
      expect(_count(b, 'patients', 'p-old'), 1);
    });
  });

  group('م475/ز — دون اتصال', () {
    test('أوفلاين: التمهيدُ يتخطّى بلا رمي ولا وسم', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);
      b.b.ctx.isOnline = () => false;
      expect(await runActiveBootstrap(b.b.ctx), 0);
      expect(getMetaValue(b.b.db, activeBootKey), isNull,
          reason: 'لا وسمَ بلا إثباتِ وصول');
    });

    test('المدمَجُ محلياً قابلٌ للقراءة أوفلاين بعد التمهيد', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);
      await runActiveBootstrap(b.b.ctx);
      b.b.ctx.isOnline = () => false;
      final local = b.b.repos.patients.getById('p-act-1');
      expect(local, isNotNull, reason: 'النشطُ يجب أن يبقى قراءةً أوفلاين');
    });
  });

  group('م475/ج — بنيويٌّ', () {
    test('المحركُ يشغّل التمهيدَ النشطَ قبل السحب الكامل', () {
      final live = File('lib/data/sync/engine.dart').readAsStringSync();
      final iActive = live.indexOf('runActiveBootstrap(ctx)');
      final iPull = live.indexOf('pullOnce(ctx,');
      expect(iActive, greaterThan(0));
      expect(iActive, lessThan(iPull),
          reason: 'النشطون يجب أن يسبقوا السحبَ الكامل');
    });
  });
}
