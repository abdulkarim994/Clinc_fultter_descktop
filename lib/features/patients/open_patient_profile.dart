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

import '../../app/providers.dart'
    show reposProvider, syncEngineProvider, localDbProvider;
import '../../core/utils/js_compat.dart' show jsTruthy;
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/sync/tier_lifecycle.dart'
    show markFetchedPatient, renewFetchedTier;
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
  // م483 — ويُحتفظ بمستقبلِ الجلبِ كي يُوسَم ما دُمج طبقةً 2 بعدَ اكتماله
  // (انظر `_scheduleFetchedTiering` أدناه).
  Future<int>? historyFetch;
  try {
    final engine = ref.read(syncEngineProvider);
    historyFetch = engine.fetchPatientHistoryNow(key: patientId, name: name);
    unawaited(historyFetch);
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
  // م483 (بند 2 و3) — بعدَ الجلبِ: وسمُ صفوفِ المريضِ طبقةً 2 (أو تجديدُ
  // طابعِ آخرِ فتحٍ إن لم يجلبِ الخادمُ شيئاً). لا يعطّل الفتح.
  _scheduleFetchedTiering(
    ref,
    historyFetch,
    {
      exact,
      '${exactRow['patient_id'] ?? ''}',
      name,
      patientId,
    },
  );

  var cl = clinic.isNotEmpty
      ? clinic
      : '${exactRow['clinic'] ?? exactRow['clinic_id'] ?? ''}'.trim();
  // عند غياب العيادة نبحث بمعرّف registry **وبالـraw alias** الذي جاء من
  // الطفل؛ البيانات القديمة قد لا تكون رُدمت بعد، ولا نكتب شيئاً هنا.
  if (cl.isEmpty) {
    final aliases = <String>{exact, patientId.trim()}..remove('');
    for (final rows in [
      repos.debts.getAll(),
      repos.records.getAll(),
      repos.prosthetics.getAll(),
    ]) {
      for (final row in rows) {
        if (aliases.contains('${row['patient_id'] ?? ''}'.trim()) &&
            jsTruthy(row['clinic'])) {
          cl = '${row['clinic']}';
          break;
        }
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

/// م483 — يُوسِم بعدَ اكتمالِ جلبِ الملفِّ القديم.
///
/// إن دُمج شيءٌ (`merged > 0`) تُوسَم كلُّ صفوفِ المريض طبقةً 2 (`_tier_at`
/// الآن) إلا الساخنَ الصريحَ والمتسخَ؛ وإن لم يُدمج شيء (جلبٌ طازجٌ سابقٌ أو
/// أوفلاين) تُجدَّد `_tier_at` لصفوفِ الطبقةِ 2 القائمة وحدَها — فيبقى
/// «الأقلُّ استخداماً مؤخراً» مرتبطاً بآخرِ فتح. **لا يرمي ولا يُسقط الفتح.**
void _scheduleFetchedTiering(
  WidgetRef ref,
  Future<int>? fetch,
  Set<String> keys,
) {
  final clean = <String>{
    for (final k in keys)
      if (k.trim().isNotEmpty) k.trim(),
  };
  if (clean.isEmpty) return;
  final LocalDb db;
  try {
    db = ref.read(localDbProvider);
  } catch (_) {
    return;
  }
  unawaited((fetch ?? Future<int>.value(0)).then((merged) {
    try {
      if (merged > 0) {
        markFetchedPatient(db, patientKeys: clean);
      } else {
        renewFetchedTier(db, patientKeys: clean);
      }
    } catch (_) {/* وسمٌ ضائعٌ = صفٌّ يُخلى لاحقاً — لا يُسقط الفتح */}
  }));
}
