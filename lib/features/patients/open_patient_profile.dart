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

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show reposProvider;
import '../shell/app_shell.dart' show activeTabProvider;
import 'patient_profile_target.dart'
    show resolvePatientProfileTarget, patientProfileForTarget, PatientProfileRoute;
import 'patients_tab.dart' show patientSearchProvider;

void openPatientProfileByName(
  BuildContext context,
  WidgetRef ref,
  String name, {
  String patientId = '',
  String phone = '',
  String clinic = '',
  String identity = '',
  bool autoPrint = false,
}) {
  if (name.isEmpty) return;
  final repos = ref.read(reposProvider);
  void showChoices() {
    ref.read(patientSearchProvider.notifier).state = name;
    ref.read(activeTabProvider.notifier).state = 'clinics';
  }

  final target = resolvePatientProfileTarget(
    repos,
    name: name,
    patientId: patientId,
    phone: phone,
    clinic: clinic,
    identity: identity,
    autoPrint: autoPrint,
  );
  if (target == null) {
    showChoices();
    return;
  }
  Navigator.of(
    context,
  ).push(PatientProfileRoute<void>(patientProfileForTarget(target)));
}
