/// م379 — فتحُ ملفِّ المريض من أيِّ شاشةٍ ماليّة، بمفردةٍ **واحدة**.
///
/// ## لماذا ملفٌّ مشترك
///
///  الدالّةُ كانت تسكن `debts_section.dart` باسم `_goPatient` وتعمل جيداً.
///  وطلبُ المالك: «أضِف إمكانيةَ الضغط على أيِّ اسمٍ بالخزينة يمكّنني من فتح
///  ملفِّ أيِّ مريض». فالسلوكُ نفسُه صار مطلوباً في شاشتَين — ودرسُ هذا
///  المشروع (م205/م212) صريح: **حين يكون السلوكُ واحداً فالمفردةُ ملفٌّ
///  واحد**، لا نسختان تتباعدان عند أوّل إصلاح.
///
/// ## الحكمةُ المحفوظةُ من م89/م90 — لا تُفقد في النقل
///
///  * [clinic] هي عيادةُ **الصفِّ المنقور نفسِه** وهي المصدرُ الموثوق (ما
///    يراه المستخدمُ أمامه). ومسحُ الأسماء مسارُ **احتياطٍ** لبياناتٍ قديمةٍ
///    بلا عيادةٍ فقط — لأنّ المسحَ يتوقّف عند أوّل تطابقٍ بالاسم فيخطف سميٌّ
///    في عيادةٍ أخرى الوجهةَ (علّةٌ مقيسةٌ أُصلحت في م89).
///  * [identity] هويّةُ الصفِّ (هاتفُه) تفرّق السميَّين داخل العيادة الواحدة
///    (م90). وشاشةُ الملفِّ تُهملها تلقائياً إن لم تكن المجموعةُ منقسمة.
///
/// 🔴 **ومخرجٌ دائماً**: حين لا عيادةَ معروفةً **لا نصمت** — نعبّئ البحثَ
/// بالاسم وننقل إلى تبويب السجلات. فالمستخدمُ يرى شيئاً يتصرّف به بدل نقرةٍ
/// لا يحدث بعدها شيء. وهذا المسارُ بعينه هو ما يجعل الميزةَ نافعةً لمريضٍ
/// انفصل ملفُّه (بلاغُ إعادة التسمية).
library;

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show reposProvider, syncEngineProvider;
import '../../core/utils/js_compat.dart' show jsTruthy;
import '../shell/app_shell.dart' show activeTabProvider;
import 'patient_profile_screen.dart' show PatientProfileScreen;
import 'patient_profile_identity.dart'
    show resolvePatientProfileSource, identityForPatientProfileSource;
import 'patients_tab.dart' show patientSearchProvider;

void openPatientProfileByName(
  BuildContext context,
  WidgetRef ref,
  String name, {
  String patientId = '',
  String clinic = '',
  String identity = '',
}) {
  if (name.isEmpty) return;
  // م474 — ملفٌّ قديمٌ **عند الطلب**: نارٌ وانسيان — سجلاتُه وديونُه
  // ومواعيدُه وتركيباتُه تُدمَج من الخادمِ وتُبلَّغ بالإسقاطِ فتظهر في
  // الملفِّ المفتوحِ بلا انتظارِ سحبِ التاريخِ كلِّه. البواباتُ كلُّها
  // (علم/شبكة/قناة/مفتاحٌ أو اسمٌ) داخلُ المحرّك — وهنا الإشعالُ فقط،
  // فيشمل كلَّ منافذِ الفتحِ (الماليةِ والديونِ والخزينةِ والمسحِ) لأنّها
  // كلَّها تمرّ من هنا. لا يعطّل الفتحَ أبداً.
  try {
    final engine = ref.read(syncEngineProvider);
    unawaited(
        engine.fetchPatientHistoryNow(key: patientId, name: name));
  } catch (_) {/* سكوتٌ آمن — الملفُّ يُفتَح على المحليِّ كما كان */}
  final repos = ref.read(reposProvider);
  void showChoices() {
    ref.read(patientSearchProvider.notifier).state = name;
    ref.read(activeTabProvider.notifier).state = 'clinics';
  }

  // م438/ب — raw patient_id القادم من سجل/دين/تركيبة ليس patients.id
  // بالضرورة. الحلال المشترك يعيده إلى صف registry حيّاً أو يرفض الغموض.
  final source = resolvePatientProfileSource(
    repos,
    name: name,
    patientId: patientId,
    identity: identity,
  );
  final exact = source.patientId;
  if (exact == null || exact.isEmpty) {
    showChoices();
    return;
  }
  final exactRow = repos.patients.getById(exact);
  if (exactRow == null) {
    showChoices();
    return;
  }

  var cl = clinic.isNotEmpty
      ? clinic
      : '${exactRow['clinic'] ?? exactRow['clinic_id'] ?? ''}'.trim();
  // عند غياب العيادة نبحث بمعرّف registry **وبالـraw alias** الذي جاء من
  // الطفل؛ البيانات القديمة قد لا تكون رُدمت بعد، ولا نكتب شيئاً هنا.
  if (cl.isEmpty) {
    final aliases = <String>{exact, patientId.trim()}..remove('');
    // S2-B — بفهرس patient_id لكلِّ اسمٍ مستعار (لا ثلاثُ getAll).
    for (final fetch in <List<Map<String, Object?>> Function(String)>[
      (a) => repos.debts.getByPatientId(a).cast<Map<String, Object?>>(),
      (a) => repos.records.getByPatientId(a).cast<Map<String, Object?>>(),
      (a) => repos.prosthetics.getByPatientId(a).cast<Map<String, Object?>>(),
    ]) {
      for (final alias in aliases) {
        for (final row in fetch(alias)) {
          if (jsTruthy(row['clinic'])) {
            cl = '${row['clinic']}';
            break;
          }
        }
        if (cl.isNotEmpty) break;
      }
      if (cl.isNotEmpty) break;
    }
  }
  if (cl.isEmpty) {
    showChoices();
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => PatientProfileScreen(
        patientName: '${exactRow['name'] ?? name}',
        patientId: exact,
        clinic: cl,
        identity: identityForPatientProfileSource(source),
      ),
    ),
  );
}
