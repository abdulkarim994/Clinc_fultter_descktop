/// Desktop visit editor. The shell owns position, the form owns the draft.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../../core/theme/app_theme.dart';
import '../../records/entry_workspace.dart';
import '../../records/add_record_screen.dart' show AddRecordScreen;

/// طلب فتح اللوح: التعديل يحمل السجل الأصلي ونوعه ودينه؛ الجديد كلها null.
/// كائنٌ ثابت بسيط — تبديل المرجع كافٍ لإعادة بناء الشِل.
class AddRecordDockRequest {
  const AddRecordDockRequest({
    this.initialPatient,
    this.editEntry,
    this.editKind = 'r',
    this.editDebt,
    this.initialDate,
  });

  /// م356 — تاريخُ الإدخال الافتراضي (اليومُ المفتوحُ في دفتر اليوم).
  final String? initialDate;
  final Map<String, String>? initialPatient;

  /// وضع التعديل: السجل/التركيبة الأصلية (null = زيارة جديدة).
  final Map<String, Object?>? editEntry;

  /// نوع الأصل: r سجل، p تركيبة.
  final String editKind;

  /// دين الأصل المرتبط إن وُجد.
  final Map<String, Object?>? editDebt;

  bool get isEdit => editEntry != null;
}

/// حالة لوح «زيارة جديدة» في نسخة الكمبيوتر — null = مغلق.
/// يضبطه [openAddRecordSheet] (فرع الديسكتوب) و_newVisit/Ctrl+N، ويعيده
/// Esc/زر الإغلاق/الحفظ الناجح إلى null.
final addRecordDockProvider = StateProvider<AddRecordDockRequest?>(
  (ref) => null,
);

/// م167/ج — موضع اللوح المسحوب (إحداثيات مساحة العمل). null = المرسى
/// الافتراضي (وسط مساحة العمل). يضبطه سحبُ الرأس ويُحفظ في تفضيلات الجهاز.
final addRecordDockPosProvider = StateProvider<Offset?>((ref) => null);

/// Keep room for the sidebar and cap line lengths on wide monitors.
double addRecordPanelWidth(Size screen) =>
    (screen.width * .60).clamp(1000.0, 1080.0).clamp(0.0, screen.width);

/// اللوح الجانبي العائم — يُبنى فقط حين [addRecordDockProvider] غير null.
class AddRecordSidePanel extends ConsumerWidget {
  const AddRecordSidePanel({
    super.key,
    required this.request,
    this.onDrag,
    this.onDragEnd,
  });

  final AddRecordDockRequest request;
  final void Function(Offset delta)? onDrag;
  final VoidCallback? onDragEnd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void close() => ref.read(addRecordDockProvider.notifier).state = null;
    return Material(
      color: BrandColors.surface,
      elevation: 18,
      shadowColor: const Color(0x55102F27),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: BrandColors.line),
      ),
      child: EntryWorkspace(
        key: ValueKey(
          'panel-${request.isEdit ? '${request.editKind}-${request.editEntry!['id']}' : 'new-${request.initialDate ?? ''}-${request.initialPatient?['patient_id'] ?? ''}-${request.initialPatient?['clinic'] ?? ''}'}',
        ),
        desktop: true,
        editing: request.isEdit,
        allowModes: !request.isEdit && request.initialPatient == null,
        initialDate: request.initialDate,
        onClose: close,
        onDrag: onDrag,
        onDragEnd: onDragEnd,
        visit: AddRecordScreen(
          compact: true,
          horizontal: true,
          initialPatient: request.initialPatient,
          editEntry: request.editEntry,
          editKind: request.editKind,
          editDebt: request.editDebt,
          initialDate: request.initialDate,
          onSaved: close,
        ),
      ),
    );
  }
}
