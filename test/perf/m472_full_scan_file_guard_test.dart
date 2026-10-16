/// م472 — **حارسُ «المسحِ الكامل» على مستوى الملفّ** (مِسنَنةٌ).
///
/// ## لماذا حارسٌ ثانٍ بعد `m300`
///
/// `m300/ي-13` يحرس `Widget build` و`builder:` و`onChanged` — أي مساراتِ
/// **الرسم المباشر**. لكنّ الخطر عند مقياسِ الملايين انتقل إلى **مزوّداتٍ
/// مذكّرة** تُبنى من `getAll()` الكامل وتُقرَأ في `build` (`patientMapProvider`
/// · `moneyTablesProvider` · `archiveMonthsProvider` · …) — وهذه **لا تمرّ بـ
/// `build`** فلا يراها m300.
///
/// فمثالُ قائمة المرضى (`patientMapProvider`: `lib/features/patients/patients_tab.dart`)
/// يقرأ الجداولَ الثلاثةَ كاملةً؛ والقياسُ (`docs/SCALE_PLAN_1M_10M_AR.md`)
/// يقول إنّه أوّلُ عنقِ زجاجةٍ عند المليون.
///
/// ## ولماذا **مِسنَنةٌ** لا منعٌ مطلق
///
/// المسحُ الكاملُ مشروعٌ في مواضعَ **باردة** (تصدير · طباعة · حذف) وموضعِ
/// **كتابةٍ يقرأ طازجاً**. فمنعٌ مطلقٌ يسقط اليومَ على عشراتِ المواضع فيصير
/// حاجزاً أحمرَ دائماً **يُتجاهَل** (§17-٤: «حاجزٌ يُتجاهل أسوأُ من لا حاجز»).
/// فالمِسنَنةُ: **عددٌ مُقاسٌ لكلِّ ملف، ولا يُزاد** — والنقصُ مسموحٌ بل مطلوب
/// أن يُحدَّث الخطُّ (كي لا يبقى سقفاً يسمح بالرجوع).
///
/// ## والفحصُ نفسه
/// يستبعد أسطرَ التعليقات (مصيدةٌ موثّقة: حارسٌ بقي أخضرَ لأنّ النصَّ المفحوصَ
/// كان في **تعليق**)، والعدُّ بسيطٌ وحتميّ (لا يعتمد على الإزاحة التي يكسرها
/// المُنسِّق). وله **شاهدُ أداةٍ** يزرع مسحاً ويتأكّد أنّ العدَّ يراه.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// ══ الخطُّ الأساسُ المقاس (2026-10-09 · م472) ══
///
/// 🔴 **لا يُزاد رقمٌ هنا أبداً.** إن سقط الاختبارُ فالعلاجُ في الكود: انقلِ
/// القراءةَ إلى مزوّدٍ مذكَّرٍ (نمطُ م293) أو مصدرٍ مقصور (م280)، أو ابرئ
/// المسارَ الباردَ بسببٍ مكتوب. **ورُتِّبت الملفّاتُ بالأثقل أولاً** ليُرى
/// أين يتركّز الدين التقنيّ:
///
///   • `clinic_admin` (24) · `settings_actions` (19) · `profile_actions` (14)
///     · `patients_tab` (9) — هي **الهدفُ الأولُ** لخطة التوسّع (المرحلة ١).
const Map<String, int> _baseline = <String, int>{
  'features/settings/clinic_admin.dart': 24,
  'features/settings/settings_actions.dart': 19,
  'features/patients/profile_actions.dart': 14,
  'features/patients/patients_tab.dart': 9,
  'features/desktop/screens/home_desktop.dart': 6,
  'features/desktop/screens/records_desktop.dart': 6,
  'features/records/analysis_actions.dart': 6,
  'features/records/home_logic.dart': 6,
  'features/appointments/appointments_tab.dart': 5,
  'features/finance/money_tables.dart': 5,
  'features/patients/patient_identity_guard.dart': 5,
  'features/archive/archive_screen.dart': 3,
  'features/finance/analyses_registry.dart': 3,
  'features/finance/scoped_money_reads.dart': 3,
  'features/finance/statement_section.dart': 3,
  'features/patients/open_patient_profile.dart': 3,
  'features/records/add_record_screen.dart': 3,
  'features/shell/app_shell.dart': 3,
  'features/desktop/screens/appointments_desktop.dart': 2,
  'features/records/record_saver.dart': 2,
  'features/appointments/appointments_table.dart': 1,
  'features/desktop/screens/debts_desktop.dart': 1,
  'features/finance/debt_actions.dart': 1,
  'features/finance/debts_section.dart': 1,
  // م472-بطء (إصلاح ٣) — finance_screen: إجمالي متبقي الديون صار جمعاً في SQL
  // (`openRemainingTotal`) بدل `getAll()` ⇒ نزل من 1 إلى 0 فحُذف السطر.
  'features/finance/installment_dialog.dart': 1,
  'features/patients/file_code_duplicates.dart': 1,
  'features/patients/file_code_field.dart': 1,
  'features/patients/patient_profile_identity.dart': 1,
  'features/patients/patient_profile_screen.dart': 1,
  'features/patients/quick_info_dialog.dart': 1,
  'features/queue/queue_screen.dart': 1,
};

/// الشيفرةُ الحيّةُ بلا أسطر التعليقات (نفسُ عُرف m300).
List<String> _liveLines(File f) => [
  for (final l in f.readAsLinesSync())
    if (!l.trimLeft().startsWith('//')) l,
];

/// عدُّ استدعاءات `.getAll()` في ملفّ.
int countGetAll(File f) {
  var n = 0;
  for (final l in _liveLines(f)) {
    n += l.split('.getAll()').length - 1;
  }
  return n;
}

