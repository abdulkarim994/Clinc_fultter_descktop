/// المرحلة 8 — شريطُ فلاتر المختبرات (الفترة + العيادة) المشتركُ بين الهاتف
/// والمكتب. ماديٌّ محايد (لا ألوانَ خاصةً بمنصّة) كي يصلح للنسختين.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import 'labs_scoped.dart';

class LabsFilterBar extends ConsumerWidget {
  const LabsFilterBar({super.key, required this.clinics});

  /// عياداتٌ ظاهرةٌ في بيانات الفترة (تُحسب من الصفوف لا من الإعدادات).
  final List<String> clinics;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(selectedMonthProvider);
    final year = ref.watch(labsPeriodYearProvider);
    final years = ref.watch(labsYearsProvider);
    final clinic = ref.watch(labsClinicFilterProvider);
    final options = <String>[
      ...clinics,
      if (clinic != null && !clinics.contains(clinic)) clinic,
    ];
    const small = TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700);

    return Row(children: [
      PopupMenuButton<String>(
        key: const Key('labs-filter-period'),
        tooltip: 'الفترة',
        onSelected: (v) => ref.read(labsPeriodYearProvider.notifier).state =
            v == 'month' ? null : v,
        itemBuilder: (_) => [
          PopupMenuItem(
              value: 'month',
              child: Text('الشهر المختار ($month)', style: small)),
          for (final y in years)
            PopupMenuItem(value: y, child: Text('سنة $y', style: small)),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.black26, width: .8),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.date_range_rounded, size: 14),
            const SizedBox(width: 4),
            Text(year == null ? 'الشهر $month' : 'سنة $year', style: small),
            const Icon(Icons.arrow_drop_down_rounded, size: 18),
          ]),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String?>(
            key: const Key('labs-filter-clinic'),
            isExpanded: true,
            isDense: true,
            value: clinic,
            hint: const Text('كل العيادات', style: small),
            style: small.copyWith(color: Colors.black87),
            items: [
              const DropdownMenuItem<String?>(
                  value: null, child: Text('كل العيادات', style: small)),
              for (final c in options)
                DropdownMenuItem<String?>(
                    value: c,
                    child: Text(c,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: small)),
            ],
            onChanged: (v) =>
                ref.read(labsClinicFilterProvider.notifier).state = v,
          ),
        ),
      ),
    ]);
  }
}
