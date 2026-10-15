/// م480 — شريطُ التغطيةِ المشتركُ.
///
/// يُعرض **بدلَ الإجمالي** متى كانت تغطيةُ المدى غيرَ مكتملةٍ (شهرٌ مُخلى أو
/// غيرُ معروفٍ). القاعدةُ: لا رقمَ ناقصَ بصمتٍ أبداً — إمّا الرقمُ الكاملُ،
/// أو هذا الشريطُ الصريحُ مع زرِّ الجلبِ.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show reposProvider;
import '../../data/sync/coverage_guard.dart' show coverageFor;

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
              'جزء من هذه الفترة محفوظ على السحابة ($label) — الأرقام أدناه غير مكتملة',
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
