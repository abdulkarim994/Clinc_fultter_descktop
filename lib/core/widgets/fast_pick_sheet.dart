import 'package:flutter/material.dart';

import '../theme/phone_glass_theme.dart';

/// م419 — ورقةُ اختيارٍ سفليةٌ سريعة تفتح من أسفل الشاشة.
///
/// بلاغُ المالك المقيس بصورة: قوائم `DropdownButtonFormField` (المعالجة) و
/// `PopupMenuButton` (⋮ بطاقة السجل) كانتا تفتحان **منبثقةً أعلى/وسط الشاشة**
/// وتُعيدان بناء عناصرهما كلَّ فتحٍ فيُحسَّ بها بطيئة. هذه الورقة تفتح من
/// الأسفل (أسهل للإبهام وأثبت)، وتبني عناصرها **كسولاً** عبر
/// `ListView.builder` فلا يُرسم إلا ما يظهر — فتحٌ أسرع حتى مع قائمةٍ طويلة.
///
/// تُرجع القيمةَ المختارة، أو `null` إن أُغلقت بلا اختيار.
Future<T?> showFastPickSheet<T>(
  BuildContext context, {
  required String title,
  required List<T> options,
  required String Function(T) label,
  String? selectedValue,
  IconData Function(T)? icon,
  bool Function(T)? isDestructive,
  // م419 — مفاتيح اختيارية للعناصر (بنفس ترتيب options) حتى تبقى عقود
  // الاختبارات القائمة على Key (rr-edit/rr-del/…) صالحةً بعد الانتقال من
  // PopupMenu إلى الورقة السفلية.
  List<Key>? itemKeys,
}) {
  final glass = GlassColors.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      final media = MediaQuery.of(sheetCtx);
      return Padding(
        padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: media.size.height * 0.6),
          child: Material(
            color: glass.surface,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
              side: BorderSide(color: glass.line.withValues(alpha: .35)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // مقبض السحب + العنوان.
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                  child: Column(
                    children: [
                      Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: glass.line,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          title,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: glass.brandText,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // العناصر تُبنى كسولاً — لا يُرسم إلا الظاهر (سرعة الفتح).
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: options.length,
                    itemBuilder: (context, i) {
                      final opt = options[i];
                      final sel =
                          selectedValue != null && '$opt' == selectedValue;
                      final destructive = isDestructive?.call(opt) ?? false;
                      final textColor = destructive
                          ? glass.red
                          : (sel ? glass.brandText : null);
                      return ListTile(
                        key: (itemKeys != null && i < itemKeys.length)
                            ? itemKeys[i]
                            : null,
                        dense: true,
                        leading: icon != null
                            ? Icon(
                                icon(opt),
                                size: 18,
                                color: textColor ?? glass.mut2,
                              )
                            : null,
                        title: Text(
                          label(opt),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight:
                                sel ? FontWeight.w800 : FontWeight.w500,
                            color: textColor,
                          ),
                        ),
                        trailing: sel
                            ? Icon(Icons.check_rounded,
                                size: 18, color: glass.brandIcon)
                            : null,
                        onTap: () => Navigator.of(sheetCtx).pop(opt),
                      );
                    },
                  ),
                ),
                SizedBox(height: media.padding.bottom + 6),
              ],
            ),
          ),
        ),
      );
    },
  );
}
