/// س0-ب — جردُ `getAll()` في `lib/` كلِّه (حارسٌ عامٌّ يكمّل م300).
///
/// م300 يحرس مساراتِ **الرسم** (`build`/`builder`/`onChanged`) فقط. أمّا
/// المزوّداتُ والإجراءاتُ والمسارات الباردة فلا يحرسها شيء، ومنها يأتي
/// تحميلُ التاريخ كلِّه في الذاكرة عند مليون صفّ.
///
/// القاعدة: **لا ملفَّ جديداً** يستدعي `getAll()`. القائمةُ أدناه هي الملفاتُ
/// التي تستدعيها اليوم (جردةُ 2026-10-07)، وتتقلّص مع كلِّ مرحلةٍ من خطة
/// التحمّل — **لا يُضاف إليها أبداً**؛ العلاجُ نقلُ القراءة إلى استعلامٍ
/// مقصورٍ (نطاقٌ زمنيّ أو معرّفٌ أو صفحة).
///
/// ملاحظةٌ: القائمةُ مبنيةٌ ببحث الكود في GitHub ولم تُشغَّل محلياً؛ فإن سقط
/// الاختبارُ على `main` لملفٍّ لم يُدرَج هنا فهو ملفٌّ فاتَ الجردَ — أضِفه
/// **مرةً واحدةً** مع تعليقٍ بسببه، ثم لا يُزاد شيء.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// الملفاتُ (نسبةً إلى `lib/`) المسموحُ لها اليومَ باستدعاء `getAll()`.
const _allowed = <String>{
  'data/db/local_db.dart',
  'data/repositories/base_repository.dart',
  'data/repositories/patients_repository.dart',
  'data/repositories/queue_repository.dart',
  'data/repositories/settings_repository.dart',
  'features/appointments/appointments_tab.dart',
  'features/appointments/appointments_table.dart',
  'features/archive/archive_screen.dart',
  'features/desktop/screens/appointments_desktop.dart',
  'features/desktop/screens/debts_desktop.dart',
  'features/desktop/screens/home_desktop.dart',
  'features/desktop/screens/labs_desktop.dart',
  'features/desktop/screens/records_desktop.dart',
  'features/finance/analyses_registry.dart',
  'features/finance/debt_actions.dart',
  'features/finance/debts_section.dart',
  'features/finance/finance_screen.dart',
  'features/finance/installment_dialog.dart',
  'features/finance/money_tables.dart',
  'features/finance/scoped_money_reads.dart',
  'features/finance/statement_section.dart',
  'features/labs/labs_tab.dart',
  'features/patients/file_code_duplicates.dart',
  'features/patients/file_code_field.dart',
  'features/patients/open_patient_profile.dart',
  'features/patients/patient_identity_guard.dart',
  'features/patients/patient_profile_identity.dart',
  'features/patients/patient_profile_screen.dart',
  'features/patients/patients_logic.dart',
  'features/patients/patients_tab.dart',
  'features/patients/profile_actions.dart',
  'features/patients/quick_info_dialog.dart',
  'features/patients/quick_visit_sheet.dart',
  'features/queue/queue_screen.dart',
  'features/records/add_record_screen.dart',
  'features/records/analysis_actions.dart',
  'features/records/home_logic.dart',
  'features/records/record_saver.dart',
  'features/settings/clinic_admin.dart',
  'features/settings/settings_actions.dart',
  'features/shell/app_shell.dart',
};

final _call = RegExp(r'\bgetAll\s*\(');

/// الأسطرُ الحيّةُ بلا تعليقاتِ الأسطر.
bool _hasLiveCall(File f) {
  for (final l in f.readAsLinesSync()) {
    if (l.trimLeft().startsWith('//')) continue;
    if (_call.hasMatch(l)) return true;
  }
  return false;
}

Set<String> _scan() {
  final out = <String>{};
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    if (_hasLiveCall(e)) {
      out.add(e.path.replaceAll(r'\', '/').replaceFirst('lib/', ''));
    }
  }
  return out;
}

void main() {
  test('س0-ب — لا ملفَّ جديداً يستدعي getAll() خارجَ الجردة', () {
    final extra = _scan().difference(_allowed).toList()..sort();
    expect(extra, isEmpty,
        reason: '🔴 ملفاتٌ جديدةٌ تستدعي getAll() (تحميلُ جدولٍ كاملٍ):\n'
            '  ${extra.join('\n  ')}\n'
            'العلاجُ في الكود: استعلامٌ مقصورٌ بنطاقٍ زمنيٍّ أو معرّفٍ أو '
            'صفحة. ولا يُضاف الملفُّ إلى القائمة.');
  });

  test('س0-ب — الفحصُ نفسُه يرى النداءَ الحيَّ ويتجاهل التعليقَ', () {
    final tmp = Directory.systemTemp.createTempSync('s0b_');
    try {
      final live = File('${tmp.path}/live.dart')
        ..writeAsStringSync('final r = repos.records.getAll();\n');
      final cmt = File('${tmp.path}/cmt.dart')
        ..writeAsStringSync('// repos.records.getAll()\n/// getAll()\n');
      expect(_hasLiveCall(live), isTrue, reason: 'الفحصُ لا يرى النداءَ الحيّ');
      expect(_hasLiveCall(cmt), isFalse, reason: 'التعليقُ لا يُحسب');
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('س0-ب — كلُّ ملفٍّ في القائمة موجودٌ فعلاً (لا بنودَ يتيمة)', () {
    final missing = [
      for (final p in _allowed)
        if (!File('lib/$p').existsSync()) p,
    ];
    expect(missing, isEmpty,
        reason: 'بنودٌ في الجردة لا ملفَّ لها — اشطبها: $missing');
  });
}