/// م479 — الخطُّ الأساسُ لعباراتِ `SELECT *` في ملفَّي الكشف المالي.
///
/// مِسنَنةٌ لا منعٌ مطلق: العبارتان الحاليتان في `scoped_money_reads` هما
/// `_closedRangeRows` (المسارُ الحاليُّ عند إطفاءِ العلَم) وصفحةُ
/// `statementPage` (المحدودةُ بـ`LIMIT`) — وكلاهما مبرَّرٌ. أيُّ `SELECT *`
/// **جديدٍ** يجب أن يُبرَّر (LIMIT/COUNT/SUM أو شرطُ مدى) وأن يُحدَّث الخطُّ.
const Map<String, int> _selectStarBaseline = <String, int>{
  'features/finance/scoped_money_reads.dart': 2,
  'features/finance/statement_section.dart': 0,
};

/// عدُّ عباراتِ `SELECT *` في الشيفرةِ الحيّةِ (يتجاهل التعليقات).
int countSelectStar(File f) {
  var n = 0;
  for (final l in _liveLines(f)) {
    if (l.toUpperCase().contains('SELECT *')) n++;
  }
  return n;
}

/// مسحُ `lib/` كاملاً — خريطةُ «المسار النسبيِّ ← العدد».
Map<String, int> scan() {
  final out = <String, int>{};
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final n = countGetAll(e);
    if (n > 0) out[e.path.replaceFirst('lib/', '')] = n;
  }
  return out;
}

void main() {
  group('م472 — المسحُ الكاملُ لا يعود إلى lib بلا قرار', () {
    test('لا موضعَ جديدٌ ولا زيادةٌ على الخطّ الأساس', () {
      final now = scan();
      final problems = <String>[];

      for (final e in now.entries) {
        if (!_baseline.containsKey(e.key)) {
          problems.add('🆕 موضعٌ جديدٌ: ${e.key} (${e.value})');
        } else if (e.value > _baseline[e.key]!) {
          problems.add('📈 زيادةٌ في ${e.key}: ${_baseline[e.key]} → ${e.value}');
        }
      }
      for (final e in _baseline.entries) {
        final cur = now[e.key] ?? 0;
        if (cur < e.value) {
          problems.add('✅📉 ${e.key} نقص من ${e.value} إلى $cur — '
              '**حدّثِ الخطّ الأساسَ** (لا تُبقِ سقفاً مرتفعاً)');
        }
      }

      expect(
        problems,
        isEmpty,
        reason:
            '🔴 مِسنَنةُ المسحِ الكامل (م472):\n  ${problems.join('\n  ')}\n\n'
            'العلاجُ في الكود: مزوّدٌ مذكَّر (م293) · مصدرٌ مقصور (م280) · '
            'أو تصريحُ مسارٍ بارد بسببٍ مكتوب. ولا تُزَد رقمٌ في الخطّ الأساس '
            'إلا بعد إثبات أنّ الموضعَ باردٌ (تصدير/طباعة/حذف) لا في مسارِ عرض.',
      );
    });

    test('الأداةُ تعمل: ترى المسحَ الحقيقيَّ وتُهمل التعليق (شاهد)', () {
      // حارسٌ لا يُختبر قد يكون فحصُه معطّلاً (وقع في m233).
      final tmp = Directory.systemTemp.createTempSync('m472_');
      final f = File('${tmp.path}/x.dart');
      f.writeAsStringSync(
        'void a() {\n'
        '  // repos.records.getAll() في تعليقٍ لا يُحسب\n'
        '  final x = repos.records.getAll();\n'
        '  final y = repos.debts.getAll();\n'
        '}\n',
      );
      expect(countGetAll(f), 2,
          reason: '🔴 العدُّ لا يرى المسحَ — أو يحسب التعليقَ. '
              'وحارسٌ لا يرى العيبَ **يُطمئنُ ولا يحرس** (§17-٤).');
      tmp.deleteSync(recursive: true);
    });
  });

  group('م479 — الكشفُ الماليُّ لا يعود إلى مسحٍ كاملٍ بـSELECT *', () {
    test('scoped_money_reads/statement_section: لا SELECT * جديد', () {
      final problems = <String>[];
      for (final e in _selectStarBaseline.entries) {
        final cur = countSelectStar(File('lib/${e.key}'));
        if (cur > e.value) {
          problems.add('📈 ${e.key}: ${e.value} → $cur');
        }
      }
      expect(
        problems,
        isEmpty,
        reason: '🔴 م479: عاد `SELECT *` إلى الكشف المالي:\n'
            '  ${problems.join('\n  ')}\n'
            'القراءةُ يجب أن تكون بـ`LIMIT` (صفحات `statementPage`) أو '
            '`COUNT`/`SUM` (المجاميع) أو مقصورةً على المدى.',
      );
    });

    test('الأداةُ تعمل: ترى SELECT * وتُهمل التعليق (شاهد)', () {
      final tmp = Directory.systemTemp.createTempSync('m479_guard_');
      final f = File('${tmp.path}/x.dart');
      f.writeAsStringSync(
        'final a = db.query("SELECT * FROM t WHERE x = ?");\n'
        '  // SELECT * في تعليق لا يُحسب\n'
        'final b = db.query("SELECT * FROM t ORDER BY id LIMIT ?");\n',
      );
      expect(countSelectStar(f), 2,
          reason: '🔴 العدُّ لا يرى SELECT * — '
              'وحارسٌ لا يرى العيبَ يُطمئنُ ولا يحرس.');
      tmp.deleteSync(recursive: true);
    });
  });
}
