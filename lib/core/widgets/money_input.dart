import 'package:flutter/material.dart';

import '../money.dart';

/// Leave the draft and its dialog mounted when the original input is invalid.
bool checkMoneyInput(BuildContext context, List<String> values) {
  if (values.every(validMoneyInput)) return true;
  showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('راجع المبلغ'),
      content: const Text(moneyInputError),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('تصحيح'),
        ),
      ],
    ),
  );
  return false;
}
