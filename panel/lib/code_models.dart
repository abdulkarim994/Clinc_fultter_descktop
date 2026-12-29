/// نماذج شاشة الأكواد (المرحلة ٤) — تطابق ناتج admin_codes_page/generate.
library;

import 'stats_models.dart' show jInt;
import 'user_models.dart' show jTime;

Map<String, dynamic> _m(Object? v) =>
    (v as Map?)?.cast<String, dynamic>() ?? const {};

/// حالات الكود وتسمياتها.
const codeStatusLabels = <String, String>{
  'unused': 'غير مستخدَم',
  'used': 'مستخدَم',
  'revoked': 'مُبطَل',
};

/// صف كود تفعيل كما يعيده admin_codes_page (لا نصّ الكود — تجزئته مخزَّنة،
/// والبادئة DENT-XXXX تكفي للتمييز).
class CodeRow {
  const CodeRow({
    required this.id,
    required this.prefix,
    required this.status,
    required this.planCode,
    required this.durationDays,
    required this.startsAt,
    required this.expiresAt,
    required this.features,
    required this.boundEmail,
    required this.usedAt,
    required this.note,
    required this.createdAt,
  });

  final String id, prefix, status, planCode, note;
  final int? durationDays;
  final DateTime? startsAt, expiresAt, usedAt, createdAt;
  final Map<String, dynamic> features;
  final String boundEmail;

  String get statusLabel => codeStatusLabels[status] ?? status;
  bool get isUnused => status == 'unused';

  /// وصف المدّة الممنوحة: أيام صريحة أو نطاق تاريخين.
  String get durationLabel {
    if (durationDays != null && durationDays! > 0) {
      return '$durationDays يوماً';
    }
    if (expiresAt != null) {
      return 'حتى ${expiresAt!.toString().substring(0, 10)}';
    }
    return '—';
  }

  factory CodeRow.fromJson(Map<String, dynamic> j) => CodeRow(
    id: '${j['id'] ?? ''}',
    prefix: '${j['code_prefix'] ?? ''}',
    status: '${j['status'] ?? 'unused'}',
    planCode: '${j['plan_code'] ?? ''}',
    durationDays: j['duration_days'] == null ? null : jInt(j['duration_days']),
    startsAt: jTime(j['starts_at']),
    expiresAt: jTime(j['expires_at']),
    features: _m(j['features']),
    boundEmail: '${j['bound_email'] ?? ''}',
    usedAt: jTime(j['used_at']),
    note: '${j['note'] ?? ''}',
    createdAt: jTime(j['created_at']),
  );
}

/// صفحة أكواد.
class CodesPage {
  const CodesPage({required this.total, required this.rows});
  final int total;
  final List<CodeRow> rows;

  factory CodesPage.fromJson(Map<String, dynamic> j) => CodesPage(
    total: jInt(j['total']),
    rows: [
      for (final r in (j['rows'] as List? ?? const []))
        if (r is Map) CodeRow.fromJson(r.cast<String, dynamic>()),
    ],
  );
}

/// طلب توليد أكواد — يُمرَّر لـ admin_generate_codes.
class GenerateCodesRequest {
  const GenerateCodesRequest({
    required this.count,
    required this.planCode,
    required this.durationDays,
    this.features = const {},
    this.note = '',
  });
  final int count;
  final String? planCode;
  final int? durationDays;
  final Map<String, dynamic> features;
  final String note;
}
