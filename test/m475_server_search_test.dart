/// م475/ه-2 — البحث الخادميّ المقسَّم: التصنيف + الصفحات + الأوفلاين + عزل الحسابات.
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart' show syncFlags;
import 'package:dental_clinic_flutter/data/sync/server_search.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle;

Future<void> _seed(FakeServerBundle b) async {
  // 30 مريضاً باسم مشترك «أحمد» + أرقام وملفات متمايزة.
  for (var i = 0; i < 30; i++) {
    final id = 'sp-${i.toString().padLeft(3, '0')}';
    b.a.repos.patients.upsertLocal(<String, Object?>{
      'id': id,
      'name': 'أحمد $i',
      'patient_id': id,
      'phone': '0944${i.toString().padLeft(6, '0')}',
      'file_code': '${200 + i}PJ',
    });
  }
  b.a.repos.patients.upsertLocal(<String, Object?>{
    'id': 'sp-target', 'name': 'سارة الهدف', 'patient_id': 'sp-target',
    'phone': '0955123456', 'file_code': '777XJ',
  });
  for (var i = 0; i < 40; i++) {
    b.a.repos.records.upsertLocal(<String, Object?>{
      'id': 'rs-$i', 'patient_id': 'sp-${(i % 30).toString().padLeft(3, '0')}',
      'patient_name': 'أحمد ${i % 30}', 'name': 'أحمد ${i % 30}',
      'clinic': 'A', 'date': '2026-09-01', 'service': 'كشف', 'amount': 1,
    });
  }
  for (var i = 0; i < 200; i++) {
    await b.a.engine.runCycle('push');
    if (b.a.engine.getEngineStatus().pending == 0) break;
  }
}

void main() {
  _coldFileGroup();
  setUp(() => syncFlags.resetForTest());

  group('التصنيف', () {
    test('الهاتف بأرقامٍ ≥7 (بالعربية والشرطات)', () {
      expect(classifyServerQuery('0955123456'), ServerSearchKind.phone);
      expect(classifyServerQuery('٠٩٥٥-123-456'), ServerSearchKind.phone);
    });
    test('رقم الملف بالصيغة المعتمدة أو بادئتها', () {
      expect(classifyServerQuery('777XJ'), ServerSearchKind.file);
      expect(classifyServerQuery('101'), ServerSearchKind.file);
      expect(classifyServerQuery('DENT 777-XJ'), ServerSearchKind.file);
    });
    test('الاسم ما عدا ذلك، والقصير جداً لا يُصنَّف', () {
      expect(classifyServerQuery('أحمد'), ServerSearchKind.name);
      expect(classifyServerQuery('أ'), isNull);
      expect(classifyServerQuery('  '), isNull);
    });
  });

  group('الصفحات', () {
    test('الاسم المشترك يُسلَّم بصفحاتٍ بلا تكرارٍ ولا فجوة', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);
      final seen = <String>[];
      String? after;
      for (var i = 0; i < 10; i++) {
        final p = await fetchServerSearchPage(b.b.ctx,
            query: 'أحمد', afterId: after, limit: 10);
        if (p.rows.isEmpty) break;
        seen.addAll(p.rows.map((r) => r.id));
        after = p.lastId;
        if (!p.hasMore) break;
      }
      expect(seen.length, 30, reason: 'فجوةٌ أو زيادةٌ عبر الصفحات');
      expect(seen.toSet().length, seen.length, reason: 'تكرارٌ عبر الصفحات');
    });

    test('الهاتف يعيد مريضاً واحداً بعينه', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);
      final p = await fetchServerSearchPage(b.b.ctx, query: '0955123456');
      expect(p.rows.map((r) => r.id), ['sp-target']);
      expect(p.hasMore, isFalse);
    });

    test('رقم الملف يعيد المطابق بالبادئة', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);
      final p = await fetchServerSearchPage(b.b.ctx, query: '777');
      expect(p.rows.map((r) => r.id), ['sp-target']);
    });

    test('م483 — البحث لا يُدمِج محلياً (بطاقاتٌ مؤقتة)', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);
      // جهازٌ B فارغٌ من المرضى: البحثُ لا يكتبُ في `patients` بعدَ م483.
      expect(b.b.db.query('SELECT COUNT(*) c FROM patients').first['c'], 0);
      final p = await fetchServerSearchPage(b.b.ctx, query: '0955123456');
      expect(p.rows.map((r) => r.id), ['sp-target']);
      expect(p.merged, 0,
          reason: 'م483: لا كتابةَ في جدول patients عند البحث');
      b.b.ctx.isOnline = () => false;
      expect(b.b.repos.patients.getById('sp-target'), isNull,
          reason: 'البطاقةُ مؤقتةٌ حتى اختيارها (فيجلبُ open_patient_profile)');
    });
  });

  group('دون اتصال والعزل', () {
    test('أوفلاين: صفحةٌ فارغةٌ بلا رمي', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await _seed(b);
      b.b.ctx.isOnline = () => false;
      final p = await fetchServerSearchPage(b.b.ctx, query: 'أحمد');
      expect(p.rows, isEmpty);
      expect(p.hasMore, isFalse);
    });
  });
}

// --- م475/و-3: الملف القديم — تخزين meta ومنع الجلب المزدوج + أوفلاين ---
void _coldFileGroup() {
  group('م475/و-3 — ملف المريض القديم', () {
    setUp(() => syncFlags.resetForTest());

    test('الجلبُ يُخزَّن بوسم meta فلا يُعاد ضمن النافذة', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.historyOnOpen = true;
      syncFlags.coldNameSearch = true;
      await _seed(b);
      final first = await b.b.engine.fetchPatientHistoryNow(
          key: 'sp-target', name: 'سارة الهدف');
      final second = await b.b.engine.fetchPatientHistoryNow(
          key: 'sp-target', name: 'سارة الهدف');
      expect(second, 0, reason: 'جلبٌ ثانٍ ضمن نافذة الصلاحية غير مطلوب');
      expect(first, greaterThanOrEqualTo(0));
    });

    test('لا جلبَ مزدوجاً لمريضٍ جارٍ', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.historyOnOpen = true;
      syncFlags.coldNameSearch = true;
      await _seed(b);
      final a = b.b.engine.fetchPatientHistoryNow(
          key: 'sp-target', name: 'سارة الهدف');
      final c = b.b.engine.fetchPatientHistoryNow(
          key: 'sp-target', name: 'سارة الهدف');
      final results = await Future.wait([a, c]);
      expect(results.where((r) => r > 0).length <= 1, isTrue,
          reason: 'الجلبُ المتزامنُ يجب أن يُدمج مرةً واحدة');
    });

    test('أوفلاين: لا جلبَ ولا رمي', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.historyOnOpen = true;
      syncFlags.coldNameSearch = true;
      await _seed(b);
      b.b.ctx.isOnline = () => false;
      expect(
          await b.b.engine.fetchPatientHistoryNow(
              key: 'sp-target', name: 'سارة الهدف'),
          0);
    });
  });
}
