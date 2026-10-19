/// م495 — **من مسحِ الباركود إلى الملفِّ المعروض** على جهازٍ لم يرَ المريضَ.
///
/// ## القبولُ المنصوصُ (وثيقة «الظهور الفوري»)
///  ١. كودٌ غيرُ موجودٍ محلياً ⇒ ملفٌّ كاملٌ معروضٌ < 2s ثم صفٌّ محليٌّ
///     سليمٌ — **بلا تكرارٍ عند مسحٍ ثانٍ**.
///  ٢. كودٌ موجودٌ محلياً ⇒ **صفرُ نداءِ شبكة**.
///
/// ## ملاحظةُ تصميم (انحرافٌ موثَّقٌ عن نصِّ الوثيقة)
/// الوثيقةُ اقترحت هجرةَ 0108 (`patient_by_code`) تعيد الصفَّ بحقول العرض —
/// وهي **موجودةٌ فعلاً** منذ م384 بهجرة 0097 `search_patients_by_file_code`:
/// مطابقةٌ تامّةٌ · INVOKER + RLS + `auth.uid()` + سقف، وتعيد الصفَّ كاملاً
/// بالمعرّف. فإضافةُ دالةٍ ثانيةٍ موازيةٍ تخالف قاعدةَ المشروع المعلنة في
/// م492 («لا دالةَ ثانيةَ موازية») — والمقيسُ أنّ الناقصَ كان **سلوكَ
/// العميل**: فرعُ `onServer` كان يعرض رسالةً ولا يجلب. فأُغلق هنا بالمسالك
/// القائمة نفسِها (fetchPatientHistoryNow → promoteFetchedPatient → الفتح).
library;

import 'dart:io' show File, SocketException;

import 'package:dental_clinic_flutter/data/db/local_tiers.dart'
    show kTierHot;
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart'
    show syncFlags;
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show FileCodeSearchTransport;
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart'
    show promoteFetchedPatient;
import 'package:dental_clinic_flutter/features/patients/file_code_lookup.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle;

/// نقلٌ مزيَّفٌ يعدُّ النداءات — لإثبات «صفرَ نداءِ شبكة».
class _CountingTransport implements FileCodeSearchTransport {
  int calls = 0;

  @override
  Future<List<Map<String, Object?>>> searchPatientsByFileCode(
      String code) async {
    calls++;
    return const [];
  }
}

/// نقلٌ يرمي — محاكاةُ انقطاعِ الشبكة.
class _ThrowingTransport implements FileCodeSearchTransport {
  @override
  Future<List<Map<String, Object?>>> searchPatientsByFileCode(
      String code) async {
    throw const SocketException('no network');
  }
}

