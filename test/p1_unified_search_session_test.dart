/// البحث الموحّد (قرار المالك 2026-10-22) — **جلسةُ البحث الواحدة** مع توأم
/// الخادم `FakeSyncServer.searchPatientsV2` (نظيرُ هجرة 0110 بدلالتها).
///
/// ## ما يُحرَس
///  أ — 20 ثم «المزيد» 20 بلا تكرارٍ ولا فجوة (keyset ثابت بكسر تعادلٍ بالمعرّف).
///  ب — ترتيبُ الدلاء: تامّ > بادئة (الاسم أو أيُّ كلمة) > احتواء > مشابه،
///      والهاتفُ والرقمُ التامّان في الدلو 0.
///  ج — 🔴 الردُّ المتقادمُ يُسقَط (ناقلٌ مؤجَّلٌ يُكمل «أح» بعد «أحمد»).
///  د — «تعذّر الاتصال» ≠ «لا نتائج» (عطلٌ محقون · أوفلاين بلا نداء).
///  ه — مريضٌ على الخادم وحدَه يظهر، والخادميُّ يحلّ محلَّ المحليّ بالمعرّف.
///  و — مربعُ العيادة يرى نتائجَ عيادته وحدَها، واسمُ العيادة من الإعدادات.
///  ز — المهلةُ تجمع الضغطات في نداءٍ واحد (ساعةُ الاختبار المزيّفة لا الحائط).
///  ح — بنيويّ: الهجرتان بنمط 0097 (INVOKER · auth.uid() · سحبُ anon).
///
/// ## الشاهدُ السالب
///  اختبارُ (ج) يسقط إن حُذف حارسُ التقادم في `PatientSearchSession._fetch`
///  (السطر `if (_disposed || token != _token) return;` **بعد** `await`): يصل
///  ردُّ «أح» المتأخّرُ فيكتب «أحلام» فوق نتائج «أحمد» ⇒ `hits` تحوي معرّفين.
///  ويسقط اختبارُ (أ) إن حُذف `_serverIds.add` (منعُ التكرار) مع خادمٍ يعيد
///  حدَّ الصفحة مرّتين (`_DupBoundary` أدناه يحاكي ذلك).
library;

import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/data/search/patient_search_session.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

void _seed(FakeSyncServer s, String id, String name,
    {String clinic = 'ع1', String phone = '', String fileCode = ''}) {
  final byId = s.rows.putIfAbsent('patients', () => {});
  byId[id] = SrvRow(
    payload: <String, Object?>{
      'id': id,
      'name': name,
      'phone': phone,
      'file_code': fileCode,
    },
    hlc: null,
    deleted: false,
    clinicId: clinic,
    serverSeq: byId.length + 1,
    txid: byId.length + 1,
  );
}

PatientSearchSession _session(
  UnifiedPatientSearchTransport t, {
  bool Function()? online,
  String? Function()? clinic,
  LocalPatientSearch? local,
}) =>
    PatientSearchSession(
      transport: () => t,
      isOnline: online ?? () => true,
      clinicFilter: clinic,
      localSearch: local,
    );

/// ناقلٌ مؤجَّل: يحبس ردَّ استعلامٍ بعينه حتى يُفتح بوابُه — لمحاكاة شبكةٍ
/// تُعيد الردودَ بغير ترتيبِ إرسالها.
class _GatedTransport implements UnifiedPatientSearchTransport {
  _GatedTransport(this.inner);
  final FakeSyncServer inner;
  final Map<String, Completer<void>> gates = {};

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    final g = gates[query];
    if (g != null) await g.future;
    return inner.searchPatientsV2(query: query, after: after, limit: limit);
  }
}

/// خادمٌ «يكرّر حدَّ الصفحة»: الصفحةُ التالية تبدأ بآخر صفٍّ من السابقة —
/// ما يحدث لخادمٍ يقارن keyset بـ`>=` خطأً. الجلسةُ يجب ألّا تكرّره.
class _DupBoundary implements UnifiedPatientSearchTransport {
  _DupBoundary(this.inner);
  final FakeSyncServer inner;

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    final res =
        await inner.searchPatientsV2(query: query, after: after, limit: limit);
    if (after == null || !res.ok) return res;
    final prev = await inner.searchPatientsV2(query: query, limit: 50);
    final boundary = prev.rows.firstWhere((r) => r.id == after.id);
    // Preserve the duplicate boundary without violating the requested raw limit.
    return PatientSearchResult.ok([boundary, ...res.rows].take(limit).toList());
  }
}

