/// اختبار قارئ USB-HID في المكتب: حقل معزول لا يبحث عن مريض ولا يحفظ الرمز.
/// لا يمكن استنتاج USB-COM من غياب الإدخال؛ يلزم معرفة طراز القارئ وإعداداته.
library;

import 'package:flutter/material.dart';

Future<void> showDesktopScannerDiagnostic(BuildContext context) =>
    showDialog<void>(
      context: context,
      builder: (_) => const _ScannerDiagnosticDialog(),
    );

class _ScannerDiagnosticDialog extends StatefulWidget {
  const _ScannerDiagnosticDialog();

  @override
  State<_ScannerDiagnosticDialog> createState() => _ScannerDiagnosticDialogState();
}

class _ScannerDiagnosticDialogState extends State<_ScannerDiagnosticDialog> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  int _characters = 0;
  bool _enterReceived = false;

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _reset() {
    _controller.clear();
    setState(() {
      _characters = 0;
      _enterReceived = false;
    });
    _focus.requestFocus();
  }

  void _onSubmitted(String raw) {
    setState(() {
      _characters = raw.runes.length;
      _enterReceived = true;
    });
    // لا نُبقي الرمز المعروض أو المخزَّن في الحقل بعد الاختبار.
    _controller.clear();
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final passed = _enterReceived && _characters > 0;
    final status = passed
        ? 'نجح الاختبار: وصلت $_characters محارف ثم Enter. القارئ يعمل هنا كلوحة مفاتيح USB-HID.'
        : _enterReceived
            ? 'وصل Enter دون رمز. افحص توجيه القارئ وتركيز الحقل ثم أعد المسح.'
            : _characters > 0
                ? 'وصلت $_characters محارف، لكن لم يصل Enter. فعّل لاحقة Enter في إعدادات القارئ.'
                : 'بانتظار المسح… وجّه القارئ إلى رمز ملف تجريبي أو بطاقة اختبار.';
    return AlertDialog(
      key: const Key('desk-scanner-diagnostic'),
      title: const Text('اختبار قارئ الباركود USB'),
      content: SizedBox(
        width: 430,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'انقر في الحقل إن لم يظهر المؤشر، ثم امسح رمزاً. هذا اختبار للإدخال فقط؛ لا يبحث عن مريض ولا يفتح ملفاً.',
              style: TextStyle(fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('desk-scanner-test-input'),
              controller: _controller,
              focusNode: _focus,
              autofocus: true,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              textDirection: TextDirection.ltr,
              textInputAction: TextInputAction.done,
              onChanged: (value) => setState(() {
                _characters = value.runes.length;
                _enterReceived = false;
              }),
              onSubmitted: _onSubmitted,
              decoration: const InputDecoration(
                labelText: 'حقل الاختبار — الرمز مخفي',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              status,
              key: const Key('desk-scanner-test-status'),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.45,
                color: passed ? const Color(0xFF1B5E47) : null,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'إن لم تصل أي محارف: تحقّق من اتصال USB ووضع Keyboard/HID وتركيز هذا الحقل. غياب الإدخال وحده لا يثبت أن الجهاز USB-COM؛ وضع المنفذ التسلسلي يحتاج ربطاً مختلفاً بعد معرفة الطراز والمنفذ.',
              style: TextStyle(fontSize: 11.5, height: 1.4),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('desk-scanner-test-reset'),
          onPressed: _reset,
          child: const Text('إعادة الاختبار'),
        ),
        TextButton(
          key: const Key('desk-scanner-test-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إغلاق'),
        ),
      ],
    );
  }
}
