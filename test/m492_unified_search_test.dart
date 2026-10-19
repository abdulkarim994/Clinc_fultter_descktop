/// م492 — **البحثُ الموحّد: «10 ثم المزيد»** (قبولُ الوثيقة).
///
/// ## القبولُ المنصوص
///  ١. مريضٌ غيرُ موجودٍ محلياً ⇒ بطاقةٌ خلال < 2s على خادمٍ وهميٍّ ببياناتٍ
///     كبيرة.
///  ٢. الضغطُ على البطاقة يفتح الملفَّ بالبيانات الكاملة (مسارٌ موجودٌ يبقى).
///  ٣. لا تكرارَ بين النتائج المحليّة والخادميّة، والترتيبُ محفوظٌ عبر
///     الصفحات.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/sync/feature_flags.dart' show syncFlags;
import 'package:dental_clinic_flutter/data/sync/patient_search_session.dart';
import 'package:dental_clinic_flutter/data/sync/server_search.dart'
    show fetchServerSearchPage;
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle;

Future<void> _until(
  bool Function() ok, {
  Duration timeout = const Duration(seconds: 2),
  String reason = 'لم يتحقّق الشرطُ في الوقت',
}) async {
  final sw = Stopwatch()..start();
  while (!ok()) {
    if (sw.elapsed > timeout) fail('$reason (${sw.elapsedMilliseconds}ms)');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('١ — المحليُّ فوراً والخادمُ بعد المهلة', () {
    test('مريضٌ غيرُ محليّ: بطاقةٌ خادميّةٌ خلال أقلَّ من ثانيتين', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // بياناتٌ «كبيرة» على الخادم: 400 مريض، ثلاثةٌ منهم بمطابقة الاسم.
      for (var i = 0; i < 400; i++) {
        b.a.repos.patients.upsertLocal(<String, Object?>{
          'id': 'big-${i.toString().padLeft(3, '0')}',
          'name': i < 3 ? 'أحمَد $i' : 'مريض رقم $i',
          'phone': '0912${i.toString().padLeft(6, '0')}',
          'file_code': '${300 + i}AB',
        });
      }
      await b.a.sync();

      // جهازُ B فارغٌ محلياً — البحثُ لا يجد شيئاً فيُشعِل الخادم.
      final s = PatientSearchSession(ctx: b.b.ctx);
      addTearDown(s.dispose);
      final sw = Stopwatch()..start();
      s.update('احمد');
      expect(s.localCount, 0, reason: 'لا شيءَ محلياً — هذا شرطُ السيناريو');
      await _until(() => s.hasServerHits,
          timeout: const Duration(seconds: 2),
          reason: 'البطاقةُ الخادميّةُ لم تظهر');
      sw.stop();
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      expect(s.hits.where((h) => h.isServer).length, 3);
      expect(s.hits.first.isServer, isTrue);
    });

    test('محليٌّ ≥ 10 ⇒ لا سؤالَ للخادم (بندُ العتبة)', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      for (var i = 0; i < 15; i++) {
        b.a.repos.patients.upsertLocal(<String, Object?>{
          'id': 'srv-$i',
          'name': 'نور $i',
          'phone': '09130000${i.toString().padLeft(2, '0')}',
        });
      }
      await b.a.sync();
      final b2 = FakeServerBundle();
      addTearDown(b2.dispose);
      // 12 مريضاً محلياً على جهاز B — فوق سقف الـ10.
      for (var i = 0; i < 12; i++) {
        b2.b.repos.patients.upsertLocal(<String, Object?>{
          'id': 'loc-$i',
          'name': 'نور محلي $i',
        });
      }
      final s = PatientSearchSession(ctx: b2.b.ctx);
      addTearDown(s.dispose);
      s.update('نور');
      expect(s.localCount, 10, reason: 'السقفُ المحليُّ 10');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(s.hasServerHits, isFalse,
          reason: 'المحليُّ كفى — لا نداءَ خادم (ولو بعد المهلة)');
    });
  });

  group('٣ — الدمجُ بلا تكرارٍ والترتيبُ عبر الصفحات', () {
    test('مكرَّرٌ محلي/خادمي يظهر مرةً، وصفحاتُ keyset بلا فجوة', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // الخادم: 25 مريضاً مطابقاً + واحدٌ سيبقى محلياً على B أيضاً.
      b.a.repos.patients.upsertLocal(<String, Object?>{
        'id': 'dup-1', 'name': 'أحمد الدوبل', 'phone': '0911111111',
      });
      for (var i = 0; i < 25; i++) {
        b.a.repos.patients.upsertLocal(<String, Object?>{
          'id': 'ser-${i.toString().padLeft(3, '0')}',
          'name': 'أحمد سيرفر $i',
          'phone': '0922${i.toString().padLeft(6, '0')}',
        });
      }
      await b.a.sync();
      // B يملك dup-1 محلياً (فلا يظهر مرتين عند مجيئه من الخادم).
      b.b.repos.patients.upsertLocal(<String, Object?>{
        'id': 'dup-1', 'name': 'أحمد الدوبل', 'phone': '0911111111',
      });

      final s = PatientSearchSession(ctx: b.b.ctx, pageSize: 10);
      addTearDown(s.dispose);
      s.update('أحمد');
      expect(s.localCount, 1);
      await _until(() => s.hasServerHits);
      expect(s.hits.first.id, 'dup-1');
      expect(s.hits.where((h) => h.id == 'dup-1').length, 1,
          reason: 'لا تكرارَ بين المسارين');

      // «عرض المزيد» حتى النفاد.
      var guard = 0;
      while (s.serverHasMore && guard++ < 10) {
        await s.loadMore();
      }
      final ids = s.hits.map((h) => h.id).toList();
      expect(ids.toSet().length, ids.length, reason: 'تكرارٌ عبر الصفحات');
      final serverIds = s.hits.where((h) => h.isServer).map((h) => h.id).toList();
      expect(serverIds.length, 25, reason: 'فجوةٌ: نقصَ صفٌّ خادمي');
      expect(serverIds, List<String>.from(serverIds)..sort(),
          reason: 'الترتيبُ محفوظٌ (keyset تصاعدياً)');
      expect(ids.first, 'dup-1', reason: 'المحليُّ أولاً');
    });
  });

  group('٢ — الضغطُ على البطاقة يفتح بالبيانات الكاملة (المسارُ القائم)', () {
    test('الجلبُ عند الطلب يُدمج الصفَّ كاملاً محلياً', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      b.a.repos.patients.upsertLocal(<String, Object?>{
        'id': 'sp-full',
        'name': 'سارة الكاملة',
        'phone': '0955123456',
        'file_code': '777XJ',
        'last_visit': '2026-09-01',
      });
      b.a.repos.records.upsertLocal(<String, Object?>{
        'id': 'r-full',
        'name': 'سارة الكاملة',
        'patient_name': 'سارة الكاملة',
        'patient_id': 'sp-full',
        'clinic': 'A',
        'date': '2026-09-01',
        'service': 'كشف',
        'amount': 30,
      });
      await b.a.sync();

      // البطاقةُ خفيفة: الجدولُ المحليُّ فارغٌ — والبياناتُ تُكتب عند الطلب
      // فقط (نفسُ مسار openPatientProfileByName: fetchPatientHistoryNow).
      // الافتراضُ في حزمة الاختبار مطفأ (resetForTest في FakeServerBundle).
      syncFlags.historyOnOpen = true;
      final page =
          await fetchServerSearchPage(b.b.ctx, query: 'سارة');
      expect(page.rows.map((r) => r.id), ['sp-full']);
      expect(b.b.repos.patients.getById('sp-full'), isNull,
          reason: 'البطاقةُ لا تُكتب محلياً');

      final merged = await b.b.engine
          .fetchPatientHistoryNow(key: 'sp-full', name: 'سارة الكاملة');
      expect(merged, greaterThan(0), reason: 'مسارُ الفتح موجودٌ ويجلب');
      final row = b.b.repos.patients.getById('sp-full');
      expect(row, isNotNull);
      expect('${row!['phone'] ?? ''}', '0955123456');
      expect('${row['file_code'] ?? ''}', '777XJ');
    });
  });

  group('الأوفلاين والتحرير', () {
    test('بلا شبكة: محليٌّ فقط، بلا رميٍ ولا تحميلٍ معلَّق', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      b.b.repos.patients.upsertLocal(<String, Object?>{
        'id': 'off-1', 'name': 'أحمد أوفلاين',
      });
      b.b.ctx.isOnline = () => false;
      final s = PatientSearchSession(ctx: b.b.ctx);
      addTearDown(s.dispose);
      s.update('احمد');
      expect(s.localCount, 1);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(s.serverBusy, isFalse);
      expect(s.hasServerHits, isFalse);
    });

    test('تغييرُ الاستعلام يُلغي استجابةَ القديم (لا بطاقاتَ عالقة)', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      b.a.repos.patients.upsertLocal(<String, Object?>{
        'id': 'q-1', 'name': 'أحمد القديم',
      });
      await b.a.sync();
      final s = PatientSearchSession(ctx: b.b.ctx);
      addTearDown(s.dispose);
      s.update('أحمد');
      s.update('سالم'); // تغيّر قبل انتهاء المهلة
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(s.hits.where((h) => h.id == 'q-1'), isEmpty,
          reason: 'بطاقةُ استعلامٍ ملغى يجب ألّا تلتصق');
      expect(s.query, 'سالم');
    });
  });

  group('حرّاسُ المصدر — المربّعاتُ مربوطةٌ بالجلسة', () {
    test('البوابةُ والأرشيفُ والديونُ تستعمل الجلسةَ الموحّدة', () {
      final gateway =
          File('lib/features/patients/patients_tab.dart').readAsStringSync();
      expect(gateway, contains('patient_search_session.dart'));
      expect(gateway, contains('PatientSearchSession('));
      expect(gateway, contains("Key('server-search-more')"));
      expect(gateway, contains("Key('cp-server-hit-"));
      final archive = File('lib/features/patients/archive_search_section.dart')
          .readAsStringSync();
      expect(archive, contains('patient_search_session.dart'));
      expect(archive, contains('PatientSearchSession('));
      final debts =
          File('lib/features/finance/debts_section.dart').readAsStringSync();
      expect(debts, contains('patient_search_session.dart'));
      expect(debts, contains('PatientSearchSession('));
      final debtsDesk = File(
              'lib/features/desktop/screens/debts_desktop.dart')
          .readAsStringSync();
      expect(debtsDesk, contains('patient_search_session.dart'));
      expect(debtsDesk, contains('PatientSearchSession('));
    });
  });
}
