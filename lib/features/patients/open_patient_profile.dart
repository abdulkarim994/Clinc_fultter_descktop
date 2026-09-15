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
import '../../core/utils/ar_normalize.dart' show normAr, normPhone;
import '../../core/utils/js_compat.dart' show jsTruthy;
import '../shell/app_shell.dart' show activeTabProvider;
import 'patient_profile_screen.dart' show PatientProfileScreen;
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
  final repos = ref.read(reposProvider);
  void showChoices() {
    ref.read(patientSearchProvider.notifier).state = name;
    ref.read(activeTabProvider.notifier).state = 'clinics';
  }

  var exact = patientId.trim();
  if (exact.isEmpty) {
    final wanted = identity.startsWith('p:')
        ? normPhone(identity.substring(2))
        : identity == 'none'
        ? ''
        : null;
    final candidates = (repos.patients.getAll() as List)
        .where(
          (row) =>
              normAr('${row['name'] ?? ''}').trim() == normAr(name).trim() &&
              (wanted == null || normPhone(row['phone']) == wanted),
        )
        .toList();
    if (candidates.length != 1) {
      showChoices();
      return;
    }
    exact = '${candidates.single['id'] ?? ''}'.trim();
    if (exact.isEmpty) {
      showChoices();
      return;
    }
  }
  final exactRow = repos.patients.getById(exact);
  // ID اختفى أو لم يصل إلى registry: لا نفتحه باسمه القابل للالتباس.
  if (exact.isNotEmpty && exactRow == null) {
    showChoices();
    return;
  }
  if (exact.isNotEmpty &&
      exactRow != null &&
      normAr('${exactRow['name'] ?? ''}').trim() != normAr(name).trim()) {
    showChoices();
    return;
  }
  var exactPhone = normPhone(exactRow?['phone']);
  if (exactPhone.isEmpty && exact.startsWith('p:')) {
    exactPhone = normPhone(exact.substring(2).split(':').first);
  }
  final exactIdentity = exact.isNotEmpty
      ? exactPhone.isEmpty
            ? 'none'
            : 'p:$exactPhone'
      : identity;
  var cl = clinic.isNotEmpty
      ? clinic
      : '${exactRow?['clinic'] ?? exactRow?['clinic_id'] ?? ''}'.trim();
  // م410 — عند توفر ID نبحث عن عيادته عبر روابطه الدقيقة قبل أي اسم.
  if (cl.isEmpty && exact.isNotEmpty) {
    for (final rows in [
      repos.debts.getAll(),
      repos.records.getAll(),
      repos.prosthetics.getAll(),
    ]) {
      for (final row in rows) {
        if ('${row['patient_id'] ?? ''}' == exact && jsTruthy(row['clinic'])) {
          cl = '${row['clinic']}';
          break;
        }
      }
      if (cl.isNotEmpty) break;
    }
  }
  if (cl.isNotEmpty) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PatientProfileScreen(
          patientName: name,
          patientId: exact,
          clinic: cl,
          identity: exactIdentity,
        ),
      ),
    );
  } else {
    // لا عيادة معروفة — تبويب السجلات مع تعبئة البحث (حرفية الأصل).
    showChoices();
  }
}
