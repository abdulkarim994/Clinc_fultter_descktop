/// م480 — شريطُ التغطيةِ المشتركُ.
///
/// يُعرض متى كانت تغطيةُ المدى غيرَ مكتملةٍ (شهرٌ مُخلى أو غيرُ معروفٍ).
/// القاعدةُ: لا رقمَ ناقصَ بصمتٍ أبداً — إمّا الرقمُ الكاملُ، أو حالةٌ
/// صريحةٌ «غير مكتمل / يحتاج جلب» **بلا رقمٍ نهائي**.
library;

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart' show reposProvider, syncEngineProvider;
import '../../data/sync/coverage_guard.dart' show coverageFor;
import 'total_guard.dart';

/// م480 — شريطُ «على السحابةِ» المشتركُ.
///
/// [missingMonths] الأشهرُ الناقصةُ للعرضِ، و[onFetch] يُستدعى عندَ النقرِ
/// على «جلب» (الشاشةُ تُنفّذ الجلبَ الفعليَّ).
class CoverageBanner extends StatelessWidget {
  const CoverageBanner({
    super.key,
    required this.missingMonths,
    required this.onFetch,
  });

  final Set<String> missingMonths;
  final VoidCallback onFetch;

  @override
  Widget build(BuildContext context) {
    final months = missingMonths.toList()..sort();
    final label = months.length == 1
        ? 'شهر ${months.first}'
        : '${months.length} أشهر (${months.take(3).join('، ')}${months.length > 3 ? '…' : ''})';
    return Container(
      key: const Key('coverage-banner'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.blue.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.cloud_outlined, color: Colors.blue, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'جزء من هذه الفترة محفوظ على السحابة ($label). '
              'الإجمالي غير نهائي حتى يكتمل الجلب',
              style: const TextStyle(fontSize: 13),
            ),
          ),
          TextButton.icon(
            key: const Key('coverage-fetch-btn'),
            onPressed: onFetch,
            icon: const Icon(Icons.cloud_download_outlined, size: 18),
            label: const Text('جلب'),
          ),
        ],
      ),
    );
  }
}

/// م480 — مساعدٌ للشاشاتِ: يُعيد شريطَ التغطيةِ إن كان المدى غيرَ مكتملٍ،
/// وإلا null.
///
/// [fromYm]/[toYm] بصيغةِ `YYYY-MM`. و[onFetch] يُنفَّذ عندَ النقرِ على «جلب».
Widget? coverageBannerFor(
  WidgetRef ref,
  String fromYm,
  String toYm,
  VoidCallback onFetch,
) {
  final db = ref.watch(reposProvider).db;
  final cov = coverageFor(db, fromYm, toYm);
  if (cov.isComplete) return null;
  return CoverageBanner(
    missingMonths: cov.missingMonths,
    onFetch: onFetch,
  );
}

/// بطاقةُ إجماليٍّ غيرِ نهائي: تحلّ محلَّ الرقمِ، وفيها زرُّ جلب.
class IncompleteTotal extends StatelessWidget {
  const IncompleteTotal({
    super.key,
    required this.assessment,
    this.onFetch,
    this.compact = false,
  });

  final MoneyRangeAssessment assessment;
  final VoidCallback? onFetch;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final syncing = assessment.kind == MoneyTotalKind.syncing;
    final title = syncing ? 'جارٍ تحميل البيانات' : 'إجمالي غير مكتمل';
    final detail = syncing
        ? 'الأرقام ليست نهائية حتى يكتمل جلب النافذة'
        : 'جزء من الفترة غير موجود على هذا الجهاز — يحتاج جلب';
    return Container(
      key: const Key('incomplete-total'),
      margin: EdgeInsets.symmetric(vertical: compact ? 4 : 8),
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: compact ? 8 : 12,
      ),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(
            syncing ? Icons.downloading_rounded : Icons.cloud_off_outlined,
            color: Colors.orange.shade800,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  key: const Key('incomplete-total-label'),
                  style: TextStyle(
                    fontSize: compact ? 12 : 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  detail,
                  style: const TextStyle(fontSize: 11.5),
                ),
              ],
            ),
          ),
          if (onFetch != null && !syncing)
            TextButton.icon(
              key: const Key('incomplete-total-fetch'),
              onPressed: onFetch,
              icon: const Icon(Icons.cloud_download_outlined, size: 18),
              label: const Text('جلب'),
            ),
        ],
      ),
    );
  }
}

/// جلبُ السجلات والتركيبات والديون والمصروفات لمدى `YYYY-MM`.
///
/// لا يرمي. الشاشاتُ التي لها جلبُها الخاص (الكشف، نطاقُ الديون) تُبقي عليه.
void kickFinancialFetch(WidgetRef ref, String fromYm, String toYm) {
  if (fromYm.length < 7 || toYm.length < 7) return;
  final from = '$fromYm-01';
  final to = '$toYm-31';
  unawaited(() async {
    try {
      final engine = ref.read(syncEngineProvider);
      for (final entity in const [
        'records',
        'prosthetics',
        'debts',
        'expenses',
      ]) {
        await engine.fetchRangeNow(entity: entity, from: from, to: to);
      }
      bumpDataRevision(ref);
    } catch (_) {}
  }());
}
