/// ============================================================================
///  م389/ج — 🔴 **شاهدُ التكافؤ المالي للدمج** على عيّنة ٦٠٠٠ صفّ
/// ============================================================================
///
///  القاعدةُ الأولى في هذا المشروع: **لا يتغيّر رقمٌ ماليٌّ بقرش**، وأيُّ
///  تعديلٍ يمسّ المالَ يلزمه شاهدُ تكافؤٍ على عيّنةِ م222 (٦٠٠٠ صفّ).
///
///  والدمجُ يمسّ المالَ **مساساً غيرَ مباشرٍ خطيراً**: يُعيد تسميةَ صفوفٍ
///  ماليّة. فلو أسقط صفّاً أو كرّره أو دهس مبلغاً لتغيّرت خزينةُ العيادة.
///
///  ## ولماذا المقارنةُ **حرفيّةٌ على النصّ** لا بالتقريب
///
///  مقارنةُ العوائم بـ`closeTo` تخفي بالضبط ما نخاف منه: فرقَ قرشٍ في صفٍّ
///  واحدٍ من ستّة آلاف. ⇒ تُبنى بصمةٌ نصّيّةٌ من المجاميع المرتّبة وتُقارن
///  `==` — فأيُّ فرقٍ ولو 0.01 يُسقط الاختبار.
///
///  ## والمقاسُ ثلاثُ لحظاتٍ لا لحظتان
///
///  ① قبل الدمج ② بعده ③ **بعد فكِّه**. والثالثةُ لازمةٌ: فكٌّ يُعيد
///  التسمياتِ وينسى مبلغاً هو نفسُ الكارثةِ مؤجَّلةً.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/patient_merge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m389par_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  /// بصمةٌ ماليّةٌ **نصّيّةٌ** لكلِّ عيادةٍ — أيُّ فرقِ قرشٍ يُغيّرها.
  ///
  /// ⚠️ والمجاميعُ تُحسب بأعدادٍ صحيحةٍ من القروش (`round()` على ×100) لا
  ///  بجمعِ عوائم: جمعُ ٦٠٠٠ عائمٍ يُراكم خطأً تمثيلياً فتختلف البصمةُ
  ///  **بلا أيِّ تغييرٍ في البيانات** — وذلك إيجابٌ كاذبٌ يُهدر جولةً.
  String moneyFingerprint() {
    int cents(Object? v) => ((double.tryParse('$v') ?? 0) * 100).round();
    final byClinic = <String, Map<String, int>>{};
    void add(String clinic, String field, Object? v) {
      (byClinic[clinic] ??= {})[field] =
          (byClinic[clinic]?[field] ?? 0) + cents(v);
    }

    for (final r in repos.records.getAll()) {
      final c = '${r['clinic'] ?? ''}';
      add(c, 'rec.amount', r['amount']);
      add(c, 'rec.paid', r['paid']);
      add(c, 'rec.count', 1);
    }
    for (final r in repos.debts.getAll()) {
      final c = '${r['clinic'] ?? ''}';
      add(c, 'debt.total', r['total_amount']);
      add(c, 'debt.paid', r['paid_amount']);
      add(c, 'debt.remaining', r['remaining']);
      add(c, 'debt.count', 1);
    }
    for (final r in repos.prosthetics.getAll()) {
      final c = '${r['clinic'] ?? ''}';
      add(c, 'pros.amount', r['amount']);
      add(c, 'pros.count', 1);
    }
    for (final r in repos.expenses.getAll()) {
      final c = '${r['clinic_id'] ?? ''}';
      add(c, 'exp.amount', r['amount']);
      add(c, 'exp.count', 1);
    }
    final clinics = byClinic.keys.toList()..sort();
    return jsonEncode({
      for (final c in clinics)
        c: {
          for (final k in (byClinic[c]!.keys.toList()..sort()))
            k: byClinic[c]![k]
        }
    });
  }

  /// بصمةٌ **لكلِّ صفٍّ بمعرّفه** — تمسك ما تُخفيه المجاميع.
  ///
  /// 🔴 لازمةٌ لا زائدة: نقلُ صفٍّ من مريضٍ إلى مريضٍ يُبقي المجموعَ كما هو
  /// **ويُفسد حسابَ مريضَين**. فالمجموعُ وحدَه ليس دليلَ سلامة — ولذلك
  /// **الاسمُ في البصمة** لا المبلغُ وحدَه.
  String perRowFingerprint() {
    final out = <String>[];
    void take(String tag, List<Map<String, Object?>> rows, List<String> fields) {
      final lines = <String>[];
      for (final r in rows) {
        lines.add('$tag|${r['id']}|'
            '${fields.map((f) => '$f=${r[f]}').join(',')}');
      }
      lines.sort();
      out.addAll(lines);
    }

    // 🔴 **و`name` في البصمة — ثغرةٌ حقيقيّةٌ كشفها شاهدٌ سالبٌ لم يسقط.**
    //
    //  كتبتُ البصمةَ أوّلاً بالمبالغِ والعيادةِ وحدَها، وادّعيتُ في تعليقها
    //  أنّها «تمسك نقلَ مبلغٍ من صفٍّ إلى صفّ» — **والادّعاءُ كان خاطئاً**:
    //  بلا الاسمِ لا تتغيّر البصمةُ إن انتقل صفٌّ من مريضٍ إلى مريض، وهو
    //  بعينه ما يفعله فكُّ دمجٍ معطوب. ⇒ الاسمُ جزءٌ من البصمة.
    take('rec', repos.records.getAll(),
        ['amount', 'paid', 'clinic', 'name', 'patient_name']);
    take('debt', repos.debts.getAll(), [
      'total_amount', 'paid_amount', 'remaining', 'clinic',
      'name', 'patient_name',
    ]);
    take('pros', repos.prosthetics.getAll(),
        ['amount', 'clinic', 'name', 'patient_name']);
    take('exp', repos.expenses.getAll(), ['amount', 'clinic_id']);
    return out.join('\n');
  }

  /// عيّنةٌ بحجمِ م222: ٦٠٠٠ صفٍّ على ثلاث عياداتٍ وأربعينَ مريضاً —
  /// **ومنهم الملفّان اللذان يُدمجان** فيحمل كلٌّ منهما مالاً حقيقياً.
  ({int rows, String a, String b}) seed6000() {
    const a = 'سالم المرزوقي';
    const b = 'سالم المرزوقى'; // 🔴 الاختلافُ في «ي/ى» — حالةُ الدمج الحقيقية
    final clinics = ['ع1', 'ع2', 'ع3'];
    final names = <String>[a, b, for (var i = 0; i < 38; i++) 'مريض$i'];
    var n = 0;
    // 🔴 تواريخُ **مشتقّةٌ من الساعة** لا مثبَّتة (قنابلُ التاريخ).
    final base = DateTime.now().subtract(const Duration(days: 400));
    String ymd(int i) {
      final d = base.add(Duration(days: i % 380));
      return '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';
    }

    db.transaction(() {
      for (var i = 0; i < names.length; i++) {
        repos.patients.upsertLocal({
          'id': names[i],
          'name': names[i],
          'phone': '09${(100000 + i)}',
          'file_code': '${i < 2 ? 150 : 150 + i}AB',
        });
      }
      // ٣٠٠٠ سجلٍّ بمبالغَ ذاتِ قروشٍ غيرِ مستديرة.
      for (var i = 0; i < 3000; i++) {
        repos.records.upsertLocal({
          'id': 'r$i',
          'name': names[i % names.length],
          'clinic': clinics[i % 3],
          'date': ymd(i),
          'amount': 100 + (i % 97) + (i % 100) / 100.0,
          'paid': 30 + (i % 53) + (i % 7) / 100.0,
          'payment': 'كاش',
        });
        n++;
      }
      // ١٥٠٠ دين.
      for (var i = 0; i < 1500; i++) {
        repos.debts.upsertLocal({
          'id': 'd$i',
          'name': names[i % names.length],
          'clinic': clinics[i % 3],
          'date': ymd(i),
          'total_amount': 200 + (i % 89) + (i % 100) / 100.0,
          'paid_amount': 50 + (i % 41) + (i % 9) / 100.0,
          'remaining': 150 + (i % 48) + (i % 91) / 100.0,
          'status': 'active',
        });
        n++;
      }
      // ٩٠٠ تركيبة.
      for (var i = 0; i < 900; i++) {
        repos.prosthetics.upsertLocal({
          'id': 'pr$i',
          'name': names[i % names.length],
          'clinic': clinics[i % 3],
          'date': ymd(i),
          'amount': 400 + (i % 77) + (i % 100) / 100.0,
        });
        n++;
      }
      // ٦٠٠ مصروفٍ (لا ترتبط بمريضٍ — فيجب أن تبقى ساكنةً تماماً).
      for (var i = 0; i < 600; i++) {
        repos.expenses.upsertLocal({
          'id': 'e$i',
          'clinic_id': clinics[i % 3],
          'category': 'مواد',
          'title': 'بند$i',
          'date': ymd(i),
          'amount': 25 + (i % 31) + (i % 100) / 100.0,
        });
        n++;
      }
    });
    return (rows: n, a: a, b: b);
  }

  // ══════════════════════════════════════════════════════════════════════
  group('م389/ج — 🔴 تكافؤٌ ماليٌّ على ٦٠٠٠ صفّ', () {
    test('الدمجُ ثمّ فكُّه لا يُغيّران قرشاً واحداً', () {
      final s = seed6000();
      expect(s.rows, 6000, reason: 'حجمُ العيّنة');

      final money0 = moneyFingerprint();
      final rows0 = perRowFingerprint();
      // ولا بصمةٌ فارغةٌ تُعطي تكافؤاً كاذباً (لو انكسر البذرُ لتساوى العدم).
      expect(money0.length, greaterThan(200));
      expect(rows0.split('\n').length, 6000);

      // ── ① الدمج ─────────────────────────────────────────────────────
      final m = mergePatients(repos,
          from: s.a, into: s.b, keptCode: '150AB');
      expect(m.outcome, MergeOutcome.done, reason: 'لم يكتمل الدمج');
      expect(m.rows, greaterThan(0));

      final money1 = moneyFingerprint();
      expect(money1, money0,
          reason: '🔴🔴 خزينةُ عيادةٍ تغيّرت بالدمج — القاعدةُ الأولى مكسورة');

      // ── ② وأثرُ الدمجِ **وقع فعلاً** (وإلا فالتكافؤُ تكافؤُ لا-عمل) ──
      expect(repos.patients.getById(s.a), isNull,
          reason: 'الملفُّ الذاهبُ ما زال قائماً ⇒ لم يُدمج شيء');
      expect('${repos.patients.getById(s.b)?['file_code']}', '150AB');
      final aRows = repos.records
          .getAll()
          .where((r) => '${r['name']}' == s.a)
          .length;
      expect(aRows, 0, reason: 'سجلاتٌ بقيت على الاسم الذاهب');

      // ── ③ فكُّ الدمج ────────────────────────────────────────────────
      final u = unmergePatients(repos, mergeId: m.mergeId!);
      expect(u.outcome, UnmergeOutcome.done);
      expect(u.rows, greaterThan(0));

      final money2 = moneyFingerprint();
      expect(money2, money0,
          reason: '🔴🔴 فكُّ الدمج غيّر مبلغاً — كارثةٌ مؤجَّلة');
      // 🔴 وكلُّ صفٍّ بمعرّفه كما كان: المجموعُ وحدَه لا يمسك نقلَ مبلغٍ
      //  من مريضٍ إلى مريض.
      expect(perRowFingerprint(), rows0,
          reason: '🔴 صفٌّ ماليٌّ تغيّر مبلغُه أو عيادتُه');
      // والملفُّ عاد بصفِّه ورقمِه.
      expect(repos.patients.getById(s.a), isNotNull);
      expect('${repos.patients.getById(s.a)?['file_code']}', '150AB');
      expect('${repos.patients.getById(s.b)?['file_code']}', '150AB');
    });

    test('🔴 والمصروفاتُ لا تُلمس إطلاقاً — لا ترتبط بمريض', () {
      final s = seed6000();
      final before = repos.expenses.getAll().map(jsonEncode).toList()..sort();
      final merged = mergePatients(repos, from: s.a, into: s.b, keptCode: '150AB');
      expect(merged.outcome, MergeOutcome.done);
      expect(merged.rows, greaterThan(0));
      final after = repos.expenses.getAll().map(jsonEncode).toList()..sort();
      expect(after, before,
          reason: '🔴 الدمجُ لمس المصروفات ⇒ اكتساحٌ أوسعُ من نطاقه');
    });

    test('وعددُ الصفوفِ الماليّةِ ثابتٌ — لا إسقاطَ ولا تكرار', () {
      final s = seed6000();
      final n0 = repos.records.getAll().length +
          repos.debts.getAll().length +
          repos.prosthetics.getAll().length;
      final m = mergePatients(repos, from: s.a, into: s.b, keptCode: '150AB');
      final n1 = repos.records.getAll().length +
          repos.debts.getAll().length +
          repos.prosthetics.getAll().length;
      expect(n1, n0, reason: '🔴 صفٌّ ماليٌّ أُسقط أو كُرِّر بالدمج');
      unmergePatients(repos, mergeId: m.mergeId!);
      expect(
          repos.records.getAll().length +
              repos.debts.getAll().length +
              repos.prosthetics.getAll().length,
          n0,
          reason: '🔴 صفٌّ ماليٌّ أُسقط أو كُرِّر بفكِّ الدمج');
    });

    test('🔴 وحسابُ المريضِ الثالثِ لا يُلمس', () {
      // اكتساحٌ يطابق بالتطبيعِ قد يجرف مريضاً اسمُه قريب.
      final s = seed6000();
      final third = repos.records
          .getAll()
          .where((r) => '${r['name']}' == 'مريض7')
          .map(jsonEncode)
          .toList()
        ..sort();
      expect(third, isNotEmpty, reason: 'تهيئة');
      final merged = mergePatients(repos, from: s.a, into: s.b, keptCode: '150AB');
      expect(merged.outcome, MergeOutcome.done);
      expect(merged.rows, greaterThan(0));
      final after = repos.records
          .getAll()
          .where((r) => '${r['name']}' == 'مريض7')
          .map(jsonEncode)
          .toList()
        ..sort();
      expect(after, third, reason: '🔴 مريضٌ ثالثٌ تغيّرت سجلاتُه');
    });
  });
}
