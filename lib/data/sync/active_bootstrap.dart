/// م475 — **تمهيدُ المرضى النشطين** عند أوّل مزامنةٍ للجهاز.
///
/// ## البلاغ
/// أوّلُ تسجيلِ دخولٍ يسحب تاريخَ الحساب كلَّه (حتى عشرات الآلاف من السجلات
/// القديمة)، والمطلوبُ أن يصل **المرضى النشطون أوّلاً** — زيارةٌ خلال المدة
/// المعتمدة (افتراضياً 6 أشهر) — مع سجلاتهم الحديثة فقط.
///
/// ## الحل (بلا تغيير دلالة المؤشر)
/// 1. `list_active_patients` (خادمياً، هجرة 0101): تعيد المرضى النشطين بصفحات.
/// 2. سجلاتُ كلِّ نشطٍ تُجلب بالفلتر نفسِه من الخادم (`fetch_patient_history`
///    عبر `ColdPatientReadTransport` — مفتاحُ المريض، فلا سحبَ للتاريخ كلِّه).
/// 3. يُدمَج الكلُّ بالمسار نفسه (`mergePage` — مُحايدُ التكرار عبر HLC).
/// 4. **المؤشرُ `cursorKey` لا يُمسّ**: السحبُ العاديُّ بعد ذلك يكمل الباقي
///    بصدقٍ كما كان («كلُّ ما دونه مطبَّق» لا تُكذب). فلا فقدَ ولا تكرار.
///
/// ## ما يُحرَس
/// * لا يعمل إلا مرّةً للجهاز (وسمٌ `sync.active_boot.v1`).
/// * لا يرمي أبداً: أيُّ عطلٍ = تخطٍّ، والسحبُ العاديُّ يغطّي الكلَّ.
/// * الوسمُ بإثباتِ وصولٍ فقط (merged > 0) كأخوتِه.
/// * المدةُ من `activePatientMonths` (3 أو 6، افتراضي 6).
library;

import 'context.dart';
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'feature_flags.dart' show activePatientMonths;
import 'pull.dart' show cursorKey, mergePageInBatches;
import 'transport.dart'
    show ActivePatientsTransport, ColdPatientReadTransport, PullRow;

/// وسمُ تمهيد النشطين في `meta`.
const activeBootKey = 'sync.active_boot.v1';

/// يُحمّل النشطين وسجلاتهم الحديثة ويدمجها. يعيد عددَ ما دُمج. لا يرمي أبداً.
Future<int> runActiveBootstrap(SyncContext ctx) async {
  if (ctx.isStaleEpoch) return 0;
  try {
    if (getMetaValue(ctx.db, activeBootKey) != null) return 0;
    final cur = getMetaValue(ctx.db, cursorKey);
    if (cur != null && '$cur'.isNotEmpty && '$cur' != '0') return 0;
  } catch (_) {
    return 0;
  }
  final t = ctx.transport;
  if (t is! ActivePatientsTransport) return 0;
  try {
    if (!ctx.isOnline()) return 0;
  } catch (_) {
    return 0;
  }
  final months = activePatientMonths(ctx.repos.settings.assembledConfig());
  final active = <PullRow>[];
  String? after;
  // صفحاتٌ keyset حتى يفرغ الخادم. سقفُ أمانٍ يمنع حلقةً لا نهائية.
  for (var page = 0; page < 500; page++) {
    List<PullRow> rows;
    try {
      rows = await (t as ActivePatientsTransport).listActivePatients(
          months: months, afterId: after, limit: 200);
    } catch (_) {
      return 0;
    }
    if (ctx.isStaleEpoch) return 0;
    if (rows.isEmpty) break;
    active.addAll(rows);
    after = rows.last.id;
    if (rows.length < 200) break;
  }
  if (active.isEmpty) return 0;

  var merged = 0;
  var degraded = false;
  try {
    merged += await mergePageInBatches(ctx, active);
  } catch (_) {
    return 0;
  }

  // سجلاتُ كلِّ نشطٍ الحديثة: مفتاحُ المريض يُمرَّر للخادم فيُرشّح هناك.
  final cold = t is ColdPatientReadTransport ? t as ColdPatientReadTransport : null;
  if (cold != null) {
    for (final p in active) {
      if (ctx.isStaleEpoch) return merged;
      try {
        final name = '${p.payload['name'] ?? ''}'.trim();
        final hist = await cold.fetchPatientHistory(key: p.id, name: name);
        if (ctx.isStaleEpoch) return merged;
        if (hist.isNotEmpty) merged += await mergePageInBatches(ctx, hist);
      } catch (_) {
        degraded = true;
        /* فشلُ مريضٍ واحدٍ لا يُسقط الباقين — السحبُ العاديُّ يغطّيه */
      }
    }
  }

  if (merged > 0 && !degraded && !ctx.isStaleEpoch) {
    try {
      setMetaValue(ctx.db, activeBootKey, '1');
    } catch (_) {/* الوسمُ الضائعُ يُعاد التمهيدُ — مُحايدُ التكرار يحمي */}
  }
  return merged;
}
