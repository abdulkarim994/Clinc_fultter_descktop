/// منتقي نوع الدفع للمصروف (كاش / تحويل). الافتراض كاش لأن أغلب شراء
/// المصروفات نقديّ. يُستعمل في نافذتَي سحب الراتب وبند المصروف.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';


class PaymentPicker extends StatelessWidget {
  const PaymentPicker({super.key, required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget chip(String v, IconData ic) {
      final on = value == v;
      return Padding(
        padding: const EdgeInsets.only(left: 6),
        child: ChoiceChip(
          label: Text(v),
          avatar: Icon(ic,
              size: 16, color: on ? Colors.white : GlassColors.of(context).mut),
          selected: on,
          selectedColor: GlassColors.of(context).brand,
          labelStyle: TextStyle(
              color: on ? Colors.white : GlassColors.of(context).ink,
              fontWeight: FontWeight.w700,
              fontSize: 12.5),
          onSelected: (_) => onChanged(v),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Text('نوع الدفع:',
              style: TextStyle(fontSize: 12.5, color: GlassColors.of(context).mut)),
          const SizedBox(width: 8),
          chip('كاش', Icons.payments_rounded),
          chip('تحويل', Icons.swap_horiz_rounded),
        ],
      ),
    );
  }
}
