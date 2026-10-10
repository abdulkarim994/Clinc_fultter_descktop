/// م472/P0 — شريحةُ تقدّم المزامنة الحيّة (هاتفٌ ومكتب).
///
/// تقرأ [`syncActivityProvider`] (يُغذَّى من نبضات المحرّك) فتعرض
/// «جارٍ التحميل… N» **أثناء العمل الحقيقيّ فقط**، وتختفي (حجمٌ صفريٌّ)
/// عند الاستقرار. فلا انتظارَ صمّاءَ أثناء المزامنة الأولى.
///
/// 🔴 الرقمُ **تراكميٌّ مُقاس** (صفوفٌ دُمجت فعلاً منذ بدء المحرّك — انظر
/// اختبارَ `m472_sync_progress_test`) لا تقديرَ زمنٍ.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show syncActivityProvider;

class SyncProgressChip extends ConsumerWidget {
  const SyncProgressChip({super.key, this.fontSize = 11, this.endPadding = 6});

  final double fontSize;
  final double endPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final act = ref.watch(syncActivityProvider);
    if (!act.active) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsetsDirectional.only(end: endPadding),
      child: Text(
        'جارٍ التحميل… ${act.rows}',
        key: const Key('shell-sync-progress'),
        style: TextStyle(fontSize: fontSize),
      ),
    );
  }
}