void main() {
  group('١ — كودٌ غيرُ محلي: جلبٌ كاملٌ وفتحٌ بلا تكرار', () {
    test('من المسح إلى ملفٍّ كاملٍ < 2s، والصفُّ يُرقّى ساخناً', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.historyOnOpen = true;

      // الخادمُ يعرف المريضَ كاملاً: صفٌّ + سجلان + دين.
      b.a.repos.patients.upsertLocal(<String, Object?>{
        'id': 'code-1',
        'name': 'كود المريض',
        'patient_id': 'code-1',
        'phone': '0918887777',
        'file_code': '888ZZ',
        'last_visit': '2026-08-01',
      });
      for (var i = 0; i < 2; i++) {
        b.a.repos.records.upsertLocal(<String, Object?>{
          'id': 'cr-$i',
          'name': 'كود المريض',
          'patient_name': 'كود المريض',
          'patient_id': 'code-1',
          'clinic': 'A',
          'date': '2026-08-0${i + 1}',
          'service': 'كشف',
          'amount': 40,
        });
      }
      b.a.repos.debts.upsertLocal(<String, Object?>{
        'id': 'cd-1',
        'name': 'كود المريض',
        'patient_name': 'كود المريض',
        'patient_id': 'code-1',
        'clinic': 'A',
        'service': 'كشف',
        'date': '2026-08-01',
        'amount': 100,
        'paid': 0,
        'remaining': 100,
        'status': 'unpaid',
      });
      await b.a.sync();

      // جهازُ B لم يرَ المريضَ قطّ.
      final sw = Stopwatch()..start();
      final hit = await lookupFileCodeFull(
        b.b.repos.patients,
        '888ZZ',
        transport: b.b.ctx.transport,
      );
      expect(hit.kind, FileCodeLookupKind.onServer);
      expect(hit.serverRows, hasLength(1));
      expect(hit.serverRows.single['id'], 'code-1');

      final merged = await b.b.engine
          .fetchPatientHistoryNow(key: 'code-1', name: 'كود المريض');
      expect(merged, greaterThan(0), reason: 'الملفُّ الكاملُ وصل فعلاً');
      promoteFetchedPatient(b.b.db, patientKeys: ['code-1']);
      sw.stop();
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)),
          reason: 'من المسح إلى الملف: قِيس ${sw.elapsedMilliseconds}ms');

      // صفٌّ محليٌّ سليم: اسم/هاتف/كود + سجلاتُه وديونُه.
      final row = b.b.repos.patients.getById('code-1');
      expect(row, isNotNull);
      expect('${row!['file_code'] ?? ''}', '888ZZ');
      expect('${row['phone'] ?? ''}', '0918887777');
      expect(b.b.db.query('SELECT COUNT(*) c FROM records').first['c'], 2);
      expect(b.b.db.query('SELECT COUNT(*) c FROM debts').first['c'], 1);

      // الترقيةُ (م489/م490): المستخدمُ مسح بيده ⇒ ساخنٌ لا يُخلى.
      int tierOf(String sql) =>
          ((b.b.db.query(sql).first['_tier'] ?? -1) as num).toInt();
      expect(tierOf("SELECT _tier FROM patients WHERE id='code-1'"), kTierHot);
      expect(
        tierOf("SELECT _tier FROM records WHERE id='cr-0'"),
        kTierHot,
        reason: 'سجلاتُ المريض الممسوح تُرقّى معه',
      );
    });

    test('مسحٌ ثانٍ: مطابقةٌ محليّةٌ واحدة صفرُ نداءِ شبكة', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.historyOnOpen = true;
      b.a.repos.patients.upsertLocal(<String, Object?>{
        'id': 'code-1',
        'name': 'كود المريض',
        'patient_id': 'code-1',
        'phone': '0918887777',
        'file_code': '888ZZ',
      });
      await b.a.sync();
      await b.b.engine
          .fetchPatientHistoryNow(key: 'code-1', name: 'كود المريض');

      // المسحُ الثاني: النقلُ العدّادُ يجب ألّا يُنادى إطلاقاً.
      final counter = _CountingTransport();
      final again = await lookupFileCodeFull(
        b.b.repos.patients,
        '888ZZ',
        transport: counter,
      );
      expect(again.kind, FileCodeLookupKind.one,
          reason: 'المسحُ الثاني يجد الملفَّ محلياً');
      expect(again.soleRow!['id'], 'code-1');
      expect(counter.calls, 0, reason: 'صفرُ نداءِ شبكة');
      final dups = b.b.db.query(
        "SELECT COUNT(*) c FROM patients WHERE "
        "REPLACE(UPPER(TRIM(COALESCE(file_code,''))),'-','') = '888ZZ'",
      ).first['c'];
      expect((dups as num).toInt(), 1, reason: 'لا صفَّ مكرَّراً');
    });
  });

  group('٢ — كودٌ محليٌّ أصلاً: صفرُ نداءِ شبكة', () {
    test('المطابقةُ المحليّةُ لا تسأل الخادمَ إطلاقاً', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      b.b.repos.patients.upsertLocal(<String, Object?>{
        'id': 'loc-1',
        'name': 'مريض محلي',
        'file_code': '777XJ',
      });
      final counter = _CountingTransport();
      final res = await lookupFileCodeFull(
        b.b.repos.patients,
        '777XJ',
        transport: counter,
      );
      expect(res.kind, FileCodeLookupKind.one);
      expect(res.soleRow!['id'], 'loc-1');
      expect(counter.calls, 0);
    });

    test('تعذُّرُ الاتصال: unreachable لا none — لا يُقال «غير موجود»', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final res = await lookupFileCodeFull(
        b.b.repos.patients,
        '999WX',
        transport: _ThrowingTransport(),
      );
      expect(res.kind, FileCodeLookupKind.unreachable,
          reason: '«لم نستطع السؤال» ≠ «لا يعرفه»');
    });
  });

  group('حرّاسُ المصدر — المسلكُ مربوطٌ بالمسالك القائمة', () {
    test('فرعُ onServer يجلب ويُرقّي ثم يفتح بالمسلك الواحد', () {
      final src = File(
        'lib/features/patients/file_code_scan.dart',
      ).readAsStringSync();
      expect(src, contains('_fetchAndOpenFromServer'));
      expect(src, contains('fetchPatientHistoryNow'));
      expect(src, contains('promoteFetchedPatient'));
      expect(src, contains('_openFileCodeRow'));
      expect(src, contains('isHistoryOnOpenEnabled'));
    });
  });
}
