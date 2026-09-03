/// م341 — **تثبيتُ التاريخ والعيادة في شاشة الإدخال — لجلسة التطبيق**
///
/// ## طلبُ المالك (2026-09-03)
///
/// «إمكانية تجميد الخيارات بحيث عند إضافة تبقى نفسها مثل العيادة المعالجة
/// والتاريخ (لأن مرات ضيف بتاريخ قديم)».
///
/// ## 🔴 لماذا حالةُ جلسةٍ لا إعدادٌ محفوظ
///
/// سجلٌّ يُضاف بتاريخٍ قديمٍ مثبَّتٍ **سهواً** يدخل دفترَ يومٍ آخر — والمالُ لا
/// يتغيّر بقرشٍ لكنّه يُنسب إلى يومٍ غيرِ يومه. فالتثبيتُ يعيش في الذاكرة
/// وحدَها: يزول بإعادة تشغيل التطبيق، ولا يُحفظ في الإعدادات ولا يتزامن
/// إلى الأجهزة الأخرى. (قرارٌ افتراضيٌّ عُرض على المالك في الخطة ولم يعترض.)
///
/// ## لماذا مزوّدٌ لا حالةُ ودجة
///
/// الورقةُ على الهاتف تُبنى من جديدٍ مع كلِّ فتح، واللوحُ على المكتب كذلك
/// (`ValueKey('panel-new')`) — فحالةٌ داخل `AddRecordScreen` تضيع بين
/// فتحَين. والمزوّدُ يعيش ما عاش التطبيق، وهو **المصدرُ الواحدُ** للمنصّتين.
library;

// Riverpod 3: StateProvider في legacy.dart (كما في add_record_dock.dart).
import 'package:flutter_riverpod/legacy.dart';

class RecordEntryPins {
  const RecordEntryPins({
    this.date = '',
    this.clinic = '',
    this.pinDate = false,
    this.pinClinic = false,
  });

  /// التاريخُ المثبَّت (`YYYY-MM-DD`) — يُستعمل حين [pinDate].
  final String date;

  /// العيادةُ المثبَّتة — تُستعمل حين [pinClinic].
  final String clinic;

  final bool pinDate;
  final bool pinClinic;

  RecordEntryPins copyWith({
    String? date,
    String? clinic,
    bool? pinDate,
    bool? pinClinic,
  }) =>
      RecordEntryPins(
        date: date ?? this.date,
        clinic: clinic ?? this.clinic,
        pinDate: pinDate ?? this.pinDate,
        pinClinic: pinClinic ?? this.pinClinic,
      );

  /// التاريخُ الذي تبدأ به شاشةٌ جديدة — المثبَّتُ إن وُجد، وإلا [today].
  String startDate(String today) =>
      pinDate && date.isNotEmpty ? date : today;

  /// العيادةُ التي تبدأ بها شاشةٌ جديدة — المثبَّتةُ إن كانت ما زالت من
  /// عيادات المركز، وإلا [fallback] (عيادةٌ حُذفت أو أُعيدت تسميتُها).
  String startClinic(List<String> clinics, String fallback) =>
      pinClinic && clinic.isNotEmpty && clinics.contains(clinic)
          ? clinic
          : fallback;
}

/// حالةُ التثبيت لجلسة التطبيق — لا تُحفظ ولا تتزامن (انظر رأسَ الملف).
final recordEntryPinsProvider =
    StateProvider<RecordEntryPins>((ref) => const RecordEntryPins());
