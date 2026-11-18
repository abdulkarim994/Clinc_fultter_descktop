/// ============================================================================
///  لقطة النسب المجمّدة — نقل rates/rate-snapshot.service + clinic-rates
/// ============================================================================
///
///  القاعدة: أي عملية مالية تُنشأ تحمل `_rateSnapshot` غير قابل للتغيير يصف
///  التقسيم لحظة الإنشاء (عيادة ← معالجة ← نسبة). لا تغيّر النسبُ التاريخية
///  تلقائياً؛ إعادة الحساب لا تحدث إلا بنطاقٍ صريح يختاره المستخدم. القراءة:
///  clinicRatePeriods بحسب يوم العملية، ثم clinicRates الأساسية، ثم 50.
library;

import '../../core/utils/js_compat.dart';

const rateSnapshotVersion = 1;
const clinicRatePeriodsKey = 'clinicRatePeriods';

/// آخرُ نطاقٍ مطابقٍ بالترتيب يفوز، فيمكن استبدال نسبةٍ لفترةٍ من دون
/// المساس بتاريخ خارجها. التاريخان شاملان (YYYY-MM-DD)، والفراغ في through
/// يعني استمرار النطاق إلى المستقبل.
double? _scheduledDoctorPct(
  Map<String, Object?> config, {
  required String? clinic,
  required String? service,
  required bool isPros,
  required String? effectiveDate,
}) {
  if (clinic == null || effectiveDate == null || effectiveDate.length < 10) {
    return null;
  }
  final raw = config[clinicRatePeriodsKey];
  if (raw is! List) return null;
  final treatmentId = isPros ? '__prosthetics__' : (service ?? '');
  double? match;
  for (final entry in raw) {
    if (entry is! Map) continue;
    if ('${entry['clinic'] ?? ''}' != clinic ||
        '${entry['treatmentId'] ?? ''}' != treatmentId ||
        (entry['isPros'] == true) != isPros) {
      continue;
    }
    final from = '${entry['from'] ?? ''}';
    final through = '${entry['through'] ?? ''}';
    if (from.isEmpty || effectiveDate.compareTo(from) < 0) continue;
    if (through.isNotEmpty && effectiveDate.compareTo(through) > 0) continue;
    final pct = jsNumber(entry['doctorPct']);
    if (pct.isFinite) match = pct.clamp(0, 100).toDouble();
  }
  return match;
}

/// م180 — مفتاح ميزة «نسبة المعالجات» (قرار المالك): **مطفأة افتراضياً**
/// — طبيبٌ وحده لا يحتاجها والإجمالي كله للعيادة.
///
/// الدلالة الثلاثية:
///  • قيمة صريحة (true/false) ⇒ تُحترم حرفياً (مفتاح الإعدادات).
///  • غيابها + إعداداتٌ قديمة ضبطت نسباً صراحةً (doctorPct أو
///    clinicRates) ⇒ **مفعّلة** — دلالة الإرث تحفظ سلوك الحسابات
///    القائمة (قرار المالك: «يبقى مفعلاً تلقائياً») وكلَّ منطقٍ نقي
///    قديم مرّر نسباً بلا علم. ترحيل app_shell يثبّتها قيمةً صريحة.
///  • غيابها بلا أي نسب ⇒ مطفأة (الحسابات الجديدة).
bool ratesFeatureEnabled(Map<String, Object?> config) {
  final v = config['ratesEnabled'];
  if (v != null) return v == true;
  if (config['doctorPct'] != null) return true;
  final rates = config['clinicRates'];
  return rates is Map &&
      rates['clinics'] is Map &&
      (rates['clinics'] as Map).isNotEmpty;
}

double _clampPct(Object? v, [double fallback = 50]) {
  final n = jsNumber(v);
  if (n.isFinite) return n.clamp(0, 100).toDouble();
  return fallback.clamp(0, 100);
}

/// نسبة الطبيب الفعالة لعملية (نقل resolveDoctorPct).
///
/// م180 — **نقطة الخنق المركزية للميزة**: مطفأة ⇒ صفر دائماً، فكل عملية
/// جديدة تُختم بلقطة `doctorPct: 0` — حصتها كلها للعيادة، وتبقى كذلك حتى
/// لو أُعيد التفعيل لاحقاً (معنى «تظهر من نفس اليوم»). السجلات القديمة لا
/// تتأثر: لقطاتها المجمّدة تُقرأ قبل هذه الدالة (effectiveDoctorPct
/// لقطةً-أولاً) — احتفاظٌ كامل بالقيم التاريخية.
double resolveDoctorPct(
  Map<String, Object?> config, {
  String? clinic,
  String? service,
  bool isPros = false,
  String? effectiveDate,
}) {
  if (!ratesFeatureEnabled(config)) return 0;
  final scheduled = _scheduledDoctorPct(
    config,
    clinic: clinic,
    service: service,
    isPros: isPros,
    effectiveDate: effectiveDate,
  );
  if (scheduled != null) return scheduled;
  final rates = config['clinicRates'];
  if (rates is Map) {
    final clinics = rates['clinics'];
    if (clinics is Map && clinic != null) {
      final c = clinics[clinic];
      if (c is Map) {
        // حارس الغياب: في JS تعطي المفاتيح الغائبة NaN (undefined) فتسقط
        // للاحتياطي؛ في Dart تعطي null → jsNumber(null)=0 — لذا نتحقق من
        // الوجود صراحةً قبل التحويل.
        if (isPros) {
          final pv = c['prosthetics'];
          if (pv != null) {
            final p = jsNumber(pv);
            if (p.isFinite) return _clampPct(p);
          }
        } else if (service != null) {
          final t = c['treatments'];
          if (t is Map && t[service] != null) {
            final p = jsNumber(t[service]);
            if (p.isFinite) return _clampPct(p);
          }
        }
      }
    }
  }
  // القيمة الصريحة 0 أو '0' صالحة؛ لا تسقط للاحتياطي 50 إلا عند الغياب أو الفراغ.
  final dp = config['doctorPct'];
  if (dp != null && '$dp'.trim().isNotEmpty) {
    return _clampPct(dp, 50);
  }
  return 50;
}

/// بناء لقطة مجمّدة لعملية جديدة من الإعدادات الحالية (نقل buildRateSnapshot).
Map<String, Object?> buildRateSnapshot(
  Map<String, Object?> config, {
  String? clinic,
  String? service,
  bool isPros = false,
  String? at,
  String? effectiveDate,
}) {
  final doctorPct = resolveDoctorPct(
    config,
    clinic: clinic,
    service: service,
    isPros: isPros,
    effectiveDate: effectiveDate,
  );
  return {
    'v': rateSnapshotVersion,
    'clinicId': clinic,
    'treatmentId': isPros ? '__prosthetics__' : service,
    'isPros': isPros,
    'doctorPct': doctorPct,
    'clinicPct': _clampPct(100 - doctorPct),
    'effectiveDate': effectiveDate,
    'at': at ?? jsIsoNow(),
  };
}

/// هل تحمل العملية لقطة صالحة؟ (نقل hasRateSnapshot)
bool hasRateSnapshot(Map<String, Object?>? entity) {
  final s = entity?['_rateSnapshot'];
  return s is Map && s['v'] != null;
}