void main() {
  group('أ — 20 ثم 20 بلا تكرار', () {
    test('45 «أحمد»: 20 · 40 · 45 ثم لا مزيد، والمعرّفاتُ فريدةٌ مرتّبة',
        () async {
      final srv = FakeSyncServer();
      for (var i = 0; i < 45; i++) {
        _seed(srv, 'p-${i.toString().padLeft(3, '0')}',
            'أحمد ${i.toString().padLeft(2, '0')}');
      }
      final s = _session(srv);
      addTearDown(s.dispose);

      await s.runNow('أحمد');
      expect(s.hits.length, 20);
      expect(s.hasMore, isTrue);
      expect(s.status, PatientSearchStatus.results);

      await s.loadMore();
      expect(s.hits.length, 40);
      expect(s.hasMore, isTrue);

      await s.loadMore();
      expect(s.hits.length, 45);
      expect(s.hasMore, isFalse, reason: 'الصفحةُ الأخيرةُ أقصرُ من الحدّ');

      final ids = s.hits.map((h) => h.id).toList();
      expect(ids.toSet().length, ids.length, reason: 'تكرارٌ عبر الصفحات');
      final sorted = [...ids]..sort();
      expect(ids, sorted,
          reason: 'دلوٌ واحد (بادئة) ⇒ الترتيبُ بالاسم المطبَّع ثم المعرّف');
      // «المزيد» بعد النهاية لا يسأل الخادم.
      final calls = srv.searchCalls;
      await s.loadMore();
      expect(srv.searchCalls, calls);
    });

    test('🔴 خادمٌ يكرّر حدَّ الصفحة ⇒ الجلسةُ لا تعرض الصفَّ مرّتين', () async {
      final srv = FakeSyncServer();
      for (var i = 0; i < 30; i++) {
        _seed(srv, 'd-${i.toString().padLeft(3, '0')}', 'سالم $i');
      }
      final s = _session(_DupBoundary(srv));
      addTearDown(s.dispose);
      await s.runNow('سالم');
      await s.loadMore();
      final ids = s.hits.map((h) => h.id).toList();
      expect(ids.length, 30);
      expect(ids.toSet().length, 30, reason: 'صفُّ الحدِّ ظهر مرّتين');
    });

    test('keyset الخادم وحدَه: صفحاتٌ متتاليةٌ بلا تداخل (عقد 0110)', () async {
      final srv = FakeSyncServer();
      for (var i = 0; i < 25; i++) {
        // أسماءٌ متطابقةٌ تماماً ⇒ كسرُ التعادل بالمعرّف وحدَه.
        _seed(srv, 'same-${i.toString().padLeft(2, '0')}', 'نفس الاسم');
      }
      final p1 = await srv.searchPatientsV2(query: 'نفس الاسم', limit: 10);
      final last = p1.rows.last;
      final p2 = await srv.searchPatientsV2(
        query: 'نفس الاسم',
        after: PatientSearchCursor(
            bucket: last.bucket, sortKey: last.sortKey, id: last.id),
        limit: 10,
      );
      expect(p1.rows.map((r) => r.id).toSet().intersection(
          p2.rows.map((r) => r.id).toSet()), isEmpty);
      expect(p2.rows.first.id.compareTo(last.id), greaterThan(0));
    });
  });

  group('ب — ترتيبُ الدلاء', () {
    test('تامّ > بادئة > احتواء > مشابه، والهمزةُ تُطوى', () async {
      final srv = FakeSyncServer();
      _seed(srv, 'b2', 'علي أحمد'); // بادئةُ كلمة
      _seed(srv, 'b0', 'أحمد'); // تامّ
      _seed(srv, 'b3', 'محمدأحمد'); // احتواء
      _seed(srv, 'b1', 'أحمد علي'); // بادئة الاسم
      _seed(srv, 'b4', 'احمب'); // مشابه (trigram) لا احتواء
      _seed(srv, 'zz', 'سارة'); // لا علاقة
      final s = _session(srv);
      addTearDown(s.dispose);
      await s.runNow('إحمد'); // همزةٌ تحتية في الاستعلام
      expect(s.hits.map((h) => h.id).toList(), ['b0', 'b1', 'b2', 'b3', 'b4']);
      expect(s.hits.map((h) => h.bucket).toList(), [0, 1, 1, 2, 3]);
    });

    test(
      'Arabic token order, repeated spaces and whole words rank before substring',
      () async {
        final srv = FakeSyncServer();
        _seed(srv, 'exact', 'مُحَمَّد   عَلي');
        _seed(srv, 'prefix', 'محمد علي خالد');
        _seed(srv, 'reordered', 'علي محمد');
        _seed(srv, 'contains', 'سالممحمد علي');
        final s = _session(srv);
        addTearDown(s.dispose);
        await s.runNow('محمد علي');
        expect(s.hits.map((h) => h.id), [
          'exact',
          'prefix',
          'reordered',
          'contains',
        ]);
      },
    );

    test('fuzzy keyset reaches beyond old 200-row cap', () async {
      final srv = FakeSyncServer();
      for (var i = 0; i < 245; i++) {
        _seed(srv, 'p-${i.toString().padLeft(3, '0')}', 'احمب');
      }
      final s = _session(srv);
      addTearDown(s.dispose);
      await s.runNow('أحمد');
      expect(s.hits.length, 20);
      var actions = 0;
      while (s.hasMore && actions++ < 20) {
        await s.loadMore();
      }
      expect(s.hasMore, isFalse);
      expect(s.hits.length, 245);
      expect(s.hits.map((r) => r.id).toSet().length, 245);
    });

    test('الهاتفُ التامّ والرقمُ التامّ في الدلو 0، واحتواءُ الهاتف 2', () async {
      final srv = FakeSyncServer();
      _seed(srv, 'ph-exact', 'مريض أ', phone: '0955123456');
      _seed(srv, 'ph-part', 'مريض ب', phone: '0955123999');
      _seed(srv, 'fc', 'مريض ج', fileCode: '777XJ');
      final s = _session(srv);
      addTearDown(s.dispose);

      await s.runNow('٠٩٥٥١٢٣٤٥٦'); // أرقامٌ عربية
      expect(s.hits.first.id, 'ph-exact');
      expect(s.hits.first.bucket, 0);

      await s.runNow('0955123');
      expect(s.hits.map((h) => h.id).toSet(), {'ph-exact', 'ph-part'});
      expect(s.hits.every((h) => h.bucket == 2), isTrue);

      await s.runNow(' 777xj ');
      expect(s.hits.single.id, 'fc');
      expect(s.hits.single.bucket, 0);
    });

    test('محارفُ LIKE حرفيّةٌ لا نمط: «%» لا يطابق الجميع', () async {
      final srv = FakeSyncServer();
      _seed(srv, 'x1', 'أحمد');
      _seed(srv, 'x2', 'سارة');
      final s = _session(srv);
      addTearDown(s.dispose);
      await s.runNow('%%');
      expect(s.hits, isEmpty);
      expect(s.status, PatientSearchStatus.noResults);
    });
  });

  group('ج — 🔴 الردُّ المتقادمُ يُسقَط', () {
    test('ردُّ «أح» المتأخّرُ لا يكتب فوق نتائج «أحمد»', () async {
      final srv = FakeSyncServer();
      _seed(srv, 'ahmad', 'أحمد');
      _seed(srv, 'ahlam', 'أحلام');
      final t = _GatedTransport(srv);
      final slow = Completer<void>();
      t.gates['أح'] = slow;
      final s = _session(t);
      addTearDown(s.dispose);

      final first = s.runNow('أح'); // عالقٌ عند البوابة
      await s.runNow('أحمد'); // يكتمل أوّلاً
      expect(s.hits.map((h) => h.id).toList(), ['ahmad']);

      slow.complete(); // الآن يصل الردُّ القديم
      await first;
      expect(s.hits.map((h) => h.id).toList(), ['ahmad'],
          reason: '🔴 الردُّ المتقادمُ كُتب فوق الأحدث');
      expect(s.query, 'أحمد');
    });

    test('«المزيد» لاستعلامٍ قديمٍ يُسقَط أيضاً', () async {
      final srv = FakeSyncServer();
      for (var i = 0; i < 30; i++) {
        _seed(srv, 'k-${i.toString().padLeft(2, '0')}', 'كريم $i');
      }
      _seed(srv, 'other', 'هدى');
      final t = _GatedTransport(srv);
      final s = _session(t);
      addTearDown(s.dispose);
      await s.runNow('كريم');
      expect(s.hasMore, isTrue);
      final gate = Completer<void>();
      t.gates['كريم'] = gate;
      final more = s.loadMore(); // عالق
      await s.runNow('هدى');
      gate.complete();
      await more;
      expect(s.hits.map((h) => h.id).toList(), ['other']);
    });
  });

  group('د — «تعذّر الاتصال» ≠ «لا نتائج»', () {
    test('عطلٌ محقونٌ ⇒ error/unreachable، وإعادةُ المحاولة ⇒ noResults',
        () async {
      final srv = FakeSyncServer()..failSearches = 1;
      final s = _session(srv);
      addTearDown(s.dispose);
      await s.runNow('زقحث');
      expect(s.status, PatientSearchStatus.error);
      expect(s.failure, PatientSearchFailure.unreachable);
      await s.retry();
      expect(s.status, PatientSearchStatus.noResults);
      expect(s.failure, isNull);
    });

    test('أوفلاين ⇒ error/offline بلا أيِّ نداء للخادم', () async {
      final srv = FakeSyncServer();
      _seed(srv, 'a', 'أحمد');
      final s = _session(srv, online: () => false);
      addTearDown(s.dispose);
      await s.runNow('أحمد');
      expect(s.status, PatientSearchStatus.error);
      expect(s.failure, PatientSearchFailure.offline);
      expect(srv.searchCalls, 0);
    });

    test('أوفلاين مع نتائج محلية ⇒ results ويبقى الخطأ ظاهراً', () async {
      final srv = FakeSyncServer();
      final s = _session(
        srv,
        online: () => false,
        local: (q) => const [PatientSearchHit(id: 'loc', name: 'أحمد')],
      );
      addTearDown(s.dispose);
      await s.runNow('أحمد');
      expect(s.status, PatientSearchStatus.results);
      expect(s.failure, PatientSearchFailure.offline);
      expect(s.hits.single.isLocal, isTrue);
    });
  });

  group('ه — مريضٌ على الخادم وحدَه + الدمجُ بالمعرّف', () {
    test('المحليُّ فارغ ⇒ يظهر الخادميُّ، ونظيرُ المعرّف يحلّ محلَّ المحليّ',
        () async {
      final srv = FakeSyncServer();
      _seed(srv, 'srv-only', 'سارة الهدف', fileCode: '777XJ');
      _seed(srv, 'both', 'سارة القديمة');
      final s = _session(
        srv,
        local: (q) => const [
          // Replacement requires the same exact ID AND presentation clinic.
          PatientSearchHit(id: 'both', name: 'سارة القديمة', clinicId: 'ع1'),
          PatientSearchHit(id: 'local-only', name: 'سارة المحلية', clinicId: 'ع1'),
        ],
      );
      addTearDown(s.dispose);
      await s.runNow('سارة');
      final byId = {for (final h in s.hits) h.id: h};
      expect(byId.keys.toSet(), {'srv-only', 'both', 'local-only'});
      expect(byId['srv-only']!.isLocal, isFalse);
      expect(byId['srv-only']!.fileCode, '777XJ');
      expect(byId['both']!.isLocal, isFalse,
          reason: 'صفُّ الخادم يحلّ محلَّ المحليّ بالمعرّف نفسِه');
      expect(byId['local-only']!.isLocal, isTrue);
      expect(s.hits.where((h) => h.id == 'both').length, 1);
      expect(s.serverHits.map((h) => h.id).toSet(), {'srv-only', 'both'});
    });
  });

  group('و — مربعُ العيادة', () {
    test('clinicFilter يقصر النتائجَ على clinic_id', () async {
      final srv = FakeSyncServer();
      _seed(srv, 'c1', 'منى أ', clinic: 'ع1');
      _seed(srv, 'c2', 'منى ب', clinic: 'ع2');
      _seed(srv, 'c3', 'منى ج', clinic: ' ع1 ');
      final s = _session(srv, clinic: () => 'ع1');
      addTearDown(s.dispose);
      await s.runNow('منى');
      expect(s.hits.map((h) => h.id).toSet(), {'c1', 'c3'});
      expect(s.clinicFilter, 'ع1');
    });

    test('clinicDisplayName: الاسمُ المضبوطُ وإلا المعرّفُ نفسُه', () {
      expect(clinicDisplayName('ع1', const [' ع1 ', 'ع2']), ' ع1 ');
      expect(clinicDisplayName('عيادة محذوفة', const ['ع1']), 'عيادة محذوفة');
      expect(clinicDisplayName('  ', const ['ع1']), '');
    });
  });

  group('ز — المهلة', () {
    testWidgets('ثلاثُ ضغطاتٍ داخل المهلة ⇒ نداءٌ واحدٌ بالنصّ الأخير',
        (tester) async {
      final srv = FakeSyncServer();
      _seed(srv, 'a', 'أحمد');
      final s = _session(srv);
      s.setQuery('أ');
      s.setQuery('أح');
      s.setQuery('أحم');
      expect(s.status, PatientSearchStatus.loading);
      await tester.pump(const Duration(milliseconds: 299));
      expect(srv.searchCalls, 0, reason: 'سُئل الخادمُ قبل انقضاء المهلة');
      await tester.pump(const Duration(milliseconds: 2));
      await tester.pump();
      expect(srv.searchCalls, 1);
      expect(s.hits.single.id, 'a');
      s.dispose(); // يُلغي أيَّ مؤقّتٍ قبل نهاية الاختبار.
    });

    test('حرفٌ واحدٌ لا يُرسَل للخادم (idle للخادم، المحليُّ وحدَه)', () async {
      final srv = FakeSyncServer();
      final s = _session(srv);
      addTearDown(s.dispose);
      await s.runNow('أ');
      expect(s.serverActive, isFalse);
      expect(srv.searchCalls, 0);
      expect(s.status, PatientSearchStatus.noResults);
      s.setQuery('');
      expect(s.status, PatientSearchStatus.idle);
    });
  });

  group('ح — الهجرتان (بنيويّ)', () {
    test('0110: INVOKER · auth.uid() · سحبُ anon · ترتيبٌ ثنائيّ · تهريب', () {
      final sql = File('supabase/migrations/0110_search_patients_v2.sql')
          .readAsStringSync();
      expect(sql, contains('function public.search_patients_v2('));
      expect(sql, contains('security invoker'));
      expect(sql, contains('user_id = auth.uid()'));
      expect(sql, contains('from public, anon'));
      expect(sql, contains('to authenticated'));
      expect(sql, contains('set search_path = public, extensions, pg_temp'));
      expect(sql, contains("escape '\\'"));
      expect(sql, contains('collate "C"'));
      expect(sql, contains('least(coalesce(p_limit, 20), 50)'));
      // لا مساسَ بمسارات الكتابة ولا استبدالَ لدالّةٍ مفهرسة.
      expect(sql.contains('function public.apply_changes'), isFalse);
      expect(sql.contains('create or replace function public.norm_name'),
          isFalse,
          reason: 'norm_name مفهرسة — تُنشأ إن غابت فقط ولا تُستبدل');
    });

    test('0111: الاحتواءُ مع p_kind، وتقسيةٌ مشروطةٌ بالوجود', () {
      final sql = File(
              'supabase/migrations/0111_restore_contains_search_and_harden.sql')
          .readAsStringSync();
      expect(sql, contains('function public.search_patients_paged('));
      expect(sql, contains("p_kind = 'name'"));
      expect(sql, contains("like '%' || qq.nq_esc || '%' escape '\\'"));
      expect(sql, contains('returns setof public.sync_rows'));
      expect(sql, contains('to_regprocedure'));
      expect(sql, contains('has_function_privilege'));
      expect(sql, contains('fetch_patient_history(text,integer)'));
      expect(sql.contains('function public.pull_changes'), isFalse);
    });
  });
}
